import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'package:archive/archive_io.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:xml/xml.dart';
import 'brand.dart' as brand;
import 'categories.dart';
import 'device_budget.dart';
import 'storage.dart' show freeBytes;
import 'document_reader.dart';
import 'formats.dart';
import 'mana_format.dart';

part 'shelf_moves.dart';
part 'duplicate_index.dart';

// Load the native engine only if a PDF is opened or imported.
Future<void>? _pdfReady;
Future<PdfDocument> _openPdf(String path) async {
  try {
    await (_pdfReady ??= pdfrxFlutterInitialize());
  } catch (_) {
    _pdfReady = null;
    rethrow;
  }
  return PdfDocument.openFile(path);
}

typedef Labels = ({String series, String issue});
typedef CatalogMatch = ({String link, List<String> genres});

Map<String, Object> catalogFields(CatalogMatch? match) => match == null
    ? const {}
    : {
        'catalogLink': match.link,
        if (match.genres.isNotEmpty) 'genres': match.genres,
      };

// Some comics repeat the series name as their issue title in ComicInfo.
String displayTitle(String series, String issue, {String separator = '  '}) =>
    issue.isEmpty || issue == series ? series : '$series$separator$issue';

String clean(String s) => s
    .replaceAll(RegExp(r'[_\s]+'), ' ')
    .replaceAll(RegExp(r'^[ .-]+|[ .-]+$'), '')
    .trim();
String keyFor(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s._-]+'), '');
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

// Inspect in the same way for a copied file and a Windows library link.
// Keep the isolate closures outside Book to avoid capturing listeners or futures.
Future<({Map<String, dynamic> info, List<Uint8List>? images})> _inspect(
  Directory dir,
  String name,
  String path,
  Labels? override, {
  bool linked = false,
}) async {
  final ext = p.extension(name).toLowerCase();
  Scan? result;
  ManaManifest? manifest;
  Publication? pub;
  List<Uint8List>? embedded;
  int count;
  if (ext == '.pdf') {
    final pdf = await _openPdf(path);
    try {
      count = pdf.pages.length;
    } finally {
      await pdf.dispose();
    }
  } else if (ext == '.epub' || ext == '.txt') {
    pub = await Isolate.run(() => publication(path, ext == '.txt'));
    count = pub!.pages.length;
  } else if (djvuExtensions.contains(ext)) {
    count = await Isolate.run(() => djvuPage(path).count);
  } else if (documentExtensions.contains(ext)) {
    final parsed = await Isolate.run(() => readDocument(path, ext));
    pub = parsed.book;
    embedded = parsed.images;
    count = pub.pages.length;
  } else if (otherArchives.contains(ext)) {
    final pages = await Isolate.run(() => archivePages(path));
    result = (pages: pages, metadata: null);
    count = pages.length;
  } else {
    final comic = await Isolate.run(() => scanComic(path));
    result = comic.scan;
    manifest = comic.manifest;
    count = result.pages.length;
  }
  if (count <= 0) {
    throw const FormatException('This book contains no readable pages.');
  }
  final label =
      override ??
      identify(
        pub?.title?.isNotEmpty == true ? '${pub!.title}$ext' : name,
        result?.metadata,
        manifest,
      );
  if (pub != null && !linked) {
    await File(
      p.join(dir.path, 'pages.json'),
    ).writeAsString(jsonEncode(pub.pages));
  }
  return (
    images: embedded,
    info: <String, dynamic>{
      'name': name,
      'count': count,
      'series': label.series,
      'issue': label.issue,
      'pages': result?.pages ?? (linked ? pub?.pages : null),
      'externalPages': pub != null,
      'archive': otherArchives.contains(ext),
      'rtl': manifest?.rtl ?? pub?.rtl ?? false,
      if (manifest != null)
        'mana': {
          'title': manifest.title,
          'editionId': ?manifest.editionId,
          'versioned': manifest.versioned,
          'scrolled': manifest.scrolled,
          'coverPath': ?manifest.coverPath,
          'coverIndex': ?manifest.coverIndex,
          // Paths already live in the standard pages list above.
          'pages': [
            for (final (i, page) in manifest.pages.indexed)
              {
                'id': ?page.id,
                'type': ?page.mediaType,
                'width': ?page.width,
                'height': ?page.height,
                'placement': ?page.placement,
                if (page.isCover || i == manifest.coverIndex) 'isCover': true,
              },
          ],
        },
      'added': DateTime.now().millisecondsSinceEpoch,
    },
  );
}

class Book {
  Book(this.dir, this.data) {
    // Resolve a saved page ID once when opening this specific book's state.
    // Other editions, even with matching page IDs, have independent progress.
    if (hasManifest && indexed) {
      final saved = data['lastPageId'];
      if (saved is String) {
        final pages = _mana!['pages'] as List;
        final match = pages.indexWhere((page) => page['id'] == saved);
        if (match >= 0) data['index'] = match;
      }
      if (index < 0 || index >= count) data['index'] = 0;
    }
  }
  final Directory dir;
  bool reading = false;
  final Map<String, dynamic> data;
  String get name => data['name'];
  String get series => data['series'];
  String get issue => data['issue'];
  String? _lastSeries;
  String _seriesKey = '';
  String get seriesKey {
    if (_lastSeries != series) {
      _lastSeries = series;
      _seriesKey = keyFor(series);
    }
    return _seriesKey;
  }

