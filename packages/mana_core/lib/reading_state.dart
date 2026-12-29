import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'categories.dart';

List<int> checkedBookmarks(Object? raw, int count) {
  if (raw == null) return [];
  if (raw is! List ||
      raw.length > 32768 ||
      raw.any((v) => v is! int || v < 0 || v >= count)) {
    throw const FormatException('Invalid bookmark list.');
  }
  return raw.cast<int>().toSet().toList()..sort();
}

List<String> _labels(Object? raw) {
  if (raw == null) return [];
  if (raw is! List || raw.length > maxCategoriesPerBook) {
    throw const FormatException('Invalid book labels.');
  }
  final values = normalizeCategories(raw);
  if (values.length != raw.length) {
    throw const FormatException('Invalid book label.');
  }
  return values;
}

String revisionOf(Map<String, dynamic> state) =>
    sha256.convert(utf8.encode(jsonEncode(state))).toString();

Map<String, dynamic> checkedReading(Object? input, int count) {
  if (input is! Map || input['count'] != count || count <= 0) {
    throw const FormatException('Different edition or unreadable book.');
  }
  int number(Object? value, int max) {
    if (value is! int || value < 0 || value > max) {
      throw const FormatException('Invalid position.');
    }
    return value;
  }

  bool flag(Object? value) {
    if (value is! bool) throw const FormatException('Invalid reading status.');
    return value;
  }

  double fraction(Object? v, double bound) {
    if (v is! num || !v.isFinite || v < (bound == 1 ? 0 : -2) || v > bound) {
      throw const FormatException('Invalid page position.');
    }
    return v.toDouble();
  }

  final index = number(input['index'], count - 1);
  final anchor = input['textPosition'];
  return {
    'count': count,
    'index': index,
    'opened': number(input['opened'], 8640000000000000),
    'stars': number(input['stars'], 5),
    'done': flag(input['done']),
    'favorite': flag(input['favorite']),
    'bookmarks': checkedBookmarks(input['bookmarks'], count),
    for (final kind in BookLabelKind.values) kind.key: _labels(input[kind.key]),
    if (anchor is Map && anchor['page'] == index)
      'textPosition': {
        'page': index,
        'offset': number(anchor['offset'], 1 << 30),
        'fraction': fraction(anchor['fraction'], 3),
      },
    if (input['stripPosition'] != null)
      'stripPosition': fraction(input['stripPosition'], 1),
  };
}
