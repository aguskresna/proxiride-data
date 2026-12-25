// The nightly timetable job. It runs on GitHub, in the public repository proxiride-data
// (.github/workflows/timetables.yml there), which has a copy of this folder's timetable tools:
// `python tool/data_repo.py` copies them. The app fetches what it publishes (lib/data/timetables.dart).
//
//   dart run tool/publish_data.dart               download, make the app's files, check them, and
//                                                 write site/v1/ when something changed
//   dart run tool/publish_data.dart --accept      the same, also when far more changed than usual
//   dart run tool/publish_data.dart --feeds DIR   use zips already in DIR
//
// Files that fail a check are never published: the job ends with an error, GitHub sends its
// owner an e-mail, and every phone keeps the timetables it has.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:proxiride/core/varint.dart';

import 'build_tracks.dart' as tracks;
import 'update_data.dart' as update;

/// The shape of the files. A new folder (v2) when an app of today could not read them any more.
const int kFormat = 1;

/// Published as they are in assets/data. The first file, rail.json, is made from network.json.
const List<String> kTextFiles = ['ktm.txt', 'bus.txt', 'bus_stops.txt', 'tracks.txt', 'live_ids.txt'];

/// What the feeds decide in network.json: run times and how often trains run. The rest (names,
/// places on the diagram) is made by hand and stays the app's own. `stops` lets the app see that
/// it knows the same stations in the same order.
const List<String> kRailKeys = ['stops', 't', 'freq', 'sat', 'sun', 'back'];

String railFile(Map<String, dynamic> network) => jsonEncode({
      'lines': {
        for (final MapEntry(:key, :value) in (network['lines'] as Map<String, dynamic>).entries)
          key: {for (final k in kRailKeys) if ((value as Map<String, dynamic>)[k] != null) k: value[k]},
      },
    });

/// index.json: the day of these timetables, and each file's size and SHA-256.
String indexFile(Map<String, String> files, String date) {
  String sum(List<int> bytes) => sha256.convert(bytes).toString();
  final sums = {for (final MapEntry(:key, :value) in files.entries) key: sum(utf8.encode(value))};
  return const JsonEncoder.withIndent(' ').convert({
    'format': kFormat,
    'id': sum(utf8.encode(sums.values.join())).substring(0, 16),
    'date': date,
    'files': {for (final k in files.keys) k: {'size': utf8.encode(files[k]!).length, 'sha256': sums[k]}},
  });
}

