// Builds assets/data/tracks.txt: the real course of every rail line and bus route, so the
// street map does not draw straight lines between stations.
//
//   dart run tool/build_tracks.dart
//
// Sources (all open, credited in the app):
// - LRT, MRT, monorail, BRT: shapes.txt of Prasarana's rapid-rail-kl GTFS (CC BY 4.0), cut at
//   each station.
// - KTM Komuter and the airport lines: OpenStreetMap railway tracks (ODbL), saved in
//   tool/data/osm_rail.json; the shortest way along the tracks between adjacent stations.
// - Rapid KL and MRT feeder buses: shapes.txt of their GTFS feeds, cut at each stop.
// Feeds are read from build/gtfs/*.zip (dart run tool/update_data.dart --check downloads them).
//
// Format: R|line|stationA|stationB|points   (adjacent stations in network.json order)
//         B|code|feed|direction|hop;hop;... (one hop per pair of stops, as in bus.txt)
// Points are latitude, longitude in 0.00001° steps: the first pair absolute, then differences,
// in the text varint of lib/core/varint.dart. Lines are simplified to within 8 m.
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:proxiride/core/varint.dart';

import 'gtfs_build.dart';
import 'update_data.dart' show readZip;

typedef P = (double, double); // lat, lon

const Map<String, String> kRailShapes = {
  'KJ': 'shp_KJ_0', 'AG': 'shp_AG_0', 'SP': 'shp_PH_0', 'KG': 'shp_MRT_0', 'PY': 'shp_PYL_0', 'MR': 'shp_MR_0', 'BRT': 'shp_BRT_0', 'SA': 'shp_SA_0',
};

/// Metres between two points (flat earth: fine at this scale).
double metres(P a, P b) {
  final x = (b.$2 - a.$2) * 111320 * math.cos(a.$1 * math.pi / 180), y = (b.$1 - a.$1) * 110574;
  return math.sqrt(x * x + y * y);
}

/// Closest point to [p] on the stretch a–b: (distance in metres, share along it, the point).
(double, double, P) project(P p, P a, P b) {
  final kx = 111320 * math.cos(a.$1 * math.pi / 180), ky = 110574.0;
  final dx = (b.$2 - a.$2) * kx, dy = (b.$1 - a.$1) * ky;
  final px = (p.$2 - a.$2) * kx, py = (p.$1 - a.$1) * ky;
  final len2 = dx * dx + dy * dy;
  final f = len2 == 0 ? 0.0 : ((px * dx + py * dy) / len2).clamp(0.0, 1.0);
  final q = (a.$1 + (b.$1 - a.$1) * f, a.$2 + (b.$2 - a.$2) * f);
  return (metres(p, q), f, q);
}

