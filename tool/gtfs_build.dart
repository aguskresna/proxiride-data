// Builds assets/data/ktm.txt, bus.txt and bus_stops.txt from GTFS static feeds, in the formats of
// docs/DATA.md, and compares rail stations, run times and frequencies with network.json.
// Plain Dart (no Flutter), used by tool/update_data.dart and its tests.
import 'dart:convert';
import 'dart:math' as math;

import 'package:proxiride/core/varint.dart';

import 'stop_names.dart';

/// One GTFS feed: file name -> rows (header names to values).
class Feed {
  Feed(this.files);
  final Map<String, List<Map<String, String>>> files;
  List<Map<String, String>> operator [](String name) => files[name] ?? const [];
}

/// GTFS CSV: quoted fields, doubled quotes, a byte-order mark, CRLF or LF.
List<Map<String, String>> parseCsv(String text) {
  if (text.startsWith('﻿')) text = text.substring(1);
  final rows = <List<String>>[];
  var row = <String>[];
  final f = StringBuffer();
  var q = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (q) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          f.write('"');
          i++;
        } else {
          q = false;
        }
      } else {
        f.write(c);
      }
    } else if (c == '"') {
      q = true;
    } else if (c == ',') {
      row.add(f.toString());
      f.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(f.toString());
      f.clear();
      if (row.length > 1 || row.first.isNotEmpty) rows.add(row);
      row = <String>[];
    } else {
      f.write(c);
    }
  }
  if (f.isNotEmpty || row.isNotEmpty) {
    row.add(f.toString());
    rows.add(row);
  }
  if (rows.isEmpty) return const [];
  final head = rows.first.map((h) => h.trim()).toList();
  return [
    for (final r in rows.skip(1)) {for (var k = 0; k < head.length; k++) head[k]: k < r.length ? r[k] : ''},
  ];
}

/// "6:00:18" or "24:01:00" to seconds after midnight of the service day.
int hms(String s) {
  final p = s.trim().split(':').map(int.parse).toList();
  return p[0] * 3600 + p[1] * 60 + (p.length > 2 ? p[2] : 0);
}

/// JavaScript's Math.round (halves go up), as the original pipeline rounded.
int jsRound(num v) => (v + 0.5).floor();

/// Stop position in 0.0003-degree steps from [origin], as the original pipeline computed it
/// (Math.round((v - origin) * 10000 / 3); dividing by 0.0003 rounds some halves the other way).
int step(double v, double origin) => jsRound((v - origin) * 10000 / 3);

const String _ktmHeader = '# KTM Komuter timetable patterns for the KL Rail test build.\n'
    '# Source: KTMB GTFS static feed via api.data.gov.my, CC BY 4.0, accessed {accessed}.\n'
    '# P|line|w=weekday e=weekend|direction_id|stop_id:minutes after first stop,...|first-stop departure times in minutes after midnight\n';

const String _busHeader = '# KL bus routes: Rapid KL bus (b) and MRT feeder bus (f), weekday and weekend service.\n'
    '# Source: Prasarana GTFS static feeds via api.data.gov.my, CC BY 4.0, accessed {accessed}. Derived: one stop pattern per route and direction.\n'
    '# code|feed|direction (e: this way at weekends only)|label|weekday buses per hour x2 for hours 0-23 (zigzag varint)|run minutes|stops as zigzag varint (lat,lon) steps of 0.0003 deg from 2.7N 101.25E|weekend buses per hour x2 (empty: none)\n';

const String _stopsHeader = '# Bus stop names and codes as on their signs, and the stops of every route in bus.txt.\n'
    '# Source: Prasarana GTFS static feeds via api.data.gov.my, CC BY 4.0, accessed {accessed}. Names in readable letters (tool/stop_names.dart).\n'
    '# S|code|name   numbered from 0      B|code|feed|direction|stop numbers (zigzag varint, first absolute then differences)\n';

/// KTMB route ids of the two Komuter lines and the line codes in network.json.
const Map<String, String> kKtmRoutes = {'KC05_KB18': 'SB', 'KA15_KD19': 'PK'};

