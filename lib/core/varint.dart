/// Text varint codec used by assets/data/bus.txt (see docs/DATA.md).
///
/// Each number is zigzag encoded (0, -1, 1, -2 ... -> 0, 1, 2, 3 ...) and written
/// as little-endian 5-bit groups: continuation digits `G..Z 0..9 - _` and one
/// terminal digit `a..z A..F`. Example: 1500 -> zigzag 3000 -> "49c".
const String _term = 'abcdefghijklmnopqrstuvwxyzABCDEF';
const String _cont = 'GHIJKLMNOPQRSTUVWXYZ0123456789-_';

final Map<int, int> _termVal = {for (var k = 0; k < 32; k++) _term.codeUnitAt(k): k};
final Map<int, int> _contVal = {for (var k = 0; k < 32; k++) _cont.codeUnitAt(k): k};

List<int> decodeVarints(String s) {
  final out = <int>[];
  var z = 0, m = 1;
  for (final cu in s.codeUnits) {
    final c = _contVal[cu];
    if (c != null) {
      z += c * m;
      m *= 32;
      continue;
    }
    z += (_termVal[cu] ?? 0) * m;
    out.add(z.isOdd ? -(z + 1) ~/ 2 : z ~/ 2);
    z = 0;
    m = 1;
  }
  return out;
}

String encodeVarint(int n) {
  var z = n >= 0 ? 2 * n : -2 * n - 1;
  final b = StringBuffer();
  while (z >= 32) {
    b.write(_cont[z & 31]);
    z >>= 5;
  }
  b.write(_term[z]);
  return b.toString();
}
