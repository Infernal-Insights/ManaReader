import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart' show ZipFileHeader, getCrc32;
import 'package:path/path.dart' as p;

import 'formats.dart' show hiddenEntry, maxPage;

const manaMarker = 'mana-format';
const manaManifestName = 'manifest.json';
const divinaProfile = 'https://readium.org/webpub-manifest/profiles/divina';
const manaProfile =
    'https://github.com/Infernal-Insights/ManaReader/blob/main/docs/mana-book-format.md';
const manaContext = 'https://readium.org/webpub-manifest/context.jsonld';
const manaIssueProperty =
    'https://github.com/Infernal-Insights/ManaReader#issue';
const manaMaxPixels = 64 * 1024 * 1024;
const _maxManifest = 2 * 1024 * 1024;
const _maxReadingOrder = 20000;

const _mediaTypes = {
  '.jpeg': 'image/jpeg',
  '.jpg': 'image/jpeg',
  '.png': 'image/png',
  '.webp': 'image/webp',
  '.bmp': 'image/bmp',
  '.gif': 'image/gif',
};

String? manaMediaType(String path) =>
    _mediaTypes[p.posix.extension(path).toLowerCase()];

String manaHref(String path) =>
    path.split('/').map(Uri.encodeComponent).join('/');

class ManaPage {
  const ManaPage({
    required this.path,
    this.id,
    this.mediaType,
    this.width,
    this.height,
    this.placement,
    this.isCover = false,
  });

  final String path;
  final String? id, mediaType, placement;
  final int? width, height;
  final bool isCover;
}

class ManaManifest {
  const ManaManifest({
    required this.pages,
    required this.title,
    this.editionId,
    this.series,
    this.issue,
    this.coverPath,
    this.coverIndex,
    this.rtl = false,
    this.scrolled = false,
    this.versioned = false,
  });

  final List<ManaPage> pages;
  final String title;
  final String? editionId, series, issue, coverPath;
  final int? coverIndex;
  final bool rtl, scrolled, versioned;
}

// Read the raw ZIP entry in chunks. Do not trust the advertised output size
// as the sole bound on inflation or allocate the entire compressed entry.
Uint8List readManaEntry(ZipFileHeader entry, int maximum) {
  final size = entry.uncompressedSize;
  final compressed = entry.compressedSize;
  if (size <= 0 ||
      size > maximum ||
      compressed <= 0 ||
      compressed > maximum + (64 << 10)) {
    throw const FormatException('Book entry is empty or too large.');
  }
  if (entry.generalPurposeBitFlag & 1 != 0 ||
      entry.compressionMethod != 0 && entry.compressionMethod != 8) {
    throw const FormatException('Unsupported ZIP compression or encryption.');
  }
  try {
    final source = entry.file?.getStream(decompress: false);
    if (source == null || source.length != compressed) {
      throw const FormatException('ZIP entry is incomplete.');
    }
    if (entry.compressionMethod == 0 && compressed != size) {
      throw const FormatException('ZIP entry length is incorrect.');
    }
    final output = _EntrySink(size);
    final sink = entry.compressionMethod == 0
        ? output
        : ZLibDecoder(raw: true).startChunkedConversion(output);
    while (source.length != 0) {
      final chunk = source.readBytes(math.min(source.length, 16 << 10));
      sink.add(chunk.toUint8List());
    }
    sink.close();
    final bytes = output.bytes.takeBytes();
    if (bytes.length != size || getCrc32(bytes) != entry.crc32) {
      throw const FormatException('ZIP entry failed its checksum.');
    }
    return bytes;
  } on FormatException {
    rethrow;
  } on Exception {
    throw const FormatException('ZIP entry could not be decoded.');
  }
}

class _EntrySink extends ByteConversionSink {
  _EntrySink(this.limit);

  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException(
        'ZIP entry expands beyond its declared size.',
      );
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

String? _text(Object? value, [int maximum = 1024]) {
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty || text.length > maximum) return null;
  return text;
}