Map<String, List<Map<String, String>>> _stopTimesByTrip(Feed f) {
  final st = <String, List<Map<String, String>>>{};
  for (final r in f['stop_times.txt']) {
    (st[r['trip_id']!] ??= []).add(r);
  }
  for (final rows in st.values) {
    rows.sort((a, b) => int.parse(a['stop_sequence']!).compareTo(int.parse(b['stop_sequence']!)));
  }
  return st;
}

/// ktm.txt: trips with the same stop pattern grouped, in the feed's trip order; each group
/// lists its first-call times in ascending order.
String buildKtm(Feed ktmb, {required String accessed}) {
  final cal = {for (final c in ktmb['calendar.txt']) c['service_id']!: c};
  String? day(String service) {
    final c = cal[service];
    if (c == null) return null;
    if (c['monday'] == '1') return 'w';
    if (c['saturday'] == '1' || c['sunday'] == '1') return 'e';
    return null;
  }

  final st = _stopTimesByTrip(ktmb);
  final groups = <String, List<int>>{};
  for (final t in ktmb['trips.txt']) {
    final line = kKtmRoutes[t['route_id']];
    final d = day(t['service_id']!);
    if (line == null || d == null || !t['service_id']!.startsWith('komuter')) continue;
    final rows = st[t['trip_id']];
    if (rows == null || rows.length < 2) continue;
    final d0 = hms(rows.first['departure_time']!);
    final pat = rows.map((r) => '${r['stop_id']}:${jsRound((hms(r['departure_time']!) - d0) / 60)}').join(',');
    (groups['P|$line|$d|${t['direction_id']}|$pat'] ??= []).add(jsRound(d0 / 60));
  }
  final b = StringBuffer(_ktmHeader.replaceAll('{accessed}', accessed));
  groups.forEach((k, v) => b.writeln('$k|${(v..sort()).join(',')}'));
  return b.toString();
}

/// One route and direction as written to bus.txt.
class BusRow {
  BusRow(this.code, this.feed, this.dir, this.label, this.tph, this.run, this.stops, {this.shapeId, this.stopIds = const []});
  final String code, feed, label;
  String dir; // '0' or '1'; '0e' for a way the route takes at weekends only

  /// Buses per hour on Saturdays, Sundays and public holidays; empty when the route rests.
  List<double> weekend = const [];
  final String? shapeId; // shapes.txt id of the pattern's first trip (tool/build_tracks.dart)
  final List<String> stopIds; // the pattern's stops as in the feed
  final List<double> tph; // buses per hour, hours 0..23
  final int run;
  final List<(int, int)> stops; // quantised (y, x)

  /// The stops kept in the app: neighbours in the same 0.0003 degree cell are one stop.
  List<int> get kept => [for (var k = 0; k < stops.length; k++) if (k == 0 || stops[k] != stops[k - 1]) k];

  static String _hours(List<double> v) => v.map((x) => encodeVarint(jsRound(x * 2))).join();
  String get line =>
      '$code|$feed|$dir|$label|${_hours(tph)}|$run|${() {
        final b = StringBuffer();
        for (var k = 0; k < stops.length; k++) {
          final (y, x) = stops[k];
          final (py, px) = k == 0 ? (0, 0) : stops[k - 1];
          b
            ..write(encodeVarint(y - py))
            ..write(encodeVarint(x - px));
        }
        return b.toString();
      }()}|${_hours(weekend)}';
}

