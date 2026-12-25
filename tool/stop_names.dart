// Bus stop names and codes as riders read them on the stop's sign, from the capitals of
// Prasarana's GTFS stops.txt ("PJ445 LRT TAMAN JAYA" -> PJ445, "LRT Taman Jaya").
// Plain Dart, used by tool/gtfs_build.dart; the words were checked against every stop the app's
// routes use (6,204 stops, December 2026).

/// Codes painted on bus stop signs: area letters and a number ("KL1082", "PPJ34"). "SS2",
/// "SEK 4" and "BLOK 34" are places, not codes, so the letters are listed.
final RegExp _code = RegExp(r'^(KL|AJ|PJ|SL|SA|KJ|SJ|PPJ|BD|LG|KS|SP)(\d{1,5}[A-Z]?)$');
final RegExp _leading = RegExp(r'^(KL|AJ|PJ|SL|SA|KJ|SJ|PPJ|BD|LG|KS|SP)(?: ?)(\d{1,5}[A-Z]?)\s+(?=\S)');

/// A mark of the operator's own in front of some names: "(M) ", "(M1) ".
final RegExp _mark = RegExp(r'^\(M\d?\)\s*');

/// Plain typing errors in the feed, put right.
const Map<String, String> _typos = {
  'SEKYEN': 'SEKSYEN', 'KORMERSIAL': 'KOMERSIAL', 'KUARTES': 'KUARTERS', 'EMPORER': 'EMPEROR', 'BUDDIST': 'BUDDHIST', 'BADMINTO': 'BADMINTON', 'WHINCHESTER': 'WINCHESTER',
};

/// Short words that are not initials although they have no vowel.
const Set<String> _words = {'BDR', 'BGN', 'BKT', 'BT', 'DR', 'HJ', 'JLN', 'KG', 'KJG', 'PDG', 'RD', 'SG', 'SKY', 'SPG', 'ST', 'STN', 'TGH', 'TMN'};

/// Initials that have a vowel: they stay in capitals.
const Set<String> _initials = {
  'AEON', 'AFC', 'AIA', 'AISB', 'ATM', 'AU', 'BTHO', 'BU', 'CAC', 'CIMB', 'CUEPACS', 'EDC', 'EON', 'FELCRA', 'FELDA', 'FINAS', 'FRIM', 'HICOM', 'HUKM', 'ID', 'IEM', 'II', 'IIC', 'III',
  'IIP', 'IKBN', 'IKEA', 'IKS', 'ILP', 'IMU', 'IOI', 'IPC', 'IPD', 'IPK', 'ISKL', 'IT', 'ITBM', 'IUKL', 'IV', 'IWK', 'JAKOA', 'JPAM', 'JUPEM', 'KAED', 'KAFA', 'KDU', 'KENMS', 'KIP',
  'KLIA', 'KPDNHEP', 'LEP', 'LTAT', 'MACC', 'MAKPEM', 'MAKSAK', 'MARA', 'MBSA', 'MCIS', 'MDEC', 'MITI', 'MMU', 'MPAJ', 'MQA', 'MSU', 'NIH', 'OBD', 'OC', 'OCBC', 'OUG', 'PERHILITAN',
  'PERKESO', 'PGA', 'PICC', 'PICOMS', 'PJU', 'PPA', 'PPAM', 'PPMU', 'PPUM', 'PUJ', 'REHDA', 'RISDA', 'SA', 'SAAS', 'SACC', 'SAMT', 'SAR', 'SBA', 'SIRIM', 'SMA', 'SMAP', 'SME', 'SMKA', 'SOGO', 'SRA',
  'SSAAS', 'SUK', 'TAMCO', 'TAR', 'TOC', 'TREC', 'TSI', 'TTDI', 'TUDM', 'UAB', 'UCSI', 'UDA', 'UEP', 'UIA', 'UIAM', 'UKM', 'UM', 'UMNO', 'UNISEL', 'UNITEN', 'UOA', 'UOB', 'UP', 'UPM',
  'USJ', 'UTAR', 'UTC', 'UTM',
};

/// Names with a spelling of their own.
const Map<String, String> _own = {'UITM': 'UiTM', 'MCD': 'McD', 'PJH': 'PjH', 'ICOOP': 'iCOOP', 'AMFIRST': 'AmFirst', 'AMBANK': 'AmBank', 'MYDIN': 'Mydin'};

/// "TAMAN SRI BAYU (OPP)" -> "Taman Sri Bayu (Opp)"; initials and codes stay in capitals.
String prettyStop(String raw) {
  var s = raw.trim().replaceFirst(_mark, '').replaceAll('~', ', ').replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'\s+([,.)])'), r'$1');
  s = s.replaceAllMapped(RegExp(r'\s+([,.)])'), (m) => m[1]!).replaceAllMapped(RegExp(r'([,/])(?=[A-Za-z(])'), (m) => m[1] == ',' ? ', ' : '/').replaceAll('/ ', '/');
  // The feed cuts names at 43 characters: an unclosed bracket at the end was cut in its word.
  s = s.replaceFirst(RegExp(r'\(BARA$'), '(BARAT)');
  final out = StringBuffer();
  var at = 0;
  for (final m in RegExp('[A-Za-z]+').allMatches(s)) {
    out.write(s.substring(at, m.start));
    at = m.end;
    final before = m.start > 0 ? s[m.start - 1] : '', after = m.end < s.length ? s[m.end] : '';
    out.write(_word(m[0]!, before, after, m.start > 1 ? s[m.start - 2] : ''));
  }
  out.write(s.substring(at));
  return out.toString();
}

bool _digit(String c) => c.isNotEmpty && c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;
bool _letter(String c) => RegExp('[A-Za-z]').hasMatch(c);

String _word(String w, String before, String after, String before2) {
  if (w != w.toUpperCase()) return w; // the feed's own spelling: UiTM, McD
  w = _typos[w] ?? w;
  String title() => w[0] + w.substring(1).toLowerCase();
  if (_own[w] case final own?) return own;
  // "JOSEPH'S", "MANBA'UL": small after the apostrophe; "D'VILLA", "'ULUM": a word of its own.
  if ((before == "'" || before == '’') && _letter(before2)) return w.length > 2 ? title() : w.toLowerCase();
  if (w.length == 1) return w; // "PINTU B", "K.L"
  if (_digit(before) && const {'TH', 'ND', 'RD', 'ST'}.contains(w)) return w.toLowerCase();
  if ((_digit(before) || _digit(after)) && w.length <= 3) return w; // "AU3", "P9N11", "14B"
  if (_words.contains(w)) return title();
  if (_initials.contains(w) || !RegExp('[AEIOU]').hasMatch(w)) return w;
  return title();
}

/// One stop's code and readable name from the feed's row. The feeder feed keeps the code in its
/// own column; the Rapid KL bus feed writes it in front of the name. No code: ''.
(String, String) stopSign(Map<String, String> row) {
  var name = row['stop_name']!.trim().replaceFirst(_mark, '');
  var code = (row['stop_code'] ?? '').trim();
  if (!_code.hasMatch(code)) code = ''; // DUMMY6
  final m = _leading.firstMatch(name);
  if (m != null) {
    if (code.isEmpty) code = '${m[1]}${m[2]}';
    name = name.substring(m.end);
  }
  return (code, prettyStop(name));
}
