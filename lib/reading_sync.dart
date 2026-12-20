import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'catalog.dart';
import 'categories.dart';
import 'secure_transfer.dart';

// Only reading state and saved page translations travel. The library root, source
// filenames, PIN, title and private status are never accepted as updates.
Map<String, dynamic> readingState(Book b) => {
  'count': b.count,
  'index': b.index,
  'opened': b.touched,
  'stars': b.stars,
  'done': b.done,
  'favorite': b.data['favorite'] == true,
  'bookmarks': _marks(b.data['bookmarks'], b.count),
  for (final kind in BookLabelKind.values) kind.key: b.labels(kind),
  if (b.data['textPosition'] case final Map anchor) 'textPosition': anchor,
  if (b.data['stripPosition'] case final num position)
    'stripPosition': position,
};
List<int> _marks(Object? raw, int count) {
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
    'bookmarks': _marks(input['bookmarks'], count),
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

void applyReading(Book book, Object? data) {
  final next = checkedReading(data, book.count);
  final old = Map<String, dynamic>.of(book.data);
  try {
    book.data
      ..remove('stripPosition')
      ..remove('textPosition')
      ..addAll(next);
    book.save();
  } catch (_) {
    book.data
      ..clear()
      ..addAll(old);
    rethrow;
  }
}

Future<Map<String, dynamic>> _message(
  Stream<List<int>> body, {
  int limit = 4096,
}) async {
  final bytes = <int>[];
  await for (final chunk in body.timeout(const Duration(seconds: 10))) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException('Invalid progress message.');
    }
    bytes.addAll(chunk);
  }
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

Future<void> receiveReading(HttpRequest req, Book? book) async {
  final out = req.response;
  if (book == null ||
      !book.indexed ||
      req.contentLength < 0 ||
      req.contentLength > (1 << 20) + 4096) {
    out.statusCode = HttpStatus.forbidden;
    return;
  }
  final message = await _message(req, limit: (1 << 20) + 4096);
  if (message.containsKey('translations')) {
    if (message.length != 1) {
      throw const FormatException('Unexpected translation fields.');
    }
    book.saveTranslations(message['translations']);
  }
  if (message['write'] != null) {
    if (message['revision'] != revisionOf(readingState(book))) {
      out.statusCode = HttpStatus.conflict;
      return;
    }
    applyReading(book, message['write']);
  }
  final state = readingState(book);
  out.headers.contentType = ContentType.json;
  out.write(jsonEncode({'state': state, 'revision': revisionOf(state)}));
}

typedef ReadingChoice =
    Future<String?> Function(
      Map<String, dynamic> pc,
      Map<String, dynamic> tablet,
    );
Future<bool> syncReading(
  TransferPeer peer,
  String code,
  String digest,
  Book local,
  ReadingChoice choose, {
  HttpOverrides? overrides,
}) async {
  final client = peer.client(overrides: overrides);
  Future<Map<String, dynamic>?> call(Map<String, dynamic> data) async {
    final url = peer.uri.replace(path: '/progress');
    final req = await client.postUrl(url).timeout(const Duration(seconds: 10));
    req.followRedirects = false;
    req.headers.set('X-Code', code);
    req.headers.set('X-Mana-Content', digest);
    final bytes = utf8.encode(jsonEncode(data));
    req.contentLength = bytes.length;
    req.add(bytes);
    final response = await req.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;
    return _message(response, limit: 1 << 20);
  }

  try {
    final response = await call({});
    if (response == null) return false;
    final pc = readingState(local),
        tablet = checkedReading(response['state'], local.count);
    Future<bool> sendTranslations() async {
      final notes = local.data['translations'];
      if (notes == null) return true;
      return await call({'translations': notes}) != null;
    }

    if (revisionOf(pc) == revisionOf(tablet)) return sendTranslations();
    bool empty(Map<String, dynamic> a) =>
        a['index'] == 0 &&
        a['opened'] == 0 &&
        a['stars'] == 0 &&
        !a['done'] &&
        !a['favorite'];
    // Always keep the union of the two sets. A position conflict should
    // never throw away bookmarks or genres created on the other device.
    final shared = <String, dynamic>{};
    final pages = {
      ...pc['bookmarks'] as List<int>,
      ...tablet['bookmarks'] as List<int>,
    };
    if (pages.length > 32768) return false;
    shared['bookmarks'] = pages.toList()..sort();
    for (final kind in BookLabelKind.values) {
      final all = <String>[...pc[kind.key], ...tablet[kind.key]];
      if (all.map(categoryKey).toSet().length > maxCategoriesPerBook) {
        return false;
      }
      shared[kind.key] = normalizeCategories(all);
    }
    final fromPC = {...pc, ...shared}, fromTablet = {...tablet, ...shared};
    final sameReading =
        revisionOf({...fromPC, 'opened': 0}) ==
        revisionOf({...fromTablet, 'opened': 0});
    final action = sameReading
        ? (pc['opened'] >= tablet['opened'] ? 'pc' : 'tablet')
        : empty(pc)
        ? 'tablet'
        : empty(tablet)
        ? 'pc'
        : await choose(pc, tablet);
    if (action != 'pc' && action != 'tablet') return false;
    if (revisionOf(pc) != revisionOf(readingState(local))) return false;
    final merged = action == 'pc' ? fromPC : fromTablet;
    final revision = revisionOf(merged);
    if (revisionOf(tablet) != revision) {
      final saved = await call({
        'revision': response['revision'],
        'write': merged,
      });
      if (saved == null || saved['revision'] != revision) return false;
    }
    if (revisionOf(pc) != revision) {
      if (revisionOf(pc) != revisionOf(readingState(local))) return false;
      applyReading(local, merged);
    }
    return sendTranslations();
  } finally {
    client.close(force: true);
  }
}

Future<String?> chooseReading(
  BuildContext context,
  Book book,
  Map<String, dynamic> pc,
  Map<String, dynamic> tablet,
) => showDialog<String>(
  context: context,
  useRootNavigator: false,
  builder: (c) {
    Widget option(
      String name,
      String id,
      Map<String, dynamic> value,
    ) => ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(name),
      subtitle: Text(
        'Page ${value["index"] + 1} of ${value["count"]} · ${value["done"] ? "Finished" : "In progress"}\n${value["stars"]}/5 stars${value["favorite"] ? " · Favorite" : ""}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.pop(c, id),
    );
    return AlertDialog(
      scrollable: true,
      title: const Text('Which progress should both devices keep?'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(book.title),
            const Text(
              'Bookmarks, genres and categories from both devices will be combined.',
            ),
            option('This PC', 'pc', pc),
            option('Tablet', 'tablet', tablet),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Skip this book'),
        ),
      ],
    );
  },
);
