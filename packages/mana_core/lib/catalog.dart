import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'formats.dart';
import 'mana_format.dart';

typedef Labels = ({String series, String issue});
String clean(String s) => s
    .replaceAll(RegExp(r'[_\s]+'), ' ')
    .replaceAll(RegExp(r'^[ .-]+|[ .-]+$'), '')
    .trim();
String legacySeriesKey(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[\s._-]+'), '');

// EPUB titles can contain typographic apostrophes and end in "?, Vol. 1".
// Windows filenames cannot contain the question mark. Keep the display title
// intact and preserve meaningful distinctions such as C vs C++ and season IDs.
String _apostropheKey(String s) {
  final key = legacySeriesKey(s).replaceAll(RegExp('[‘’ʼ＇]'), "'");
  return key.replaceFirst(RegExp(r'(?<=[\p{L}\p{N}])\?,?$', unicode: true), '');
}

// A subtitle separator can become a dash in a filename. A comma left
// before a volume number isn't part of the series name. Preserve internal
// commas, numeric colons, symbols and sequel numbers.
String keyFor(String s) {
  final key = legacySeriesKey(s)
      .replaceAll(RegExp('[‘’ʼ＇]'), "'")
      .replaceAll(RegExp('[“”＂]'), '"')
      .replaceAll(RegExp('[‐‑‒–—\u00ad\u200b\ufeff]'), '')
      .replaceAll('，', ',')
      .replaceAll('？', '?')
      .replaceAll('：', ':')
      .replaceAll(RegExp(r'(?<=\p{L}):(?=\p{L})', unicode: true), '')
      .replaceFirst(RegExp(r'[,:]$'), '');
  return key.replaceFirst(RegExp(r'(?<=[\p{L}\p{N}])\?$', unicode: true), '');
}

// Find preferences and translation notes saved before key normalization.
Iterable<String> earlierSeriesKeys(String title) =>
    {_apostropheKey(title), legacySeriesKey(title)}..remove(keyFor(title));

Labels identify(String file, [String? info, ManaManifest? manifest]) {
  final base = p.basenameWithoutExtension(file);
  final cleaned = clean(
    base
        .replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\.(?!\d)|(?<!\d)\.'), ' '),
  );
  // Many downloads have an export ID before creator tags and the title.
  // Retain the original if stripping the ID would leave no useful name.
  final withoutId = clean(cleaned.replaceFirst(RegExp(r'^\d{5,}\s+'), ''));
  final title = withoutId.isNotEmpty ? withoutId : cleaned;
  final explicit = RegExp(
    r'[\s.-]((?:vol(?:ume)?|v|ch(?:apter)?|c|issue|book|#)\.?\s*#?\d+(?:\.\d+)?)(?![\p{L}\d])',
    unicode: true,
    caseSensitive: false,
  );
  final matches = explicit.allMatches(title).toList();
  final tail = RegExp(
    r'[\s.-](\d{1,4}(?:\.\d+)?)(?:\s*-\s*(SE\d+))?$',
    caseSensitive: false,
  ).firstMatch(title);
  var series = title, issue = '';
  if (matches.isNotEmpty) {
    series = clean(title.substring(0, matches.first.start));
    issue = matches
        .map((m) {
          final label = m[1]!.toLowerCase();
          final kind = label.startsWith('v')
              ? 'Vol. '
              : label.startsWith('c')
              ? 'Ch. '
              : label.startsWith('book')
              ? 'Book '
              : '#';
          return '$kind${num.parse(RegExp(r'\d+(?:\.\d+)?').firstMatch(label)![0]!)}';
        })
        .join(' · ');
  } else if (tail != null && !RegExp(r'^(19|20)\d\d$').hasMatch(tail[1]!)) {
    series = clean(title.substring(0, tail.start));
    issue = '#${num.parse(tail[1]!)}';
    if (tail[2] != null) {
      issue += ' · ${tail[2]!.toUpperCase()}';
    }
  }
  // Keep the punctuation and numbers in the publication title verbatim.
  // ComicInfo can still refine series and issue.
  if (manifest != null) {
    final declared = manifest.series ?? manifest.title;
    if (declared.isNotEmpty) {
      series = declared;
      issue = '';
    }
    issue = manifest.issue ?? issue;
  }
  if (info != null) {
    try {
      final root = XmlDocument.parse(info).rootElement;
      String field(String tag) => root.getElement(tag)?.innerText.trim() ?? '';
      if (field('Series').isNotEmpty) {
        series = field('Series');
      }
      if (field('Number').isNotEmpty) {
        issue = '#${field('Number')}';
      }
      if (issue.isEmpty && (manifest == null || field('Title') != series)) {
        issue = field('Title');
      }
    } on XmlException {
      /* Fall back to the filename. */
    }
  }
  return (series: series.isEmpty ? base : series, issue: issue);
}

typedef Scan = ({List<String> pages, String? metadata});
// Keep local headers lazy. Seeking to every page on each turn is very
// expensive on large books and slow storage.
T withZip<T>(
  String path,
  T Function(List<ZipFileHeader> zip) read, {
  bool requireComplete = false,
}) {
  final stream = InputFileStream(path);
  try {
    final directory = ZipDirectory()..read(stream);
    if (directory.filePosition < 0) {
      throw const FormatException(
        'Missing ZIP directory. Check for an incomplete or damaged download.',
      );
    }
    // A partial listing can still let a reader open a few pages. Never
    // treat it as a complete basis for duplicate comparisons.
    if (requireComplete &&
        directory.fileHeaders.length !=
            directory.totalCentralDirectoryEntries) {
      throw const FormatException('Incomplete ZIP directory.');
    }
    return read(directory.fileHeaders);
  } finally {
    stream.closeSync();
  }
}

Scan scan(String path) => scanComic(path).scan;

// Keep scan()'s record compatible with callers that only need the page list
// and ComicInfo. Import additionally needs the validated publication metadata.
typedef ComicScan = ({Scan scan, ManaManifest? manifest});

ComicScan scanComic(String path) => withZip(path, (zip) {
  // A declared but malformed profile must propagate the validation error. Only
  // an unrecognized archive can fall back to a naturally sorted image list.
  final manifest = readManaManifest(zip);
  final names = <String>{};
  String? info;
  for (final entry in zip) {
    final name = entry.filename;
    if (hiddenEntry(name)) continue;
    final file = p.posix.basename(name.replaceAll('\\', '/'));
    if (file.toLowerCase() == 'comicinfo.xml' &&
        entry.uncompressedSize < 512000) {
      try {
        final bytes = readManaEntry(entry, 512000);
        info = utf8.decode(bytes, allowMalformed: true);
      } catch (_) {
        // An unreadable optional metadata file should not hide the pages.
      }
    }
    if (manifest == null &&
        images.contains(p.posix.extension(file).toLowerCase())) {
      if (entry.uncompressedSize > maxPage) {
        throw const FormatException('Page larger than 64 MB');
      }
      names.add(name);
    }
  }
  final pages = manifest == null
      ? (names.toList()
          ..sort((a, b) => compareNatural(a.toLowerCase(), b.toLowerCase())))
      : [for (final page in manifest.pages) page.path];
  if (pages.isEmpty) {
    throw const FormatException('No image pages found');
  }
  return (scan: (pages: pages, metadata: info), manifest: manifest);
});

Uint8List extract(String path, String page, {bool bounded = false}) =>
    withZip(path, (zip) {
      if (bounded) {
        final entry = zip.where((e) => e.filename == page).singleOrNull;
        if (entry == null) {
          throw const FormatException(
            'A declared page is missing or duplicated.',
          );
        }
        return readManaEntry(entry, maxPage);
      }
      final entry = zip.lastWhereOrNull((e) => e.filename == page);
      if (entry == null) {
        throw const FormatException('Page missing from the archive.');
      }
      return readManaEntry(entry, maxPage);
    });