/// Every row of bus.txt: MRT feeder routes, then Rapid KL bus routes, each with its weekend
/// buses per hour; then the few routes that take another way at weekends, as rows of their own
/// (no weekday buses), so a rider is never sent to a stop the bus does not serve that day.
List<BusRow> allBusRows(Feed bus, Feed feeder) {
  final out = <BusRow>[], extra = <BusRow>[];
  for (final (g, f) in [(feeder, 'f'), (bus, 'b')]) {
    final we = {for (final r in buildBusRows(g, f, weekend: true)) '${r.code}|${r.dir}': r};
    for (final r in buildBusRows(g, f)) {
      final e = we.remove('${r.code}|${r.dir}');
      if (e != null && e.stopIds.join('>') == r.stopIds.join('>')) {
        r.weekend = e.tph;
      } else if (e != null) {
        extra.add(e);
      }
      out.add(r);
    }
    extra.addAll(we.values); // routes that run at weekends only
  }
  return [
    ...out,
    for (final e in extra)
      BusRow(e.code, e.feed, '${e.dir}e', e.label, List.filled(24, 0), e.run, e.stops, shapeId: e.shapeId, stopIds: e.stopIds)..weekend = e.tph,
  ];
}

/// bus_stops.txt: every stop's code and name, and which stops each route calls at.
String buildBusStops(Feed bus, Feed feeder, {required String accessed}) {
  final rows = {
    for (final (g, f) in [(feeder, 'f'), (bus, 'b')])
      for (final s in g['stops.txt']) '$f${s['stop_id']}': s,
  };
  final number = <String, int>{}, names = StringBuffer(), routes = StringBuffer();
  for (final r in allBusRows(bus, feeder)) {
    var last = 0;
    final code = StringBuffer();
    for (final k in r.kept) {
      final (c, n) = stopSign(rows['${r.feed}${r.stopIds[k]}']!);
      final i = number.putIfAbsent('$c|$n', () {
        names.writeln('S|$c|$n');
        return number.length;
      });
      code.write(encodeVarint(i - last));
      last = i;
    }
    routes.writeln('B|${r.code}|${r.feed}|${r.dir}|$code');
  }
  return '${_stopsHeader.replaceAll('{accessed}', accessed)}$names$routes';
}

