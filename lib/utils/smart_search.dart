/// Matches every query fragment against the combined searchable fields.
///
/// Fragments may occur inside words and in any order, e.g. `сэ ку` matches
/// `Сэндвич с курицей`.
bool matchesSmartSearch(String query, Iterable<Object?> values) {
  final fragments = query
      .toLowerCase()
      .trim()
      .split(RegExp(r'\s+'))
      .where((fragment) => fragment.isNotEmpty)
      .toList(growable: false);
  if (fragments.isEmpty) return true;

  final searchableText = values
      .where((value) => value != null)
      .map((value) => value.toString().toLowerCase())
      .join(' ');
  return fragments.every((fragment) => searchableText.contains(fragment));
}