/// Douglas-Peucker: drops points within [tol] metres of the simplified line.
List<P> simplify(List<P> pts, double tol) {
  if (pts.length < 3) return pts;
  final keep = List<bool>.filled(pts.length, false)
    ..[0] = true
    ..[pts.length - 1] = true;
  final stack = <(int, int)>[(0, pts.length - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    var worst = -1.0, at = -1;
    for (var i = a + 1; i < b; i++) {
      final d = project(pts[i], pts[a], pts[b]).$1;
      if (d > worst) {
        worst = d;
        at = i;
      }
    }
    if (worst > tol) {
      keep[at] = true;
      stack
        ..add((a, at))
        ..add((at, b));
    }
  }
  return [for (var i = 0; i < pts.length; i++) if (keep[i]) pts[i]];
}

String encodePoints(List<P> pts) {
  final b = StringBuffer();
  var (py, px) = (0, 0);
  for (final (lat, lon) in pts) {
    final y = (lat * 1e5).round(), x = (lon * 1e5).round();
    b
      ..write(encodeVarint(y - py))
      ..write(encodeVarint(x - px));
    (py, px) = (y, x);
  }
  return b.toString();
}

/// Cuts [shape] at the points nearest to [stops], in order along the shape. Null when a stop is
/// more than [maxOff] metres from it or the order does not fit.
List<List<P>>? cutAtStops(List<P> shape, List<P> stops, {double maxOff = 350}) {
  final cuts = <(int, P)>[]; // segment index of the cut, the cut point
  var from = 0;
  for (final s in stops) {
    var best = double.infinity, bi = -1;
    P? bq;
    // Search ahead along the shape; loops may pass near a stop twice, so take the first close
    // pass after the previous stop.
    for (var i = from; i + 1 < shape.length; i++) {
      final (d, _, q) = project(s, shape[i], shape[i + 1]);
      if (d < best - 1e-9) {
        best = d;
        bi = i;
        bq = q;
      }
      // A loop passes the same street twice: take the first close pass, not the closer one later.
      if (best < 80 && d > best + 200) break;
    }
    if (bi < 0 || best > maxOff) return null;
    cuts.add((bi, bq!));
    from = bi;
  }
  return [
    for (var k = 0; k + 1 < cuts.length; k++) [cuts[k].$2, for (var i = cuts[k].$1 + 1; i <= cuts[k + 1].$1; i++) shape[i], cuts[k + 1].$2],
  ];
}

Map<String, List<P>> readShapes(Feed f) {
  final raw = <String, List<(int, P)>>{};
  for (final r in f['shapes.txt']) {
    (raw[r['shape_id']!] ??= []).add((int.parse(r['shape_pt_sequence']!), (double.parse(r['shape_pt_lat']!), double.parse(r['shape_pt_lon']!))));
  }
  return {for (final e in raw.entries) e.key: [for (final x in (e.value..sort((a, b) => a.$1.compareTo(b.$1)))) x.$2]};
}

/// OpenStreetMap tracks as a graph: node id -> position and neighbours.
class TrackGraph {
  TrackGraph(Map<String, dynamic> osm, bool Function(Map<String, dynamic> tags) want) {
    for (final w in (osm['elements'] as List).cast<Map<String, dynamic>>()) {
      if (w['type'] != 'way' || !want((w['tags'] as Map).cast<String, dynamic>())) continue;
      final ids = (w['nodes'] as List).cast<int>(), geo = (w['geometry'] as List).cast<Map<String, dynamic>>();
      for (var k = 0; k < ids.length; k++) {
        pos[ids[k]] = ((geo[k]['lat'] as num).toDouble(), (geo[k]['lon'] as num).toDouble());
        if (k > 0) {
          (adj[ids[k - 1]] ??= []).add(ids[k]);
          (adj[ids[k]] ??= []).add(ids[k - 1]);
        }
      }
    }
  }
  final pos = <int, P>{};
  final adj = <int, List<int>>{};

  /// OpenStreetMap tracks are sometimes drawn with small gaps where two pieces should meet:
  /// join loose ends to any track point within [gap] metres.
  void bridgeGaps(double gap) {
    final ends = [for (final e in adj.entries) if (e.value.length == 1) e.key];
    for (final a in ends) {
      final pa = pos[a]!;
      pos.forEach((b, pb) {
        if (b == a || adj[a]!.contains(b)) return;
        if (metres(pa, pb) <= gap) {
          adj[a]!.add(b);
          adj[b]!.add(a);
        }
      });
    }
  }

  /// Track points within [within] metres of [p], nearest first, with their distances.
  List<(int, double)> near(P p, double within, {int max = 8}) {
    final out = <(int, double)>[];
    pos.forEach((id, q) {
      final d = metres(p, q);
      if (d < within) out.add((id, d));
    });
    out.sort((a, b) => a.$2.compareTo(b.$2));
    return out.take(max).toList();
  }

  /// Shortest way from any of [from] to any of [to] (each with the metres to walk onto it),
  /// so a station next to two parallel tracks takes the one that leads somewhere sensible.
  (List<P>, double)? bestPath(List<(int, double)> from, List<(int, double)> to) {
    final dist = <int, double>{}, prev = <int, int>{};
    final goal = {for (final (id, d) in to) id: d};
    final heap = SplayTreeSet<(double, int)>((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
    for (final (id, d) in from) {
      if (d < (dist[id] ?? double.infinity)) {
        dist[id] = d;
        heap.add((d, id));
      }
    }
    int? end;
    var bestTotal = double.infinity;
    while (heap.isNotEmpty) {
      final (d, u) = heap.first;
      heap.remove(heap.first);
      if (d >= bestTotal) break;
      if (d > (dist[u] ?? double.infinity)) continue;
      final g = goal[u];
      if (g != null && d + g < bestTotal) {
        bestTotal = d + g;
        end = u;
      }
      for (final v in adj[u] ?? const <int>[]) {
        final nd = d + metres(pos[u]!, pos[v]!);
        if (nd < (dist[v] ?? double.infinity)) {
          final old = dist[v];
          if (old != null) heap.remove((old, v));
          dist[v] = nd;
          prev[v] = u;
          heap.add((nd, v));
        }
      }
    }
    if (end == null) return null;
    final out = <P>[pos[end]!];
    for (var v = end; prev.containsKey(v);) {
      v = prev[v]!;
      out.add(pos[v]!);
    }
    return (out.reversed.toList(), bestTotal);
  }

  int? nearest(P p, double within) {
    int? best;
    var bd = within;
    pos.forEach((id, q) {
      final d = metres(p, q);
      if (d < bd) {
        bd = d;
        best = id;
      }
    });
    return best;
  }

  List<P>? path(int a, int b) {
    final dist = <int, double>{a: 0}, prev = <int, int>{};
    final heap = SplayTreeSet<(double, int)>((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2))..add((0, a));
    while (heap.isNotEmpty) {
      final (d, u) = heap.first;
      heap.remove(heap.first);
      if (u == b) break;
      if (d > (dist[u] ?? double.infinity)) continue;
      for (final v in adj[u] ?? const <int>[]) {
        final nd = d + metres(pos[u]!, pos[v]!);
        if (nd < (dist[v] ?? double.infinity)) {
          final old = dist[v];
          if (old != null) heap.remove((old, v));
          dist[v] = nd;
          prev[v] = u;
          heap.add((nd, v));
        }
      }
    }
    if (!dist.containsKey(b)) return null;
    final out = <P>[pos[b]!];
    for (var v = b; v != a;) {
      v = prev[v]!;
      out.add(pos[v]!);
    }
    return out.reversed.toList();
  }
}

Future<void> main(List<String> args) async {
  final network = jsonDecode(File('assets/data/network.json').readAsStringSync()) as Map<String, dynamic>;
  final stations = (network['stations'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  final lines = (network['lines'] as Map<String, dynamic>).cast<String, Map<String, dynamic>>();
  P st(String id) => ((stations[id]!['lat'] as num).toDouble(), (stations[id]!['lon'] as num).toDouble());
  final out = StringBuffer('# Real courses of rail lines and bus routes for the street map (tool/build_tracks.dart).\n'
      '# Sources: Prasarana GTFS shapes via data.gov.my (CC BY 4.0); KTM and airport rail tracks © OpenStreetMap contributors (ODbL).\n'
      '# R|line|stationA|stationB|points  B|code|feed|direction|hop;hop;...  points: lat,lon in 0.00001 deg steps, zigzag varint, first absolute then differences\n');
  final report = <String>[];
  var straight = 0, done = 0;

  // Prasarana rail: official shapes.
  final rail = readZip(File('build/gtfs/rail.zip').readAsBytesSync());
  final railShapes = readShapes(rail);
  for (final MapEntry(key: code, value: shapeId) in kRailShapes.entries) {
    final ids = (lines[code]!['stops'] as List).cast<String>();
    var shape = railShapes[shapeId]!;
    // The shape may run the other way from network.json's station order.
    if (metres(shape.first, st(ids.first)) > metres(shape.last, st(ids.first))) shape = shape.reversed.toList();
    final parts = cutAtStops(shape, ids.map(st).toList());
    if (parts == null) {
      report.add('$code: stations do not sit on $shapeId; drawn straight');
      straight += ids.length - 1;
      continue;
    }
    for (var k = 0; k < parts.length; k++) {
      out.writeln('R|$code|${ids[k]}|${ids[k + 1]}|${encodePoints(simplify(parts[k], 8))}');
      done++;
    }
  }

  // KTM Komuter and airport rail: OpenStreetMap tracks.
  final osm = jsonDecode(File('tool/data/osm_rail.json').readAsStringSync()) as Map<String, dynamic>;
  final ktm = TrackGraph(osm, (t) => t['name'] != 'ERL' && t['name'] != 'KLIA Transit');
  final erl = TrackGraph(osm, (t) => t['name'] == 'ERL' || t['name'] == 'KLIA Transit');
  ktm.bridgeGaps(40);
  erl.bridgeGaps(40);
  for (final code in ['SB', 'PK', 'KE', 'KT']) {
    final g = code == 'KE' || code == 'KT' ? erl : ktm;
    final ids = (lines[code]!['stops'] as List).cast<String>();
    for (var k = 0; k + 1 < ids.length; k++) {
      final a = st(ids[k]), b = st(ids[k + 1]);
      final found = g.bestPath(g.near(a, 600), g.near(b, 600));
      final p = found?.$1;
      final len = found?.$2 ?? 0;
      if (p == null || len > metres(a, b) * 2.2 + 1500) {
        report.add('$code ${ids[k]}-${ids[k + 1]}: ${p == null ? 'no track found' : 'track path ${(len / 1000).toStringAsFixed(1)} km for ${(metres(a, b) / 1000).toStringAsFixed(1)} km'}; drawn straight');
        straight++;
        continue;
      }
      out.writeln('R|$code|${ids[k]}|${ids[k + 1]}|${encodePoints(simplify([a, ...p, b], 8))}');
      done++;
    }
  }

  // Buses: their own shapes, cut at the stops the app keeps (bus.txt).
  var busDone = 0, busStraight = 0;
  final feederFeed = readZip(File('build/gtfs/feeder.zip').readAsBytesSync()), busFeed = readZip(File('build/gtfs/bus.zip').readAsBytesSync());
  final rows = allBusRows(busFeed, feederFeed);
  for (final (f, feed) in [(feederFeed, 'f'), (busFeed, 'b')]) {
    final shapes = readShapes(f);
    final stopPos = {for (final s in f['stops.txt']) s['stop_id']!: (double.parse(s['stop_lat']!), double.parse(s['stop_lon']!))};
    for (final r in rows.where((r) => r.feed == feed)) {
      // Stops that bus.txt merges (same 0.0003° cell in a row) are merged here too.
      final kept = <P>[];
      (int, int)? last;
      for (final id in r.stopIds) {
        final p = stopPos[id]!;
        final cell = (step(p.$1, 2.7), step(p.$2, 101.25));
        if (cell != last) kept.add(p);
        last = cell;
      }
      final shape = r.shapeId == null ? null : shapes[r.shapeId];
      final parts = shape == null ? null : cutAtStops(shape, kept, maxOff: 600);
      if (parts == null) {
        busStraight++;
        report.add('bus ${r.code} $feed ${r.dir}: ${shape == null ? 'no shape' : 'stops off the shape'}; drawn straight');
        continue;
      }
      out.writeln('B|${r.code}|$feed|${r.dir}|${parts.map((h) => encodePoints(simplify(h, 8))).join(';')}');
      busDone++;
    }
  }

  File('assets/data/tracks.txt').writeAsStringSync(out.toString());
  stdout.writeln('Rail: $done segments on real tracks, $straight straight. Buses: $busDone routes on their roads, $busStraight straight.');
  stdout.writeln('assets/data/tracks.txt: ${(out.length / 1024).round()} KB');
  for (final r in report) {
    stdout.writeln('  - $r');
  }
}