/// Train frequencies from the rapid-rail-kl feed: each line's bands on weekdays (`freq`),
/// Saturdays (`sat`) and Sundays (`sun`), as [from, to, minutes between trains], for trains
/// towards the end of the line; `back` holds the bands of the other direction where they
/// differ. Writes them into [network]; returns what changed.
List<String> railFrequencies(Map<String, dynamic> network, Feed rail) {
  final out = <String>[];
  final lines = (network['lines'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  final trips = {for (final t in rail['trips.txt']) t['trip_id']!: t};
  final first = <String, (int, String)>{}; // each trip's first stop
  for (final r in rail['stop_times.txt']) {
    final n = int.parse(r['stop_sequence']!), was = first[r['trip_id']];
    if (was == null || n < was.$1) first[r['trip_id']!] = (n, r['stop_id']!);
  }
  String hm(String s) => s.trim().split(':').take(2).map((p) => p.padLeft(2, '0')).join(':');
  final bands = <(String, String, bool), List<List<Object>>>{}; // route, service, towards the end
  for (final r in rail['frequencies.txt']) {
    final t = trips[r['trip_id']];
    final code = t == null ? null : kRailRoutes.entries.where((e) => e.value == t['route_id']).firstOrNull?.key;
    if (code == null || !lines.containsKey(code)) continue;
    final onward = first[r['trip_id']]!.$2 == (lines[code]!['stops'] as List).first;
    final m = int.parse(r['headway_secs']!) / 60;
    (bands[(code, t!['service_id']!, onward)] ??= []).add([hm(r['start_time']!), hm(r['end_time']!), m == m.roundToDouble() ? m.round() : m]);
  }
  for (final code in kRailRoutes.keys) {
    final l = lines[code];
    if (l == null) continue;
    final back = <String, dynamic>{};
    for (final (key, service) in const [('freq', 'MonFri'), ('sat', 'Sat'), ('sun', 'Sun')]) {
      List<List<Object>>? of(bool onward) => bands[(code, service, onward)]?..sort((a, b) => (a[0] as String).compareTo(b[0] as String));
      final there = of(true), other = of(false);
      if (there == null) {
        out.add('$code $key: not in the feed, kept as it is.');
        continue;
      }
      if (other != null && jsonEncode(other) != jsonEncode(there)) back[key] = other;
      if (jsonEncode(l[key]) == jsonEncode(there)) continue;
      out.add('$code $key: ${jsonEncode(l[key])} -> ${jsonEncode(there)}.');
      l[key] = there;
    }
    if (jsonEncode(l['back'] ?? const {}) != jsonEncode(back)) {
      out.add('$code towards ${l['stops'][0]}: ${jsonEncode(back)}.');
      back.isEmpty ? l.remove('back') : l['back'] = back;
    }
  }
  return out;
}

/// bus.txt rows of one Prasarana bus feed ([feed] 'b' Rapid KL bus, 'f' MRT feeder).
///
/// Per route and direction (in the feed's trip order, weekday services, or the weekend's when
/// [weekend] is set, route B1000 left
/// out because it is rail in network.json): the stop pattern with the most departures; buses
/// per hour from all its weekday trips (frequency windows for the frequency-based Rapid KL bus
/// feed, trip starts for the timetabled feeder feed, both within 00:00-24:00); run minutes from
/// the pattern's first trip (Rapid KL bus: its trips are frequency templates) or the median of
/// its trips (feeders); the label from route_long_name (bus) or the commonest headsign (feeder).
List<BusRow> buildBusRows(Feed g, String feed, {bool weekend = false}) {
  final service = {for (final c in g['calendar.txt']) if (c[weekend ? 'saturday' : 'monday'] == '1') c['service_id']!};
  final routes = {for (final r in g['routes.txt']) r['route_id']!: r};
  final stops = {for (final s in g['stops.txt']) s['stop_id']!: (double.parse(s['stop_lat']!), double.parse(s['stop_lon']!))};
  final freq = <String, List<(int, int, int)>>{};
  for (final r in g['frequencies.txt']) {
    (freq[r['trip_id']!] ??= []).add((hms(r['start_time']!), hms(r['end_time']!), int.parse(r['headway_secs']!)));
  }
  final st = _stopTimesByTrip(g);
  final groups = <(String, String), List<(Map<String, String>, List<Map<String, String>>)>>{};
  for (final t in g['trips.txt']) {
    if (!service.contains(t['service_id']) || t['route_id'] == 'B1000') continue;
    final rows = st[t['trip_id']];
    if (rows == null || rows.length < 2) continue;
    (groups[(t['route_id']!, t['direction_id'] ?? '0')] ??= []).add((t, rows));
  }
  List<int> departures(Map<String, String> t, List<Map<String, String>> rows) {
    final f = freq[t['trip_id']];
    if (feed == 'b' && f != null) {
      return [
        for (final (a, b, h) in f)
          for (var x = a; x < b; x += h) x,
      ];
    }
    return [hms(rows.first['departure_time']!)];
  }

  int dur(List<Map<String, String>> rows) => hms(rows.last['arrival_time']!) - hms(rows.first['departure_time']!);
  final out = <BusRow>[];
  groups.forEach((key, items) {
    final r = routes[key.$1]!;
    final code = (r['route_short_name']!.trim().isNotEmpty ? r['route_short_name']! : r['route_long_name']!).trim();
    final pats = <String, List<(Map<String, String>, List<Map<String, String>>)>>{};
    for (final it in items) {
      (pats[it.$2.map((x) => x['stop_id']).join('>')] ??= []).add(it);
    }
    List<(Map<String, String>, List<Map<String, String>>)>? best;
    var bestN = -1;
    pats.forEach((_, its) {
      final n = its.fold<int>(0, (s, it) => s + departures(it.$1, it.$2).length);
      if (n > bestN) {
        bestN = n;
        best = its;
      }
    });
    final its = best!;
    final tph = List<double>.filled(24, 0);
    for (final (t, rows) in items) {
      final f = freq[t['trip_id']];
      if (feed == 'b' && f != null) {
        for (final (a, b, h) in f) {
          for (var hh = 0; hh < 24; hh++) {
            final lo = math.max(a, hh * 3600), hi = math.min(b, hh * 3600 + 3600);
            if (hi > lo) tph[hh] += (hi - lo) / h;
          }
        }
      } else {
        final hh = hms(rows.first['departure_time']!) ~/ 3600;
        if (hh < 24) tph[hh] += 1;
      }
    }
    int run;
    if (feed == 'b') {
      run = jsRound(dur(its.first.$2) / 60);
    } else {
      final ds = its.map((it) => dur(it.$2)).toList()..sort();
      final n = ds.length;
      run = jsRound((n.isOdd ? ds[n ~/ 2] : (ds[n ~/ 2 - 1] + ds[n ~/ 2]) / 2) / 60);
    }
    String label;
    if (feed == 'b') {
      label = r['route_long_name']!.trim();
    } else {
      final counts = <String, int>{};
      for (final (t, _) in its) {
        counts.update(t['trip_headsign'] ?? '', (v) => v + 1, ifAbsent: () => 1);
      }
      label = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key.trim();
    }
    final pts = [
      for (final (_, rows) in [its.first])
        for (final row in rows)
          (step(stops[row['stop_id']]!.$1, 2.7), step(stops[row['stop_id']]!.$2, 101.25)),
    ];
    out.add(BusRow(code, feed, key.$2, label, tph, run, pts, shapeId: its.first.$1['shape_id'], stopIds: [for (final row in its.first.$2) row['stop_id']!]));
  });
  return out;
}

/// bus.txt: see [allBusRows].
String buildBus(Feed bus, Feed feeder, {required String accessed}) {
  final b = StringBuffer(_busHeader.replaceAll('{accessed}', accessed));
  for (final r in allBusRows(bus, feeder)) {
    b.writeln(r.line);
  }
  return b.toString();
}

/// live_ids.txt: the route_id the live feed has for Rapid KL buses (U5900) and the number riders
/// know (590). MRT feeder buses need no table: their live route_id is the number itself.
String buildLiveIds(Feed bus) => '# Live feed route_id|route number for Rapid KL buses (tool/update_data.dart).\n'
    '# Source: Prasarana GTFS static via api.data.gov.my, CC BY 4.0.\n'
    '${[
      for (final r in bus['routes.txt'])
        '${r['route_id']}|${[r['route_short_name'], r['route_long_name']].map((x) => (x ?? '').trim()).firstWhere((x) => x.isNotEmpty, orElse: () => '')}\n',
    ].join()}';

