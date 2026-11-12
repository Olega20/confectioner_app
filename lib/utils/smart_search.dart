/// Matches every query fragment against the combined searchable fields.
///
/// Fragments may occur inside words and in any order, e.g. \`сэ ку\` matches
/// \`Сэндвич с курицей\`. Punctuation and ё/е differences are ignored.
bool matchesSmartSearch(String query, Iterable<Object?> values) {
  String normalize(String value) => value
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^a-z0-9а-я]+', unicode: true), ' ')
      .trim();

  final fragments = normalize(query)
      .split(RegExp(r'\s+'))
      .where((fragment) => fragment.isNotEmpty)
      .toList(growable: false);
  if (fragments.isEmpty) return true;

  final searchableText = normalize(
    values
        .where((value) => value != null)
        .map((value) => value.toString())
        .join(' '),
  );
  return fragments.every(searchableText.contains);
}