  String get format => p.extension(name).replaceFirst('.', '').toUpperCase();
  List<String> labels(BookLabelKind kind) {
    final stored = data[kind.key];
    return stored is List ? normalizeCategories(stored) : const [];
  }

  // Use the existing atomic save path and roll back all in-memory changes
  // (including any saved page ID) if the write fails.
  void _saveLabels(BookLabelKind kind, List<String> next) {
    final previous = Map<String, dynamic>.of(data);
    if (next.isEmpty) {
      data.remove(kind.key);
    } else {
      data[kind.key] = List<String>.of(next);
    }
    try {
      save();
    } catch (_) {
      data
        ..clear()
        ..addAll(previous);
      rethrow;
    }
  }

  // Legacy shelf entries have no manifest and keep their original settings.
  Map<String, dynamic>? get _mana => data['mana'];
  bool get hasManifest => _mana != null;
  bool get isMana => _mana?['versioned'] ?? false;
  String? get editionId => _mana?['editionId'];
  String? get manifestTitle => _mana?['title'];
  bool get scrolled => _mana?['scrolled'] ?? false;
  String? get coverPath => _mana?['coverPath'];
  int? get coverIndex => _mana?['coverIndex'];
  String? pageId(int i) => _mana?['pages'][i]['id'];
  Map<String, dynamic>? pageInfo(int i) {
    if (!hasManifest) return null;
    return {'path': _pages![i], ..._mana!['pages'][i] as Map<String, dynamic>};
  }

  String? translationAt(int page) {
    final notes = data['translations'];
    if (notes is! Map) return null;
    final entry = notes['$page'];
    return entry is String && entry.isNotEmpty ? entry : null;
  }

  // Editable OCR and normalized selections stay on this PC. Only the existing
  // English text map is exchanged with readers or included in portable backups.
  String sourceAt(int page) {
    final pageData = data['translationSources']?['$page'];
    return pageData is Map && pageData['text'] is String
        ? pageData['text']
        : '';
  }

  List<Map<String, dynamic>> bubblesAt(int page) {
    final row = data['translationSources']?['$page'];
    if (row is! Map || row['regions'] is! List) return [];
    return (row['regions'] as List).whereType<Map<String, dynamic>>().toList();
  }

  List<String> translationWarnings(int page) {
    final entry = data['translationSources']?['$page'];
    if (entry is! Map || entry['review'] is! List) return [];
    return (entry['review'] as List).whereType<String>().toList();
  }

  void saveTranslatedPage(
    int page,
    String english, {
    required String japanese,
    List<Map<String, dynamic>> regions = const [],
    Iterable<String> review = const [],
  }) {
    if (japanese.length > 12000 || regions.length > 100) {
      throw const FormatException(
        'Shorten the Japanese draft or use fewer than 100 bubbles on a page.',
      );
    }
    saveTranslations(
      {...?data['translations'] as Map?, '$page': english},
      sourcePage: page,
      source: {
        'text': japanese.trim(),
        if (regions.isNotEmpty) 'regions': regions,
        if (review.isNotEmpty) 'review': review.take(12).toList(),
      },
    );
  }

  void saveTranslations(
    Object? notes, {
    int? sourcePage,
    Map<String, dynamic>? source,
  }) {
    if (notes is! Map || notes.length > count) {
      throw const FormatException('Invalid page list.');
    }
    final valid = <String, String>{};
    for (final e in notes.entries) {
      final page = int.tryParse(e.key.toString());
      final line = e.value;
      if (page == null ||
          e.key != '$page' ||
          page < 0 ||
          page >= count ||
          line is! String ||
          line.length > 6000) {
        throw const FormatException('Invalid page translation.');
      }
      if (line.trim().isNotEmpty) valid['$page'] = line.trim();
    }
    if (utf8.encode(jsonEncode(valid)).length > 1 << 20) {
      throw const FormatException(
        'This book has reached the translation limit.',
      );
    }
    final previous = data['translations'];
    final oldSources = data['translationSources'];
    final sources = <String, dynamic>{
      if (oldSources is Map && previous is Map)
        for (final key in valid.keys)
          if (oldSources.containsKey(key) && previous[key] == valid[key])
            key: oldSources[key],
      if (sourcePage != null &&
          valid.containsKey('$sourcePage') &&
          source != null)
        '$sourcePage': source,
    };
    if (sources.isEmpty) {
      data.remove('translationSources');
    } else {
      data['translationSources'] = sources;
    }
    data['translations'] = valid;
    try {
      save();
    } catch (_) {
      if (oldSources == null) {
        data.remove('translationSources');
      } else {
        data['translationSources'] = oldSources;
      }
      if (previous == null) {
        data.remove('translations');
      } else {
        data['translations'] = previous;
      }
      rethrow;
    }
  }

  bool get linked => data['linkedPath'] != null;
  String get path => data['linkedPath'] ?? p.join(dir.path, 'source');
  bool get indexed => data['count'] != null;
  Future<void>? _preparing;
  bool _removed = false;
  // A folder can contain thousands of books. Only inspect a linked book once
  // its cover comes into view, and serialize cover decoding to bound memory.
  static Future<void> _tail = Future<void>.value();
  Future<void> prepare() {
    if (_removed || !linked || indexed) return Future.value();
    if (_preparing != null) return _preparing!;
    final work = _tail.then((_) => _prepareLink());
    _tail = work.catchError((Object _) {});
    return _preparing = work.whenComplete(() => _preparing = null);
  }

