// Downloads the open GTFS static feeds (docs/DATA.md) and rewrites assets/data/ktm.txt,
// bus.txt, bus_stops.txt and live_ids.txt in their documented formats, and the run times and
// frequencies in network.json; then reports rail changes for a manual update of network.json and the diagram.
//
//   dart run tool/update_data.dart                 download, rewrite, report
//   dart run tool/update_data.dart --check         download and report, write nothing
//   dart run tool/update_data.dart --feeds DIR     use zips already in DIR (rail.zip, bus.zip, feeder.zip, ktmb.zip)
//   dart run tool/update_data.dart --fetched 2026-12-13   the day those zips were fetched (else the oldest zip's own date)
//
// That day goes into network.json as "generated": About, the help page and the diagram show it.
//
// No key is needed; nothing is sent but the four download requests.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

import 'gtfs_build.dart';

const Map<String, String> kFeeds = {
  'rail': 'https://api.data.gov.my/gtfs-static/prasarana?category=rapid-rail-kl',
  'bus': 'https://api.data.gov.my/gtfs-static/prasarana?category=rapid-bus-kl',
  'feeder': 'https://api.data.gov.my/gtfs-static/prasarana?category=rapid-bus-mrtfeeder',
  'ktmb': 'https://api.data.gov.my/gtfs-static/ktmb',
};

const List<String> _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final check = args.contains('--check');
  final dir = Directory(opt('--feeds') ?? 'build/gtfs');
  dir.createSync(recursive: true);

  final feeds = <String, Feed>{};
  for (final MapEntry(key: name, value: url) in kFeeds.entries) {
    final zip = File('${dir.path}/$name.zip');
    if (opt('--feeds') == null) {
      stdout.write('Downloading $name… ');
      final res = await http.get(Uri.parse(url));
      if (res.statusCode != 200) {
        stderr.writeln('failed: HTTP ${res.statusCode}');
        exitCode = 1;
        return;
      }
      zip.writeAsBytesSync(res.bodyBytes);
      stdout.writeln('${(res.bodyBytes.length / 1024).round()} KB');
    }
    feeds[name] = readZip(zip.readAsBytesSync());
  }

  final fetched = opt('--fetched') ?? fetchedDay([for (final name in kFeeds.keys) File('${dir.path}/$name.zip').lastModifiedSync()]);
  final accessed = '${_months[int.parse(fetched.split('-')[1]) - 1]} ${fetched.split('-').first}';
  final ktmFile = File('assets/data/ktm.txt'), busFile = File('assets/data/bus.txt'), stopsFile = File('assets/data/bus_stops.txt'), liveFile = File('assets/data/live_ids.txt');
  final ktm = buildKtm(feeds['ktmb']!, accessed: accessed);
  final bus = buildBus(feeds['bus']!, feeds['feeder']!, accessed: accessed);
  final stops = buildBusStops(feeds['bus']!, feeds['feeder']!, accessed: accessed);
  final live = buildLiveIds(feeds['bus']!);
  for (final (file, text, explain) in [(ktmFile, ktm, explainKtm), (busFile, bus, explainBus), (stopsFile, stops, explainStops), (liveFile, live, explainLiveIds)]) {
    final old = file.existsSync() ? file.readAsStringSync() : '';
    if (old == text) {
      stdout.writeln('${file.path}: unchanged, byte for byte.');
      continue;
    }
    final why = explain(old, text);
    stdout.writeln('${file.path}: ${why.length} difference${why.length == 1 ? '' : 's'}${check ? ' (not written: --check)' : ', rewritten'}.');
    for (final w in why) {
      stdout.writeln('  - $w');
    }
    if (!check) file.writeAsStringSync(text);
  }

  final netFile = File('assets/data/network.json');
  final network = jsonDecode(netFile.readAsStringSync()) as Map<String, dynamic>;
  // Run times between stations: the feeds' own (median of every weekday run), always.
  final times = railRunTimes(network, feeds['rail']!, feeds['ktmb']!);
  stdout.writeln(times.isEmpty ? 'Run times: network.json already matches the feeds.' : 'Run times: ${times.length} from the feeds${check ? ' (not written: --check)' : ', written to network.json'}:');
  for (final t in times) {
    stdout.writeln('  - $t');
  }
  final freq = railFrequencies(network, feeds['rail']!);
  stdout.writeln(freq.isEmpty ? 'Frequencies: network.json already matches the feed, weekdays, Saturdays and Sundays.' : 'Frequencies: ${freq.length} from the feed${check ? ' (not written: --check)' : ', written to network.json'}:');
  for (final f in freq) {
    stdout.writeln('  - $f');
  }
  final dated = network['generated'] != fetched;
  if (dated) stdout.writeln('Date of the data: ${network['generated']} -> $fetched${check ? ' (not written: --check)' : ', written to network.json'}.');
  network['generated'] = fetched;
  if (!check && (times.isNotEmpty || freq.isNotEmpty || dated)) netFile.writeAsStringSync(jsonEncode(network));
  // Stations and names only: run times are taken from the feeds above (one trip's time, as
  // railChanges compares, is noise: a held train reads as a slow segment).
  final rail = railChanges(network, feeds['rail']!, feeds['ktmb']!).where((r) => !r.contains(' min in the feed ')).toList();
  stdout.writeln(rail.isEmpty
      ? 'Rail: stations and run times match network.json.'
      : 'Rail: ${rail.length} change${rail.length == 1 ? '' : 's'} to check by hand in network.json and the diagram:');
  for (final r in rail) {
    stdout.writeln('  - $r');
  }
  stdout.writeln('After a data change: flutter test, and compare a few trips with reference/web.');
}

/// "2026-12-13": the day (Malaysia time) of the oldest of the fetched files, so the date the app
/// shows is never newer than any of its data.
String fetchedDay(List<DateTime> files) {
  final d = files.reduce((a, b) => a.isBefore(b) ? a : b).toUtc().add(const Duration(hours: 8));
  return '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';
}

/// The .txt files of a GTFS zip (macOS resource forks skipped).
Feed readZip(List<int> bytes) {
  final a = ZipDecoder().decodeBytes(bytes);
  final files = <String, List<Map<String, String>>>{};
  for (final f in a.files) {
    if (!f.isFile || f.name.contains('__MACOSX') || !f.name.endsWith('.txt')) continue;
    files[f.name.split('/').last] = parseCsv(utf8.decode(f.content, allowMalformed: true));
  }
  return Feed(files);
}