String? _localized(Object? value) {
  if (value is Map) {
    for (final item in [value['en'], ...value.values]) {
      final text = _text(item);
      if (text != null) return text;
    }
    return null;
  }
  return _text(value);
}

bool _has(Object? value, String item) =>
    value == item || value is List && value.contains(item);

String _path(Object? href) {
  if (href is! String ||
      href.isEmpty ||
      href.length > 4096 ||
      href.contains(RegExp(r'[?#\\:]'))) {
    throw const FormatException(
      'Book page links must stay inside the archive.',
    );
  }
  final parts = <String>[];
  for (final encoded in href.split('/')) {
    String part;
    try {
      part = Uri.decodeComponent(encoded);
    } on ArgumentError {
      throw const FormatException('Book contains an invalid page link.');
    } on FormatException {
      throw const FormatException('Book contains an invalid page link.');
    }
    if (part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.contains(RegExp(r'[/\\:\x00-\x1F\x7F]'))) {
      throw const FormatException(
        'Book page links must stay inside the archive.',
      );
    }
    parts.add(part);
  }
  return parts.join('/');
}

ManaPage _page(Object? item, Map<String, ZipFileHeader> entries) {
  if (item is! Map) {
    throw const FormatException(
      'The book contains an invalid page description.',
    );
  }
  final name = _path(item['href']);
  final type = manaMediaType(name);
  if (type == null ||
      hiddenEntry(name) ||
      item['type'] != null && item['type'] != type) {
    throw const FormatException(
      'The book refers to an unsupported image format.',
    );
  }
  final entry = entries[name];
  if (entry == null) {
    throw const FormatException('The book refers to a missing page or cover.');
  }
  final unixType = (entry.externalFileAttributes >> 16) & 0xf000;
  if (entry.diskNumberStart != 0 ||
      unixType == 0xa000 ||
      unixType == 0x4000 ||
      entry.uncompressedSize <= 0 ||
      entry.uncompressedSize > maxPage ||
      entry.compressedSize <= 0 ||
      entry.compressedSize > maxPage + (64 << 10) ||
      (entry.generalPurposeBitFlag & 1) != 0 ||
      entry.compressionMethod != 0 && entry.compressionMethod != 8) {
    throw const FormatException(
      'Book page is too large or uses an unsupported ZIP feature.',
    );
  }
  int? dimension(String name) {
    final v = item[name];
    if (v == null) return null;
    if (v is! int || v < 1 || v > 65535) {
      throw const FormatException('The book declares invalid page dimensions.');
    }
    return v;
  }

  final width = dimension('width'), height = dimension('height');
  if (width != null && height != null && width * height > manaMaxPixels) {
    throw const FormatException('The book declares an oversized image.');
  }
  final props = item['properties'];
  final placement = props is Map ? props['page'] : null;
  return ManaPage(
    path: name,
    mediaType: type,
    id: _text(item['id'], 200),
    width: width,
    height: height,
    placement: const {'left', 'right', 'center'}.contains(placement)
        ? placement as String
        : null,
    isCover: _has(item['rel'], 'cover'),
  );
}