  Future<void> _prepareLink() async {
    if (_removed) return;
    await dir.create(recursive: true);
    final parsed = await _inspect(dir, name, path, null, linked: true);
    final info = parsed.info;
    if (_removed) return;
    final prepared = Book(dir, {...info, ...data}).._setImages(parsed.images);
    await prepared._setInitialCover();
    if (_removed) return;
    // Keep any edits made while the cover was loading.
    // A linked document should not leave its full text in the cache.
    if (info['externalPages'] == true) info.remove('pages');
    // Old links lack the flag. Preserve an edited or approved label even if
    // the reader was opened before its cover finished loading.
    final custom =
        data['customLabels'] ??
        ((series: series, issue: issue) != identify(name));
    data.addAll({
      ...info,
      ...data,
      if (!custom) 'series': info['series'],
      if (!custom) 'issue': info['issue'],
    });
    save();
  }

  Future<void> openLink() async {
    await prepare();
    if (_removed) throw const FormatException('This book has been removed.');
    if (linked && data['externalPages'] == true) {
      final source = path;
      final ext = p.extension(name).toLowerCase();
      final Publication text;
      if (documentExtensions.contains(ext)) {
        final parsed = await Isolate.run(() => readDocument(source, ext));
        _setImages(parsed.images);
        text = parsed.book;
      } else {
        text = await Isolate.run(() => publication(source, ext == '.txt'));
      }
      _linkedPages = text.pages;
      data['count'] = text.pages.length;
      data['index'] = index.clamp(0, count - 1);
    }
  }

  // Keep embedded illustrations only for the active book. Never save them
  // in the library index or create a second on-disk copy of these resources.
  Future<List<Uint8List>>? _images;
  void _setImages(List<Uint8List>? images) {
    _images = images == null ? null : Future.value(images);
  }

  void releaseText() {
    _linkedPages = null;
    _cachedPages = null;
    _images = null;
  }

  Future<void> waitForCover() async {
    try {
      await _preparing;
    } catch (_) {
      /* Unreadable links can still be removed. */
    }
  }

  File get cover => File(p.join(dir.path, 'cover.png'));
  int get count => data['count'];
  int get index {
    final page = data['index'] as int? ?? 0;
    // An older edition may have more pages. Preserve its stored position
    // until the reader opens the actual file and records a new one.
    return indexed && count > 0 ? page.clamp(0, count - 1) : math.max(0, page);
  }

  bool get onLastPage => indexed && index == count - 1;
  int get stars => data['stars'] ?? 0;
  bool get rtl => data['rtl'] ?? false;
  bool get done => data['done'] ?? false;
  int get touched => data['opened'] ?? 0;
  String get status => done
      ? 'Finished'
      : touched == 0
      ? 'Unread'
      : 'Reading';
  String get title => displayTitle(series, issue);
  List? _linkedPages;
  List? get _pages => linked ? (_linkedPages ?? data['pages']) : _savedPages;
  List? _cachedPages;
  List? get _savedPages => _cachedPages ??= data['externalPages'] == true
      ? jsonDecode(File(p.join(dir.path, 'pages.json')).readAsStringSync())
            as List
      : data['pages'];
  String? textAt(int i) {
    final String? s = _pages?[i];
    return s != null && s.startsWith(textPrefix)
        ? s.substring(textPrefix.length)
        : null;
  }

  Future<Map<int, String>> chapters() async {
    final result = <int, String>{};
    if (format == 'PDF') {
      final document = await _openPdf(path);
      try {
        final nodes = (await document.loadOutline()).reversed.toList();
        while (nodes.isNotEmpty) {
          final node = nodes.removeLast();
          final page = node.dest?.pageNumber;
          if (page != null &&
              page > 0 &&
              page <= count &&
              node.title.trim().isNotEmpty) {
            result.putIfAbsent(page - 1, () => node.title.trim());
          }
          nodes.addAll(node.children.reversed);
        }
      } finally {
        await document.dispose();
      }
    } else if (data['externalPages'] != true && _pages != null) {
      String previous = '';
      for (var i = 0; i < count; i++) {
        final path = _pages![i] as String;
        if (path.startsWith(textPrefix)) continue;
        final folder = p.posix.dirname(path.replaceAll('\\', '/'));
        if (folder != '.' && folder != previous) {
          result[i] = p.posix.basename(folder);
        }
        previous = folder;
      }
      if (result.length == 1 && result.containsKey(0)) result.clear();
    }
    return result;
  }

  void save() {
    if (_removed) return;
    if (hasManifest && data['index'] != null) {
      final id = pageId(index);
      if (id == null) {
        data.remove('lastPageId');
      } else {
        data['lastPageId'] = id;
      }
    }
    if (linked) dir.createSync(recursive: true);
    final temp = File(p.join(dir.path, 'new.json'));
    temp.writeAsStringSync(jsonEncode(data), flush: true);
    temp.renameSync(p.join(dir.path, 'book.json'));
  }

