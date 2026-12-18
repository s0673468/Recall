/// Local to a single card render. Never retain this across layout passes.
class GreekGlosses {
  static const _alphabet = 'αβγδεζηθικλμνξοπρστυφχψω';
  static final _names =
      'alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega'
          .split(' ');
  static const _spoken = {
    'mu': 'myoo',
    'nu': 'noo',
    'xi': 'ksai',
    'tau': 'taw',
    'phi': 'fai',
    'chi': 'kai',
    'psi': 'sai',
  };
  static const _variants = {
    'ϵ': 'ε',
    'ϑ': 'θ',
    'ϕ': 'φ',
    'ς': 'σ',
    'ϱ': 'ρ',
    'ϖ': 'π',
  };
  static final _variantCommand = RegExp(
    r'^var(?=epsilon$|theta$|phi$|sigma$|rho$|pi$)',
  );
  static final _letter = RegExp('[Α-ΡΣ-Ωα-ωϵϑϕϱϖ]');
  static final _token = RegExp(r'\\[a-zA-Z]+|\\.|' + _letter.pattern);
  final _seen = <String>{};

  String? _take(String token) {
    final lower = token.toLowerCase();
    final String name;
    if (lower.startsWith(r'\')) {
      name = lower.substring(1).replaceFirst(_variantCommand, '');
      if (!_names.contains(name)) return null;
    } else {
      name = _names[_alphabet.indexOf(_variants[lower] ?? lower)];
    }
    if (!_seen.add(name)) return null;
    return _spoken[name] ?? name;
  }

  String formula(String source) => _token
      .allMatches(source)
      .map((m) => _take(m[0]!))
      .whereType<String>()
      .join(', ');

  Iterable<({int end, String name})> text(String source) sync* {
    for (final match in _letter.allMatches(source)) {
      final name = _take(match[0]!);
      if (name != null) yield (end: match.end, name: name);
    }
  }
}