// ------------------------------------------------------------------ comparing files

/// Why a regenerated file differs from the shipped one, one line per difference.
List<String> explainKtm(String old, String now) {
  List<String> body(String s) => const LineSplitter().convert(s).where((l) => l.startsWith('P|')).toList();
  final a = body(old), b = body(now);
  final out = <String>[];
  if (const ListEquality().equals(a, b)) {
    if (old != now) out.add('Only the comment lines differ (access date).');
    return out;
  }
  final sa = a.toSet(), sb = b.toSet();
  String head(String l) {
    final f = l.split('|');
    return '${f[1]} ${f[2] == 'w' ? 'weekday' : 'weekend'} direction ${f[3]}, ${f[4].split(',').length} calls from ${f[4].split(':').first}';
  }

  for (final l in a.where((l) => !sb.contains(l))) {
    final f = l.split('|');
    final twin = b.where((x) => x.split('|').take(5).join('|') == f.take(5).join('|')).firstOrNull;
    if (twin != null) {
      out.add('${head(l)}: departures changed from ${f[5]} to ${twin.split('|')[5]}.');
    } else {
      out.add('${head(l)}: pattern no longer in the feed (${f[5].split(',').length} trips).');
    }
  }
  for (final l in b.where((l) => !sa.contains(l))) {
    final f = l.split('|');
    if (a.any((x) => x.split('|').take(5).join('|') == f.take(5).join('|'))) continue;
    out.add('${head(l)}: new pattern (${f[5].split(',').length} trips).');
  }
  if (out.isEmpty) out.add('Same patterns in a different order (the feed lists its trips in a new order).');
  return out;
}