  Future<ui.Image> page(int i, int width, {PdfDocument? pdf}) async {
    final text = textAt(i);
    if (text != null) {
      final recording = ui.PictureRecorder();
      final canvas = ui.Canvas(recording);
      canvas.drawColor(brand.canvas, ui.BlendMode.src);
      final paragraph =
          (ui.ParagraphBuilder(
                  ui.ParagraphStyle(
                    fontFamily: brand.headline.fontFamily,
                    fontSize: width / 18,
                    height: 1.6,
                  ),
                )
                ..pushStyle(ui.TextStyle(color: brand.ink))
                ..addText(text))
              .build()
            ..layout(ui.ParagraphConstraints(width: width * .84));
      canvas.drawParagraph(paragraph, ui.Offset(width * .08, width * .08));
      final picture = recording.endRecording();
      try {
        return await picture.toImage(width, (width * 1.5).round());
      } finally {
        picture.dispose();
        paragraph.dispose();
      }
    }
    if (format == 'PDF') {
      final doc = pdf ?? await _openPdf(path);
      try {
        final page = doc.pages[i];
        final scale = DeviceBudget.current.scale(
          width,
          page.width,
          page.height,
        );
        final pixels = await page.render(
          fullWidth: page.width * scale,
          fullHeight: page.height * scale,
        );
        if (pixels == null) {
          throw const FormatException('Cannot render PDF');
        }
        try {
          return await pixels.createImage();
        } finally {
          pixels.dispose();
        }
      } finally {
        if (pdf == null) {
          await doc.dispose();
        }
      }
    }
    final source = path;
    final ext = p.extension(name).toLowerCase();
    if (djvuExtensions.contains(ext)) {
      final scan = await Isolate.run(() => djvuPage(source, i));
      final image = await _decodeImage(scan.image!, width, bounded: true);
      return _rotateScan(image, scan.rotation);
    }
    final String filename = _pages![i];
    if (documentExtensions.contains(ext) &&
        filename.startsWith(documentImagePrefix)) {
      final index = int.parse(filename.substring(documentImagePrefix.length));
      final images = await (_images ??= Isolate.run(
        () async => (await readDocument(source, ext)).images,
      ));
      return _decodeImage(images[index], width, bounded: true);
    }
    final other = data['archive'] == true;
    final bounded = hasManifest;
    final bytes = other
        ? await Isolate.run(() => archivePage(source, filename))
        : await Isolate.run(() => extract(source, filename, bounded: bounded));
    return _decodeImage(bytes, width, bounded: bounded);
  }

  static Future<ui.Image> _rotateScan(ui.Image image, int degrees) async {
    if (degrees == 0) return image;
    final swap = degrees % 180 != 0;
    final w = swap ? image.height : image.width;
    final h = swap ? image.width : image.height;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..translate(w / 2, h / 2)
      ..rotate(degrees * math.pi / 180)
      ..drawImage(
        image,
        ui.Offset(-image.width / 2, -image.height / 2),
        ui.Paint(),
      );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(w, h);
    } finally {
      picture.dispose();
      image.dispose();
    }
  }

  static Future<ui.Image> _decodeImage(
    Uint8List bytes,
    int width, {
    required bool bounded,
  }) async {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (w, h) {
        // Use dimensions from the actual header, even without a manifest.
        if (w < 1 ||
            h < 1 ||
            w > 65535 ||
            h > 65535 ||
            (bounded && w * h > manaMaxPixels)) {
          throw const FormatException(
            'Image dimensions exceed the reading limit.',
          );
        }
        final scale = DeviceBudget.current.scale(width, w, h, raster: true);
        return ui.TargetImageSize(
          width: math.max(1, (w * scale).round()),
          height: math.max(1, (h * scale).round()),
        );
      },
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  // The cover may be an independent resource, not a readable page. Never
  // insert it into the page list, which would change every saved position.
  Future<void> _setInitialCover() async {
    final coverWidth = DeviceBudget.potato ? 216 : 420;
    final resource = coverPath;
    if (resource == null || coverIndex != null) {
      return _saveCover(await page(coverIndex ?? 0, coverWidth));
    }
    final source = path;
    final bytes = await Isolate.run(
      () => extract(source, resource, bounded: true),
    );
    await _saveCover(await _decodeImage(bytes, coverWidth, bounded: true));
  }

  Future<void> setCover(int i) async {
    await _saveCover(await page(i, 420));
    data['chosenCover'] = i;
    save();
  }

  Future<void> _saveCover(ui.Image img) async {
    try {
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await cover.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      img.dispose();
    }
  }
}

