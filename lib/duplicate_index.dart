part of 'catalog.dart';

/// Paths of copied books end in "source". Use the original name to identify
/// a ZIP comic, but never use its name, number or location as evidence.
typedef BookLocation = ({String path, String name});
BookLocation locationOf(Book b) => (path: b.path, name: b.name);
typedef DuplicateMatch = ({String original, bool sameFile});
typedef _Signature = ({int size, int time, int changed, bool comic});

class _Evidence {
  _Evidence(this.stamp);
  final _Signature stamp;
  String? bytes, directory, pages;
  bool inspected = false;
}

_Signature? _statBook(BookLocation item) {
  final stat = FileStat.statSync(item.path);
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
  return (
    size: stat.size,
    time: stat.modified.microsecondsSinceEpoch,
    changed: stat.changed.microsecondsSinceEpoch,
    comic: const {
      '.cbz',
      '.zip',
    }.contains(p.extension(item.name).toLowerCase()),
  );
}

/// Only a candidate filter until every page has been individually verified.
/// Manifest editions can have independent page IDs, layouts and covers.
String pageFingerprint(String path, bool verify, {bool plainOnly = false}) {
  final parsed = scanComic(path);
  if (plainOnly && parsed.manifest != null) {
    throw const FormatException('Distinct book edition');
  }
  final pages = parsed.scan.pages;
  return withZip(path, (zip) {
    final entries = {for (final h in zip) h.filename: h};
    if (entries.length != zip.length) {
      throw const FormatException('Ambiguous archive entries');
    }
    final fingerprints = <String>[];
    for (final page in pages) {
      final h = entries[page]!;
      if (h.uncompressedSize == 0) throw const FormatException('Empty page');
      fingerprints.add(
        verify
            ? sha256.convert(readManaEntry(h, maxPage)).toString()
            : '${h.uncompressedSize}/${h.crc32}',
      );
    }
    return '${pages.length}/${sha256.convert(utf8.encode(fingerprints.join(';')))}';
  }, requireComplete: true);
}

/// Session cache, scoped to one library. A changed file is rechecked.
/// First occurrence wins, so pass existing books before proposed additions.
class DuplicateIndex {
  Map<String, _Evidence> _known = {};
  Future<Map<String, DuplicateMatch>> compare(
    Iterable<BookLocation> entries, {
    Set<String>? incoming,
  }) async {
    final items = entries.toList();
    if (items.length < 2 || incoming?.isEmpty == true) return {};
    final result = await _runIndex(items, _known, incoming);
    _known = result.$1;
    return result.$2;
  }

  void clear() => _known = {};
}

// Keep the worker independent of Book widgets, streams and library locks.
Future<(Map<String, _Evidence>, Map<String, DuplicateMatch>)> _runIndex(
  List<BookLocation> items,
  Map<String, _Evidence> known,
  Set<String>? incoming,
) => Isolate.run(() => _compareBooks(items, known, incoming));

Future<(Map<String, _Evidence>, Map<String, DuplicateMatch>)> _compareBooks(
  List<BookLocation> items,
  Map<String, _Evidence> known,
  Set<String>? incoming,
) async {
  final files = <String, _Evidence>{};
  final bySize = <int, List<BookLocation>>{};
  final byPages = <String, List<BookLocation>>{};
  final result = <String, DuplicateMatch>{};

  for (final item in items) {
    if (files.containsKey(item.path)) continue;
    final stamp = _statBook(item);
    if (stamp == null) continue;
    final previous = known[item.path];
    final info = previous?.stamp == stamp ? previous! : _Evidence(stamp);

    files[item.path] = info;
    (bySize[stamp.size] ??= []).add(item);
    if (!stamp.comic) continue;
    if (!info.inspected) {
      try {
        info.directory = pageFingerprint(item.path, false, plainOnly: true);
      } catch (_) {
        // Unsupported, incomplete or manifest-based. Exact byte checks still apply.
      }
      info.inspected = true;
    }
    if (info.directory case final String key) (byPages[key] ??= []).add(item);
  }
  bool relevant(List<BookLocation> group) =>
      group.length > 1 &&
      (incoming == null || group.any((f) => incoming.contains(f.path)));
  final originals = <String, String>{};
  final paths = {for (final f in items) f.path: f};
  for (final sameSize in bySize.values.where(relevant)) {
    for (final file in sameSize) {
      final info = files[file.path]!;
      try {
        final hash = info.bytes ??=
            (await sha256.bind(File(file.path).openRead()).first).toString();
        if (_statBook(file) != info.stamp) continue;
        final first = originals.putIfAbsent(hash, () => file.path);
        if (first != file.path &&
            _statBook(paths[first]!) == files[first]!.stamp) {
          result[file.path] = (original: first, sameFile: true);
        }
      } catch (_) {
        /* A failed read can never prove a match. */
      }
    }
  }
  for (final group in byPages.values.where(relevant)) {
    final distinct = group.where((f) => !result.containsKey(f.path)).toList();
    if (distinct.length < 2) continue;
    final verified = <String, String>{};
    for (final file in distinct) {
      final info = files[file.path]!;
      try {
        final hash = info.pages ??= pageFingerprint(
          file.path,
          true,
          plainOnly: true,
        );
        if (_statBook(file) != info.stamp) continue;
        final first = verified.putIfAbsent(hash, () => file.path);
        if (first != file.path &&
            _statBook(paths[first]!) == files[first]!.stamp) {
          result[file.path] = (original: first, sameFile: false);
        }
      } catch (_) {
        /* Leave both books available when page verification fails. */
      }
    }
  }
  // A repack may itself have exact copies. Resolve them to the first book.
  for (final path in result.keys.toList()) {
    final match = result[path]!;
    final parent = result[match.original];
    if (parent != null) {
      result[path] = (original: parent.original, sameFile: false);
    }
  }
  return (files, result);
}

/// A matching series and number is a review hint, never proof. Keep
/// chapters, volumes, special editions and decimal numbers distinct.
String? issueIdentity(Labels book) {
  final series = book.series.toLowerCase().replaceAll(
    RegExp(r'[\s._\-:]+'),
    '',
  );
  final issue = book.issue.toLowerCase().trim();
  final match = RegExp(
    r'^(vol(?:ume)?\.?|v|book|ch(?:apter)?\.?|c|issue|#|ep\.?|part)\s*#?(\d+(?:\.\d+)?)(?:\s*·\s*(.+))?$',
  ).firstMatch(issue);
  if (series.isEmpty || match == null) return null;
  final unit = match[1]!;
  final kind = unit.startsWith('v')
      ? 'vol'
      : unit.startsWith('c')
      ? 'ch'
      : unit == 'issue'
      ? '#'
      : unit;
  final number = num.tryParse(match[2]!);
  if (number == null || !number.isFinite) return null;
  final suffix = match[3] ?? '';
  final edition = RegExp(r'^(se\d+|.*\d.*)$').hasMatch(suffix) ? suffix : '';
  return '$series/$kind/${number.toString().replaceFirst(RegExp(r'\.0$'), '')}/$edition';
}