List<String> explainBus(String old, String now) {
  Map<String, List<String>> body(String s) => {
        for (final l in const LineSplitter().convert(s).where((l) => l.isNotEmpty && !l.startsWith('#'))) l.split('|').take(3).join('|'): l.split('|'),
      };
  final a = body(old), b = body(now);
  final out = <String>[];
  for (final k in a.keys.where((k) => !b.containsKey(k))) {
    out.add('${k.replaceAll('|', ' ')}: route and direction no longer in the feed.');
  }
  for (final k in b.keys.where((k) => !a.containsKey(k))) {
    out.add('${k.replaceAll('|', ' ')}: new route or direction (${b[k]![3]}).');
  }
  for (final k in a.keys.where(b.containsKey)) {
    final x = a[k]!, y = b[k]!;
    final what = <String>[];
    if (x[3] != y[3]) what.add('label "${x[3]}" -> "${y[3]}"');
    if (x[4] != y[4]) {
      final p = decodeVarints(x[4]), q = decodeVarints(y[4]);
      final hours = [for (var h = 0; h < 24 && h < p.length && h < q.length; h++) if (p[h] != q[h]) '${h.toString().padLeft(2, '0')}h ${p[h] / 2}->${q[h] / 2}'];
      what.add('buses per hour ${hours.join(', ')}');
    }
    if (x[5] != y[5]) what.add('run ${x[5]} -> ${y[5]} min');
    if (x[6] != y[6]) {
      final p = decodeVarints(x[6]).length ~/ 2, q = decodeVarints(y[6]).length ~/ 2;
      what.add(p == q ? 'stop positions changed ($p stops)' : 'stop pattern $p -> $q stops');
    }
    if ((x.length > 7 ? x[7] : null) != (y.length > 7 ? y[7] : null)) what.add('weekend buses per hour changed');
    if (what.isNotEmpty) out.add('${k.replaceAll('|', ' ')}: ${what.join('; ')}.');
  }
  if (out.isEmpty && old != now) {
    final ka = a.keys.toList(), kb = b.keys.toList();
    out.add(const ListEquality().equals(ka, kb) ? 'Only the comment lines differ (access date).' : 'Same routes in a different order (the feed lists its trips in a new order).');
  }
  return out;
}

/// How many stop names came, went or changed.
List<String> explainStops(String old, String now) {
  Set<String> names(String s) => const LineSplitter().convert(s).where((l) => l.startsWith('S|')).toSet();
  final a = names(old), b = names(now);
  return ['${b.length} stop names, ${b.difference(a).length} new or changed, ${a.difference(b).length} no longer used.'];
}

List<String> explainLiveIds(String old, String now) {
  final a = const LineSplitter().convert(old).toSet(), b = const LineSplitter().convert(now).toSet();
  return [for (final x in b.difference(a)) 'new: $x', for (final x in a.difference(b)) 'gone: $x'];
}

class ListEquality {
  const ListEquality();
  bool equals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var k = 0; k < a.length; k++) {
      if (a[k] != b[k]) return false;
    }
    return true;
  }
}

// ------------------------------------------------------------------ rail changes

/// network.json line codes and the rapid-rail-kl route ids.
const Map<String, String> kRailRoutes = {'KJ': 'KJ', 'AG': 'AG', 'SP': 'PH', 'KG': 'KGL', 'PY': 'PYL', 'MR': 'MR', 'BRT': 'BRT', 'SA': 'SA'};

/// Station names compared without case, spaces, punctuation or the feeds' abbreviations.
const Map<String, String> _abbr = {'kg': 'kampung', 'jln': 'jalan', 'bdr': 'bandar', 'pel': 'pelabuhan', 'tanjong': 'tanjung', 'telok': 'teluk', 'tasek': 'tasik', 'sel': 'selatan', 'stn': ''};
String _norm(String s) => s.toLowerCase().split(RegExp(r'[^a-z0-9]+')).map((w) => _abbr[w] ?? w).join();