// Digest the incoming bytes as the staging file is written. A second pass
// over a multi-gigabyte book delays the receiver's acknowledgement and can
// time out an otherwise successful send on slower tablet storage.
class _BookHash implements Sink<Digest> {
  late final Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class Shelf {
  Shelf(this.root) : _main = null;
  Shelf._private(Shelf main) : root = main.privateRoot, _main = main;
  final Shelf? _main;
  bool get isPrivate => _main != null;
  Directory get privateRoot =>
      Directory(p.join(root.path, '.private', 'books'));
  Directory get libraryRoot => _main?.root ?? root;
  final Directory root;
  final books = <Book>[];
  final duplicateIndex = DuplicateIndex();
  int failed = 0;

  List<String> labels(BookLabelKind kind) {
    final labels = <String, String>{};
    for (final book in books) {
      for (final label in book.labels(kind)) {
        labels.putIfAbsent(categoryKey(label), () => label);
      }
    }
    final keys = labels.keys.toList()..sort(compareNatural);
    return [for (final key in keys) labels[key]!];
  }

  File get _linkIndex => File(p.join(root.path, 'links.json'));
  bool _brokenIndex = false;
  static final _bookId = RegExp(r'^(?:link-)?[a-f0-9]{64}$');
  Directory get _removals => Directory(p.join(root.path, '.removed'));
  File _removalMarker(String id) => File(p.join(_removals.path, id));
  final _removedIds = <String>{};
  final _cleanups = <String, Future<void>>{};
  Future<void> _mutations = Future.value();

  // The links registry and book directories can also be written by imports.
  Future<T> _mutate<T>(Future<T> Function() action) {
    final operation = _mutations.then((_) => action());
    _mutations = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  /// An empty replacement clears only this group. Failed items keep their
  /// previous metadata and are returned so the caller can report them.
  Future<List<Book>> updateLabels(
    BookLabelKind kind,
    Iterable<Book> targets,
    Iterable<String> values, {
    bool replace = false,
  }) {
    final selected = targets.toSet();
    final incoming = normalizeCategories(values);
    return _mutate(() async {
      final active = books.toSet();
      final failures = <Book>[];
      final slice = Stopwatch()..start();
      for (final book in selected) {
        if (slice.elapsedMilliseconds >= 12) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
        if (book._removed || !active.contains(book)) {
          failures.add(book);
          continue;
        }
        final old = book.labels(kind);
        final next = replace
            ? incoming
            : normalizeCategories([...old, ...incoming]);
        if (const ListEquality<String>().equals(old, next)) continue;
        try {
          final id = _ownedId(book);
          if (_removedIds.contains(id) ||
              _removalMarker(id).existsSync() ||
              FileSystemEntity.isLinkSync(book.dir.path)) {
            failures.add(book);
            continue;
          }
          // Links save locally without opening the source or decoding a cover.
          book._saveLabels(kind, next);
        } catch (_) {
          failures.add(book);
        }
      }
      return failures;
    });
  }

  // Update an existing Reader entry in one save, including its chosen genres.
  // Matching a file managed only by ManaShelf never calls this method.
  Future<void> applyCatalogMatch(
    Book book,
    String series,
    CatalogMatch match,
  ) => _updateBookTitle(book, series, match: match);

  Future<void> applyLinkedTitle(Book book, Labels before, Labels after) =>
      _updateBookTitle(
        book,
        after.series,
        issue: after.issue,
        expected: before,
      );

  Future<void> _updateBookTitle(
    Book book,
    String series, {
    String? issue,
    Labels? expected,
    CatalogMatch? match,
  }) => _mutate(() async {
    if (expected != null &&
        (!book.linked ||
            (series: book.series, issue: book.issue) != expected)) {
      throw const FileSystemException('The linked title changed.');
    }
    final id = _ownedId(book);
    if (book._removed ||
        !books.contains(book) ||
        _removedIds.contains(id) ||
        _removalMarker(id).existsSync() ||
        FileSystemEntity.isLinkSync(book.dir.path)) {
      throw const FileSystemException('The book is unavailable.');
    }
    final previous = Map<String, dynamic>.of(book.data);
    book.data.addAll({
      'series': series,
      'issue': ?issue,
      'customLabels': true,
      if (match != null)
        ...catalogFields((
          link: match.link,
          genres: normalizeCategories([
            ...book.labels(BookLabelKind.genre),
            ...match.genres,
          ]),
        )),
    });
    try {
      book.save();
    } catch (_) {
      book.data
        ..clear()
        ..addAll(previous);
      rethrow;
    }
  });

  String _ownedId(Book book) {
    final id = p.basename(book.dir.path);
    if (!_bookId.hasMatch(id) ||
        p.canonicalize(book.dir.parent.path) != p.canonicalize(root.path) ||
        (book.linked
            ? id != p.basename(linkDir(book.path).path)
            : id.startsWith('link-'))) {
      throw const FormatException(
        'This book does not have a library-owned location.',
      );
    }
    return id;
  }

  Future<void> _markRemoved(String id) async {
    final type = await FileSystemEntity.type(
      _removals.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      await _removals.create();
    } else if (type != FileSystemEntityType.directory) {
      throw const FormatException('The library removal folder is unavailable.');
    }
    // Store the marker separately from the book. A partial directory deletion
    // or a Windows sharing violation must not make the book reappear.
    await _removalMarker(id).writeAsBytes(const [], flush: true);
    _removedIds.add(id);
  }

  Future<void> _purge(String id) async {
    final path = p.join(root.path, id);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw const FormatException('The library copy is not a folder.');
    }
    final dir = Directory(path);
    try {
      await retrySharingViolation(() async {
        // Another window may have completed a deliberate re-import while a
        // sharing violation was being retried. Check for the marker again.
        if (!_removalMarker(id).existsSync()) return;
        await dir.delete(recursive: true);
      });
    } on FileSystemException {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        rethrow;
      }
    }
  }

  void _queueCleanup(String id, [Book? book]) {
    // Only the app-owned cache is purged. A slow cover load never blocks the
    // decision to remove the book or the rest of the user's library.
    _cleanups.putIfAbsent(
      id,
      () =>
          Future<void>(() async {
            if (book != null) await book.waitForCover();
            if (!_removedIds.contains(id)) return;
            try {
              await _purge(id);
            } on FileSystemException {
              // A later startup or re-import can retry cleanup.
            } on FormatException {
              // A non-directory at this location requires manual inspection.
            }
          }).whenComplete(() {
            _cleanups.remove(id);
          }),
    );
  }

