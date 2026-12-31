/// Chaves de ordenação fracionárias (base 62). Sempre é possível gerar
/// uma chave entre duas outras, então mover um bloco altera só ele mesmo.
const _digits = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
const _base = 62;

int _val(String s, int i) => i < s.length ? _digits.indexOf(s[i]) : 0;

/// Gera uma chave estritamente entre [a] e [b]. null = sem limite.
String keyBetween(String? a, String? b) {
  final lo = a ?? '';
  if (b != null && lo.compareTo(b) >= 0) {
    throw ArgumentError('keyBetween: $a >= $b');
  }
  final out = StringBuffer();
  var i = 0;
  var upperBound = b != null;
  while (true) {
    final dl = _val(lo, i);
    final dh = (upperBound && i < b!.length) ? _val(b, i) : _base;
    if (dh - dl > 1) {
      out.write(_digits[(dl + dh) ~/ 2]);
      final res = out.toString();
      if (res.compareTo(lo) > 0 && (b == null || res.compareTo(b) < 0)) {
        return res;
      }
    }
    out.write(_digits[dl]);
    if (dh > dl) upperBound = false;
    i++;
  }
}

String keyAfter(String? a) => keyBetween(a, null);
String keyBefore(String? b) => keyBetween(null, b);