/// Rail stations that are new, gone or renamed in the feeds, and run times between adjacent
/// stations that changed by more than a minute, for a manual update of network.json and the
/// diagram.
List<String> railChanges(Map<String, dynamic> network, Feed rail, Feed ktmb) {
  final out = <String>[];
  final stations = (network['stations'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  final lines = (network['lines'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  // Stations
  final railStops = {for (final s in rail['stops.txt']) s['stop_id']!: s['stop_name']!};
  final ktmStopIds = <String>{};
  final ktmTrips = {for (final t in ktmb['trips.txt']) if (kKtmRoutes.containsKey(t['route_id'])) t['trip_id']!};
  for (final r in ktmb['stop_times.txt']) {
    if (ktmTrips.contains(r['trip_id'])) ktmStopIds.add('KTM-${r['stop_id']}');
  }
  final ktmNames = {for (final s in ktmb['stops.txt']) 'KTM-${s['stop_id']}': s['stop_name']!};
  final inNet = <String>{};
  for (final MapEntry(key: code, value: l) in lines.entries) {
    if (!kRailRoutes.containsKey(code) && !kKtmRoutes.containsValue(code)) continue;
    inNet.addAll((l['stops'] as List).cast<String>());
  }
  final feedIds = {...railStops.keys, ...ktmStopIds};
  for (final id in feedIds.difference(inNet)) {
    out.add('New station in the feed: $id ${railStops[id] ?? ktmNames[id] ?? ''}.');
  }
  for (final id in inNet.difference(feedIds)) {
    out.add('Station gone from the feed: $id ${stations[id]?['name'] ?? ''}.');
  }
  for (final id in inNet.intersection(feedIds)) {
    final feedName = railStops[id] ?? ktmNames[id] ?? '';
    final ours = stations[id]?['name'] as String? ?? '';
    final a = _norm(feedName), b = _norm(ours);
    if (a.isNotEmpty && a != b && !a.contains(b) && !b.contains(a)) out.add('Name differs: $id is "$ours" in network.json, "$feedName" in the feed.');
  }
  // Run times on frequency lines: one weekday trip per direction.
  final st = _stopTimesByTrip(rail);
  for (final MapEntry(key: code, value: rid) in kRailRoutes.entries) {
    final l = lines[code];
    if (l == null) continue;
    final ids = (l['stops'] as List).cast<String>(), t = (l['t'] as List).map((x) => (x as num).toDouble()).toList();
    final trips = rail['trips.txt'].where((x) => x['route_id'] == rid && x['service_id'] == 'MonFri').toList();
    final seen = <String>{};
    for (final tr in trips) {
      if (!seen.add(tr['direction_id'] ?? '')) continue;
      final rows = st[tr['trip_id']];
      if (rows == null) continue;
      final at = {for (final r in rows) r['stop_id']!: hms(r['departure_time']!) / 60};
      for (var k = 0; k + 1 < ids.length; k++) {
        final a = at[ids[k]], b = at[ids[k + 1]];
        if (a == null || b == null) continue;
        final feedMin = (b - a).abs(), ours = (t[k + 1] - t[k]).abs();
        if ((feedMin - ours).abs() > 1) {
          out.add('$code ${ids[k]}-${ids[k + 1]}: ${ours.toStringAsFixed(1)} min in network.json, ${feedMin.toStringAsFixed(1)} min in the feed (direction ${tr['direction_id']}).');
        }
      }
    }
  }
  // KTM run times: the longest weekday pattern per line and direction.
  final ktmSt = _stopTimesByTrip(ktmb);
  for (final MapEntry(key: rid, value: code) in kKtmRoutes.entries) {
    final l = lines[code];
    if (l == null) continue;
    final ids = (l['stops'] as List).cast<String>(), t = (l['t'] as List).map((x) => (x as num).toDouble()).toList();
    for (final dir in ['0', '1']) {
      List<Map<String, String>>? longest;
      for (final tr in ktmb['trips.txt'].where((x) => x['route_id'] == rid && x['service_id'] == 'komuter_weekday' && x['direction_id'] == dir)) {
        final rows = ktmSt[tr['trip_id']];
        if (rows != null && (longest == null || rows.length > longest.length)) longest = rows;
      }
      if (longest == null) continue;
      final at = {for (final r in longest) 'KTM-${r['stop_id']}': hms(r['departure_time']!) / 60};
      for (var k = 0; k + 1 < ids.length; k++) {
        final a = at[ids[k]], b = at[ids[k + 1]];
        if (a == null || b == null) continue;
        final feedMin = (b - a).abs(), ours = (t[k + 1] - t[k]).abs();
        if ((feedMin - ours).abs() > 1) {
          out.add('$code ${ids[k]}-${ids[k + 1]}: ${ours.toStringAsFixed(1)} min in network.json, ${feedMin.toStringAsFixed(1)} min in the feed (direction $dir).');
        }
      }
    }
  }
  return out;
}

/// Run times between neighbouring stations from the feeds themselves (owner, 13 Dec 2026:
/// "always use the real data, whether in diagram or anywhere"): for each rail and KTM line,
/// the median over every weekday trip, both directions, of the minutes between two stops next
/// to each other on our line. Writes them into the line's cumulative `t` in [network]; a
/// segment the feeds never run keeps its time. Returns what changed (more than 0.05 min).
List<String> railRunTimes(Map<String, dynamic> network, Feed rail, Feed ktmb) {
  final out = <String>[];
  final lines = (network['lines'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  double median(List<double> v) {
    v.sort();
    final n = v.length;
    return n.isOdd ? v[n ~/ 2] : (v[n ~/ 2 - 1] + v[n ~/ 2]) / 2;
  }

  void apply(String code, List<Map<String, String>> Function() trips, Map<String, List<Map<String, String>>> st, String Function(String) id) {
    final l = lines[code];
    if (l == null) return;
    final ids = (l['stops'] as List).cast<String>();
    final t = (l['t'] as List).map((x) => (x as num).toDouble()).toList();
    final samples = List.generate(ids.length - 1, (_) => <double>[]);
    final pos = {for (var k = 0; k < ids.length; k++) ids[k]: k};
    for (final tr in trips()) {
      final rows = st[tr['trip_id']];
      if (rows == null) continue;
      for (var r = 0; r + 1 < rows.length; r++) {
        final a = pos[id(rows[r]['stop_id']!)], b = pos[id(rows[r + 1]['stop_id']!)];
        if (a == null || b == null || (a - b).abs() != 1) continue;
        final m = (hms(rows[r + 1]['arrival_time'] ?? rows[r + 1]['departure_time']!) - hms(rows[r]['departure_time']!)).abs() / 60;
        samples[a < b ? a : b].add(m);
      }
    }
    final nt = [t.first];
    for (var k = 0; k + 1 < ids.length; k++) {
      final old = t[k + 1] - t[k];
      final seg = samples[k].isEmpty ? old : (median(samples[k]) * 10).round() / 10;
      if ((seg - old).abs() > 0.05) out.add('$code ${ids[k]}-${ids[k + 1]}: ${old.toStringAsFixed(1)} -> ${seg.toStringAsFixed(1)} min (median of ${samples[k].length} weekday runs).');
      nt.add(((nt.last + seg) * 10).round() / 10);
    }
    l['t'] = nt;
  }

  final st = _stopTimesByTrip(rail);
  for (final MapEntry(key: code, value: rid) in kRailRoutes.entries) {
    apply(code, () => rail['trips.txt'].where((x) => x['route_id'] == rid && x['service_id'] == 'MonFri').toList(), st, (s) => s);
  }
  final ktmSt = _stopTimesByTrip(ktmb);
  for (final MapEntry(key: rid, value: code) in kKtmRoutes.entries) {
    apply(code, () => ktmb['trips.txt'].where((x) => x['route_id'] == rid && x['service_id'] == 'komuter_weekday').toList(), ktmSt, (s) => 'KTM-$s');
  }
  return out;
}