  Future<void> waitForRemovals() async {
    await Future.wait(_cleanups.values.toList());
  }

  Future<void> _finishCleanup(String id) async {
    try {
      await _cleanups[id]?.timeout(const Duration(seconds: 3));
      await _purge(id);
    } on TimeoutException {
      throw const FormatException(
        'This book is still being removed. Try adding it again shortly.',
      );
    } on FileSystemException {
      throw const FormatException(
        'The old library copy is in use. Close other apps using it and try again.',
      );
    }
  }

  Future<void> _clearRemoved(String id) async {
    final marker = _removalMarker(id);
    if (await marker.exists()) {
      await retrySharingViolation(marker.delete);
    }
    _removedIds.remove(id);
  }

  void _loadRemoved() {
    try {
      if (FileSystemEntity.typeSync(_removals.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      for (final file
          in _removals.listSync(followLinks: false).whereType<File>()) {
        final id = p.basename(file.path);
        if (_bookId.hasMatch(id)) _removedIds.add(id);
      }
    } on FileSystemException {
      failed++;
    }
  }

  // Source files are never inside the directories we remove. Only the
  // app-owned cache and reading state live under this path.
  Directory linkDir(String path) {
    final id = sha256.convert(utf8.encode(p.canonicalize(path)));
    return Directory(p.join(root.path, 'link-$id'));
  }

  Future<void> _writeLinks(Iterable<Book> entries) async {
    if (_brokenIndex) {
      throw const FormatException('Cannot update the damaged folder index.');
    }
    final records = [
      for (final b in entries)
        if (b.linked)
          {
            for (final k in [
              'linkedPath',
              'name',
              'series',
              'issue',
              'added',
              'customLabels',
            ])
              k: b.data[k],
            'catalogLink': ?b.data['catalogLink'],
            for (final kind in BookLabelKind.values)
              if (b.data.containsKey(kind.key)) kind.key: b.labels(kind),
          },
    ];
    final temp = File('${_linkIndex.path}.new');
    await temp.writeAsString(jsonEncode(records), flush: true);
    await retrySharingViolation(() => temp.rename(_linkIndex.path));
  }

  /// Check both the current collection and siblings in this batch under
  /// the same lock as the link registry write. Two simultaneous imports
  /// must not each decide that they are the first copy.
  Future<int> addLinks(List<Book> candidates, {bool Function()? cancelled}) =>
      _mutate(() async {
        if (candidates.isEmpty) return 0;
        final paths = books
            .where((b) => b.linked)
            .map((b) => p.canonicalize(b.path))
            .toSet();
        final pending = [
          for (final b in candidates)
            if (paths.add(p.canonicalize(b.path))) b,
        ];
        if (pending.isEmpty) return 0;
        final duplicates = await duplicateIndex.compare([
          ...books.map(locationOf),
          ...pending.map(locationOf),
        ], incoming: pending.map((b) => b.path).toSet());
        if (cancelled?.call() == true) return 0;
        pending.removeWhere((b) => duplicates.containsKey(b.path));
        if (pending.isEmpty) return 0;
        await _writeNewLinks(pending);
        return pending.length;
      });

  Future<void> _writeNewLinks(List<Book> pending) async {
    if (isPrivate) {
      // Private links live entirely in their own book folders. Never publish
      // their names or source paths to the main library's links.json.
      final mainIds = otherEntryIds();
      for (final b in pending) {
        final id = _ownedId(b);
        if (mainIds.contains(id)) {
          throw const FormatException('This book is already in a library.');
        }
        await _prepareDestination(id);
        b.save();
        books.insert(0, b);
      }
      return;
    }
    final hidden = privateEntryIds();
    if (hidden.isNotEmpty &&
        pending.any((b) => hidden.contains(p.basename(b.dir.path)))) {
      throw const FormatException('This book is already in a library.');
    }
    final restored = [
      for (final book in pending)
        if (_removedIds.contains(p.basename(book.dir.path))) _ownedId(book),
    ];
    if (restored.isNotEmpty) {
      for (final id in restored) {
        await _finishCleanup(id);
      }
      // A prior link record can still be present on disk. Remove those
      // records before clearing markers, then publish the newly added links.
      await _writeLinks(books);
      for (final id in restored) {
        await _clearRemoved(id);
      }
    }
    await _writeLinks([...books, ...pending]);
    books.insertAll(0, pending);
  }

  Future<void> remove(Book book) => _mutate(() async {
    final failed = await _applyRemovals({book});
    if (failed[book] case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  });

  /// Records one selection's removals together and returns the books that
  /// could not be removed. Cleanup of the library-owned files runs afterward.
  Future<List<Book>> removeBooks(Iterable<Book> targets) {
    final requested = targets.toSet();
    return _mutate(() async => (await _applyRemovals(requested)).keys.toList());
  }

  Future<Map<Book, (Object, StackTrace)>> _applyRemovals(
    Set<Book> requested,
  ) async {
    final removed = <Book, String>{};
    final failed = <Book, (Object, StackTrace)>{};
    for (final book in books.where(requested.contains)) {
      try {
        final id = _ownedId(book);
        await _markRemoved(id);
        book._removed = true;
        removed[book] = id;
      } catch (error, stack) {
        failed[book] = (error, stack);
      }
    }
    books.removeWhere(removed.containsKey);
    for (final entry in removed.entries) {
      _queueCleanup(entry.value, entry.key);
    }
    return failed;
  }

  // Load snapshots without sharing a mutation queue or live image resources
  // across isolates. Removal retries belong to the UI isolate only.
  static Future<Shelf> open(Directory root) async {
    final path = root.path;
    final result = await Isolate.run(() {
      final s = Shelf(Directory(path))..load(queueCleanup: false);
      return (s.books, s.failed, s._brokenIndex, s._removedIds);
    });
    final shelf = Shelf(root);
    shelf.books.addAll(result.$1);
    shelf.failed = result.$2;
    shelf._brokenIndex = result.$3;
    shelf._removedIds.addAll(result.$4);
    shelf._retryRemovals();
    return shelf;
  }

  static void _validate(Map<String, dynamic> data, {required bool linked}) {
    if (data['name'] is! String ||
        data['series'] is! String ||
        data['issue'] is! String ||
        data['added'] is! int ||
        (linked ? data['linkedPath'] is! String : data['linkedPath'] != null) ||
        (!linked && data['count'] == null)) {
      throw const FormatException('Unreadable library record.');
    }
    for (final k in ['index', 'count', 'stars', 'opened']) {
      if (data[k] != null && data[k] is! int) {
        throw const FormatException('Invalid reading position.');
      }
    }
    for (final k in ['done', 'rtl', 'archive', 'externalPages']) {
      if (data[k] != null && data[k] is! bool) {
        throw const FormatException('Invalid book state.');
      }
    }
    final count = data['count'] as int?;
    if (count != null) {
      if (count < 1) throw const FormatException('Empty book.');
    }
  }

  static const _incomplete = '.mana-incoming-v1';

  // Crash recovery only claims our own marked, stale staging area. A live
  // writer or unrecognized directory must survive a second app launch.
  static void _recoverStaging(Directory dir) {
    try {
      final marker = File(p.join(dir.path, _incomplete));
      if (!marker.existsSync()) return;
      final files = dir.listSync(followLinks: false);
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      for (final item in files) {
        if (item is! File ||
            !const {
              _incomplete,
              'source',
              'new.json',
              'book.json',
              'cover.png',
              'pages.json',
            }.contains(p.basename(item.path)) ||
            !item.lastModifiedSync().isBefore(cutoff)) {
          return;
        }
      }
      if (marker.lengthSync() != 0) return;
      final lease = marker.openSync(mode: FileMode.append);
      try {
        lease.lockSync(FileLock.exclusive);
      } finally {
        lease.closeSync();
      }
      for (final f in files.whereType<File>()) {
        if (f.path != marker.path) f.deleteSync();
      }
      marker.deleteSync();
      dir.deleteSync();
    } on FileSystemException {
      // Busy files can be retried on a later start.
    }
  }

  void load({bool queueCleanup = true}) {
    root.createSync(recursive: true);
    _loadRemoved();
    final cached = <String, Map<String, dynamic>>{};
    for (final d in root.listSync(followLinks: false).whereType<Directory>()) {
      final id = p.basename(d.path);
      if (id.startsWith('incoming-')) {
        _recoverStaging(d);
        continue;
      }
      if (_removedIds.contains(id)) continue;
      if (RegExp(r'^link-[a-f0-9]{64}$').hasMatch(id)) {
        final state = File(p.join(d.path, 'book.json'));
        if (state.existsSync()) {
          try {
            final info =
                jsonDecode(state.readAsStringSync()) as Map<String, dynamic>;
            _validate(info, linked: true);
            if (isPrivate) {
              final book = Book(d, info);
              _ownedId(book);
              books.add(book);
            } else {
              cached[id] = info;
            }
          } catch (_) {
            failed++;
          }
        }
        continue;
      }
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
        continue;
      }
      try {
        final b = Book(
          d,
          jsonDecode(File(p.join(d.path, 'book.json')).readAsStringSync()),
        );
        _validate(b.data, linked: false);
        if (!File(b.path).existsSync()) {
          throw const FormatException();
        }
        books.add(b);
      } catch (_) {
        failed++;
      }
    }
    if (!isPrivate && _linkIndex.existsSync()) {
      try {
        final hidden = privateEntryIds();
        final entries = jsonDecode(_linkIndex.readAsStringSync()) as List;
        final seen = <String>{};
        for (final entry in entries) {
          try {
            _validate(entry, linked: true);
            final dir = linkDir(entry['linkedPath']);
            final id = p.basename(dir.path);
            if (_removedIds.contains(id) ||
                hidden.contains(id) ||
                !seen.add(id)) {
              continue;
            }
            final info = cached[id];
            books.add(
              Book(
                dir,
                info != null && info['linkedPath'] == entry['linkedPath']
                    ? info
                    : entry,
              ),
            );
          } catch (_) {
            failed++;
            _brokenIndex = true;
          }
        }
      } catch (_) {
        _brokenIndex = true;
        failed++;
      }
    }
    if (queueCleanup) _retryRemovals();
  }

  void _retryRemovals() {
    for (final id in _removedIds) {
      if (FileSystemEntity.typeSync(
            p.join(root.path, id),
            followLinks: false,
          ) ==
          FileSystemEntityType.directory) {
        _queueCleanup(id);
      }
    }
  }

  Future<Book?> add(
    String name,
    Stream<List<int>> stream, {
    Labels? override,
    CatalogMatch? match,
    bool privatizeDuplicate = false,
    File? completedDownload,
    String? expectedHash,
    Future<void> Function(Book)? prepareRestoredBook,
    void Function(Book)? onEquivalent,
  }) async {
    if (!supported(name)) {
      throw const FormatException('Unsupported file type');
    }
    final staging = await root.createTemp('incoming-');
    final marker = File(p.join(staging.path, _incomplete));
    RandomAccessFile? lease;
    try {
      lease = await marker.open(mode: FileMode.append);
      await lease.lock(FileLock.exclusive);
      final path = p.join(staging.path, 'source');
      final copy = File(path);
      final budget = DeviceBudget.current;
      // A resumed Wi-Fi transfer already occupies space on this volume.
      // Verify the staged file and move it once, even for multi-GiB books.
      if (completedDownload != null) {
        if (expectedHash == null ||
            p.dirname(completedDownload.path) !=
                p.join(root.path, '.wifi-incoming') ||
            !RegExp(
              r'^[0-9a-f]{64}$',
            ).hasMatch(p.basename(completedDownload.path)) ||
            await FileSystemEntity.type(
                  completedDownload.path,
                  followLinks: false,
                ) !=
                FileSystemEntityType.file) {
          throw const FormatException('Invalid Wi-Fi staging file.');
        }
        await completedDownload.rename(path);
        stream = copy.openRead();
      }
      final available = budget.reserve > 0 && completedDownload == null
          ? await freeBytes(root)
          : null;
      final allowed = available == null ? null : available - budget.reserve;
      var copied = 0;
      final digest = _BookHash();
      final hashing = sha256.startChunkedConversion(digest);
      final sink = completedDownload == null
          ? await copy.open(mode: FileMode.write)
          : null;
      try {
        // Await each write to bound memory and propagate the original stream
        // error on disconnect. IOSink.addStream may already have closed.
        await for (final chunk in stream) {
          copied += chunk.length;
          if (allowed != null && copied > allowed) {
            throw const FormatException(
              'Not enough space. Potato Phone mode leaves 128 MiB free.',
            );
          }
          hashing.add(chunk);
          await sink?.writeFrom(chunk);
        }
      } finally {
        await sink?.close();
      }
      hashing.close();
      final hash = digest.value.toString();
      if (expectedHash != null && hash != expectedHash) {
        throw const FormatException('Transfer changed. Download again.');
      }
      final dest = p.join(root.path, hash);
      // The sender marked this exact file private after an earlier public
      // transfer. Preserve its existing reading state, even on a retry. Never
      // match a title here or move a private duplicate back to the main shelf.
      if (privatizeDuplicate && isPrivate && _otherCopy(hash)) {
        final existing = _main!.books.firstWhereOrNull(
          (b) => !b.linked && p.basename(b.dir.path) == hash,
        );
        if (existing == null ||
            (await _main.moveBooksTo(this, [existing])).isNotEmpty) {
          throw const FormatException('Could not move the existing copy.');
        }
        return books.firstWhere((b) => b.dir.path == dest);
      }
      if (books.any((b) => b.dir.path == dest) || _otherCopy(hash)) return null;
      final parsed = await _inspect(staging, name, path, override);
      final b = Book(staging, parsed.info..addAll(catalogFields(match)))
        .._setImages(parsed.images);
      await b._setInitialCover();
      await prepareRestoredBook?.call(b);
      b.save();
      return await _mutate(() async {
        if (books.any((b) => b.dir.path == dest) || _otherCopy(hash)) {
          return null;
        }
        // Restoring a backup is keyed by the original file digest and
        // contains its own reading state. Do not replace a backup with a
        // different archive even when the comic pages agree.
        if (books.isNotEmpty &&
            (prepareRestoredBook == null || expectedHash != null)) {
          final incoming = (path: path, name: name);
          final matches = await duplicateIndex.compare(
            [...books.map(locationOf), incoming],
            incoming: {path},
          );
          if (matches[path] case final duplicate?) {
            final original = books.firstWhereOrNull(
              (other) => other.path == duplicate.original,
            );
            if (original != null) {
              onEquivalent?.call(original);
              return null;
            }
          }
        }
        if (_removedIds.contains(hash)) {
          await _finishCleanup(hash);
          await _clearRemoved(hash);
        }
        if (await FileSystemEntity.type(dest, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const FormatException('Existing copy needs recovery');
        }
        await lease?.close();
        lease = null;
        await marker.delete();
        final stored = Book(
          await retrySharingViolation(() => staging.rename(dest)),
          b.data,
        );
        books.insert(0, stored);
        return stored;
      });
    } finally {
      await lease?.close();
      if (await staging.exists()) {
        await retrySharingViolation(() => staging.delete(recursive: true));
      }
    }
  }

  Future<T> retrySharingViolation<T>(Future<T> Function() operation) async {
    for (var i = 0; ; i++) {
      try {
        return await operation();
      } on FileSystemException catch (e) {
        if (!Platform.isWindows ||
            !const {32, 33}.contains(e.osError?.errorCode) ||
            i >= 4) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 50 * (i + 1)));
      }
    }
  }
}