/// What is wrong with [now], in plain words; empty when it may be published. [was]: the files
/// published before, to see that not far less is in the new ones ([accept]: skip that part).
/// [date]: their day, which must have come: phones take no older set than the one they have, so
/// after a day in the future they would never update again.
List<String> faults(Map<String, String> now, {Map<String, String>? was, bool accept = false, String? date, DateTime? at}) {
  final out = <String>[];
  if (date != null && date.compareTo(update.fetchedDay([at ?? DateTime.now()])) > 0) out.add('Their day, $date, has not come yet.');
  List<List<String>> rows(Map<String, String> files, String name) =>
      [for (final l in const LineSplitter().convert(files[name] ?? '')) if (l.isNotEmpty && !l.startsWith('#')) l.split('|')];
  void least(String what, int Function(Map<String, String> files) count, {required int atLeast, required double share}) {
    final n = count(now), before = was == null || accept ? 0 : count(was);
    if (n < atLeast) out.add('$what: only $n.');
    if (n < before * share) out.add('$what: $n, before $before.');
  }

  // Trains: the stations each line has, the minutes between them, how often they run.
  final lines = (jsonDecode(now['rail.json']!) as Map<String, dynamic>)['lines'] as Map<String, dynamic>;
  if (lines.length < 12) out.add('Rail: only ${lines.length} lines.');
  final stations = <String>{};
  for (final MapEntry(key: code, :value) in lines.entries) {
    final l = value as Map<String, dynamic>, t = (l['t'] as List).cast<num>();
    stations.addAll((l['stops'] as List).cast<String>());
    if (t.length != (l['stops'] as List).length) out.add('$code: ${t.length} run times for ${(l['stops'] as List).length} stations.');
    for (var k = 1; k < t.length; k++) {
      if (t[k] - t[k - 1] < 0.3 || t[k] - t[k - 1] > 45) out.add('$code: ${t[k] - t[k - 1]} min between stations $k and ${k + 1}.');
    }
    for (final key in const ['freq', 'sat', 'sun']) {
      for (final p in (l[key] as List?) ?? const []) {
        final every = (p as List)[2] as num;
        if (every < 1 || every > 60) out.add('$code $key: a train every $every min.');
      }
    }
  }
  if (lines.values.where((l) => (l as Map)['freq'] != null).length < 8) out.add('Rail: fewer than 8 lines say how often trains run.');

  // KTM: P|line|w or e|direction|stop:minutes,...|departures
  int trains(Map<String, String> files, String line, String day) => rows(files, 'ktm.txt').where((r) => r[1] == line && r[2] == day).fold(0, (n, r) => n + r[5].split(',').length);
  for (final line in const ['SB', 'PK']) {
    for (final day in const ['w', 'e']) {
      least('KTM $line, trains ${day == 'w' ? 'on weekdays' : 'at weekends'}', (f) => trains(f, line, day), atLeast: 10, share: 0.6);
    }
  }
  for (final r in rows(now, 'ktm.txt')) {
    if (r.length != 6) {
      out.add('KTM: a row of ${r.length} parts.');
      continue;
    }
    if (r[4].split(',').any((s) => !stations.contains('KTM-${s.split(':').first}'))) out.add('KTM ${r[1]}: a station the app does not know.');
    if (r[5].split(',').any((x) => (int.tryParse(x) ?? -1) < 0 || int.parse(x) > 1800)) out.add('KTM ${r[1]}: a train at no time of the day.');
  }

  // Buses: code|feed|direction|label|per hour|run|stops|per hour at weekends
  final bus = rows(now, 'bus.txt'), calls = {for (final r in rows(now, 'bus_stops.txt')) if (r[0] == 'B') r.sublist(1, 4).join('|'): decodeVarints(r[4]).length};
  for (final f in const ['b', 'f']) {
    least(f == 'b' ? 'Rapid KL bus, routes' : 'MRT feeder bus, routes', (x) => {for (final r in rows(x, 'bus.txt')) if (r[1] == f) r[0]}.length, atLeast: 40, share: 0.8);
  }
  for (final r in bus) {
    if (r.length != 8) {
      out.add('Bus ${r.first}: a row of ${r.length} parts.');
      continue;
    }
    final name = 'Bus ${r[0]}', run = int.tryParse(r[5]) ?? 0, at = decodeVarints(r[6]);
    // 0: the feed gives no time; the app then takes it from the distance.
    if (run < 0 || run > 360) out.add('$name: $run min from end to end.');
    if (decodeVarints(r[4]).length != 24 || !const {0, 24}.contains(decodeVarints(r[7]).length)) out.add('$name: not 24 hours.');
    if (at.length < 4 || at.length.isOdd) out.add('$name: fewer than two stops.');
    var y = 0, x = 0, stops = 0;
    for (var k = 0; k + 1 < at.length; k += 2) {
      y += at[k];
      x += at[k + 1];
      if (k == 0 || at[k] != 0 || at[k + 1] != 0) stops++; // twice the same place is one stop
      final lat = 2.7 + y * 0.0003, lon = 101.25 + x * 0.0003;
      if (lat < 2.4 || lat > 3.8 || lon < 101.1 || lon > 102.3) {
        out.add('$name: a stop far outside the Klang Valley.');
        break;
      }
    }
    final named = calls[r.sublist(0, 3).join('|')] ?? 0;
    if (named != stops) out.add('$name: $stops stops, but names for $named.');
  }
  least('Bus stop names', (x) => rows(x, 'bus_stops.txt').where((r) => r[0] == 'S').length, atLeast: 3000, share: 0.8);
  least('Live bus numbers', (x) => rows(x, 'live_ids.txt').length, atLeast: 60, share: 0.8);
  least('Rail, stretches on real tracks', (x) => rows(x, 'tracks.txt').where((r) => r[0] == 'R').length, atLeast: 200, share: 0.95);
  least('Bus routes on their roads', (x) => rows(x, 'tracks.txt').where((r) => r[0] == 'B').length, atLeast: 150, share: 0.8);
  return out;
}

Future<void> main(List<String> args) async {
  void output(String key, String value) {
    final f = Platform.environment['GITHUB_OUTPUT'];
    if (f != null) File(f).writeAsStringSync('$key=$value\n', mode: FileMode.append);
  }

  final accept = args.contains('--accept');
  await update.main([for (final a in args) if (a != '--accept') a]);
  if (exitCode != 0) return;
  await tracks.main(const []);

  String read(String name) => File('assets/data/$name').readAsStringSync().replaceAll('\r\n', '\n');
  final network = jsonDecode(read('network.json')) as Map<String, dynamic>, date = network['generated'] as String;
  final now = {'rail.json': railFile(network), for (final f in kTextFiles) f: read(f)};
  final dir = Directory('site/v$kFormat');
  Map<String, String>? was;
  if (File('${dir.path}/index.json').existsSync()) {
    was = {for (final f in now.keys) f: File('${dir.path}/$f').existsSync() ? File('${dir.path}/$f').readAsStringSync() : ''};
  }
  final changed = was == null || now.keys.any((f) => now[f] != was![f]);
  if (!changed) {
    stdout.writeln('\nNothing new: the published timetables stay as they are.');
    return output('changed', 'false');
  }
  final wrong = faults(now, was: was, accept: accept, date: date);
  if (wrong.isNotEmpty) {
    stdout.writeln('\nNot published:');
    for (final w in wrong) {
      stdout.writeln('  - $w');
    }
    stdout.writeln('If the change is real, run the job by hand with "accept".');
    exitCode = 1;
    return;
  }
  dir.createSync(recursive: true);
  for (final MapEntry(:key, :value) in now.entries) {
    File('${dir.path}/$key').writeAsStringSync(value);
  }
  File('${dir.path}/index.json').writeAsStringSync('${indexFile(now, date)}\n');
  stdout.writeln('\nPublished: the timetables of $date.');
  output('changed', 'true');
  output('date', date);
}