// Only opt in when the archive declares Divina or our versioned profile.
// Other apps also put unrelated manifest.json files in their ZIP archives.
ManaManifest? readManaManifest(List<ZipFileHeader> headers) {
  final marker = headers.where((e) => e.filename == manaMarker).toList();
  final manifests = headers
      .where((e) => e.filename == manaManifestName)
      .toList();
  if (marker.isEmpty && manifests.isEmpty) return null;
  if (marker.isNotEmpty) {
    if (marker.length != 1 ||
        utf8.decode(readManaEntry(marker.single, 32)).trim() != '1') {
      throw const FormatException(
        'This Mana book format version is unsupported.',
      );
    }
    if (manifests.length != 1) {
      throw const FormatException('The Mana book has no unambiguous manifest.');
    }
  }

  Object? object;
  for (final candidate in manifests) {
    try {
      final json = jsonDecode(
        utf8.decode(readManaEntry(candidate, _maxManifest)),
      );
      if (marker.isNotEmpty) {
        object = json;
        break;
      }
      final metadata = json is Map ? json['metadata'] : null;
      final profiles = metadata is Map ? metadata['conformsTo'] : null;
      if (_has(profiles, divinaProfile) || _has(profiles, manaProfile)) {
        object = json;
        break;
      }
    } on FormatException {
      if (marker.isNotEmpty) {
        throw const FormatException(
          'The Mana book manifest is damaged or too large.',
        );
      }
    }
  }
  if (object is! Map) {
    if (marker.isEmpty) return null;
    throw const FormatException('The Mana book manifest is invalid.');
  }
  if (manifests.length != 1) {
    throw const FormatException('The book contains duplicate manifests.');
  }
  final metadata = object['metadata'];
  if (metadata is! Map || !_has(metadata['conformsTo'], divinaProfile)) {
    throw const FormatException(
      'The book does not declare the Divina profile.',
    );
  }
  final versioned =
      marker.isNotEmpty || _has(metadata['conformsTo'], manaProfile);
  if (versioned &&
      (marker.isEmpty || !_has(metadata['conformsTo'], manaProfile))) {
    throw const FormatException(
      'The Mana book version declaration is missing.',
    );
  }
  final order = object['readingOrder'];
  if (order is! List || order.isEmpty || order.length > _maxReadingOrder) {
    throw const FormatException(
      'The book must list between 1 and 20,000 pages.',
    );
  }
  final byName = <String, ZipFileHeader>{};
  final folded = <String>{};
  for (final entry in headers) {
    if (!folded.add(entry.filename.toLowerCase())) {
      throw const FormatException(
        'The book contains duplicate ZIP entry names.',
      );
    }
    byName[entry.filename] = entry;
  }
  final pages = <ManaPage>[];
  final listed = <String>{}, ids = <String>{};
  String? coverPath;
  int? coverIndex;
  void markCover(String path, int? index) {
    if (coverPath != null && coverPath != path) {
      throw const FormatException('The book declares more than one cover.');
    }
    coverPath = path;
    coverIndex = index;
  }

  for (final item in order) {
    final page = _page(item, byName);
    if (!listed.add(page.path) ||
        versioned && page.id == null ||
        page.id != null && !ids.add(page.id!)) {
      throw const FormatException(
        'The reading order contains missing or duplicate page IDs or paths.',
      );
    }
    if (page.isCover) markCover(page.path, pages.length);
    pages.add(page);
  }
  for (final collection in [object['resources'], object['links']]) {
    if (collection is! List) continue;
    for (final item in collection) {
      if (item is! Map || !_has(item['rel'], 'cover')) continue;
      final page = _page(item, byName);
      final index = pages.indexWhere((p) => p.path == page.path);
      markCover(page.path, index == -1 ? null : index);
    }
  }
  final title = _localized(metadata['title']);
  final edition = _text(metadata['identifier'], 512);
  if (versioned && (title == null || edition == null)) {
    throw const FormatException(
      'The Mana book title or edition ID is missing.',
    );
  }
  final belongsTo = metadata['belongsTo'];
  final series = belongsTo is Map ? belongsTo['series'] : null;
  final seriesEntry = series is List && series.isNotEmpty
      ? series.first
      : series;
  final position = seriesEntry is Map ? seriesEntry['position'] : null;
  return ManaManifest(
    pages: List.unmodifiable(pages),
    title: title ?? '',
    editionId: edition,
    series: _localized(seriesEntry is Map ? seriesEntry['name'] : seriesEntry),
    issue:
        _text(metadata[manaIssueProperty]) ??
        (position is num ? '#$position' : null),
    coverPath: coverPath,
    coverIndex: coverIndex,
    rtl: metadata['readingProgression'] == 'rtl',
    scrolled:
        metadata['layout'] == 'scrolled' ||
        (metadata['layout'] is Map &&
            (metadata['layout'] as Map)['type'] == 'scrolled'),
    versioned: versioned,
  );
}
