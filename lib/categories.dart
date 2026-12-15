enum BookLabelKind {
  genre('genres'),
  subgenre('subgenres'),
  category('categories');

  const BookLabelKind(this.key);
  final String key;
}

/// Each label group on a book has its own limit.
const maxCategoriesPerBook = 64;
const maxCategoryLength = 80;

final _spaces = RegExp(r'\s+');
final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');

String _label(String value) => value.trim().replaceAll(_spaces, ' ');

/// Keep punctuation meaningful, for example in "Sci-Fi" or "C++".
String categoryKey(String value) => _label(value).toLowerCase();

/// Keep the first spelling and order. Existing labels come first when
/// merging provider suggestions, so the limit never displaces a manual tag.
List<String> normalizeCategories(Iterable<Object?> values) {
  final labels = <String, String>{};
  for (final value in values) {
    if (value is! String || _control.hasMatch(value.trim())) continue;
    final label = _label(value);
    if (label.isEmpty || label.runes.length > maxCategoryLength) continue;
    labels.putIfAbsent(label.toLowerCase(), () => label);
    if (labels.length == maxCategoriesPerBook) break;
  }
  return labels.values.toList();
}
