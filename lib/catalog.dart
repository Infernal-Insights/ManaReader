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
import 'categories.dart';
import 'formats.dart';
import 'mana_format.dart';

typedef Labels = ({String series, String issue});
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
T withZip<T>(String path, T Function(List<ZipFileHeader> zip) read) {
  final stream = InputFileStream(path);
  try {
    final directory = ZipDirectory()..read(stream);
    if (directory.filePosition < 0) {
      throw const FormatException(
        'Missing ZIP directory. Check for an incomplete or damaged download.',
      );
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
        final bytes = manifest == null
            ? entry.file!.getStream().toUint8List()
            : readManaEntry(entry, 512000);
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
      return zip
          .lastWhere((e) => e.filename == page)
          .file!
          .getStream()
          .toUint8List();
    });

// Inspect in the same way for a copied file and a Windows library link.
// Keep the isolate closures outside Book to avoid capturing listeners or futures.
Future<Map<String, dynamic>> _inspect(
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
  int count;
  if (ext == '.pdf') {
    final pdf = await PdfDocument.openFile(path);
    try {
      count = pdf.pages.length;
    } finally {
      await pdf.dispose();
    }
  } else if (ext == '.epub' || ext == '.txt') {
    pub = await Isolate.run(() => publication(path, ext == '.txt'));
    count = pub!.pages.length;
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
  final label =
      override ??
      identify(
        pub?.title?.isNotEmpty == true ? '${pub!.title}.epub' : name,
        result?.metadata,
        manifest,
      );
  if (pub != null && !linked) {
    await File(
      p.join(dir.path, 'pages.json'),
    ).writeAsString(jsonEncode(pub.pages));
  }
  return {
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
  };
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
  final Map<String, dynamic> data;
  String get name => data['name'];
  String get series => data['series'];
  String get issue => data['issue'];
  String get format => p.extension(name).substring(1).toUpperCase();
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
    final info = await _inspect(dir, name, path, null, linked: true);
    if (_removed) return;
    final prepared = Book(dir, {...info, ...data});
    await prepared._setInitialCover();
    if (_removed) return;
    // Keep any edits made while the cover was loading.
    // A linked EPUB or text book should not leave its full text in the cache.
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
      final plain = format == 'TXT';
      final text = await Isolate.run(() => publication(source, plain));
      _linkedPages = text.pages;
      data['count'] = text.pages.length;
      data['index'] = index.clamp(0, count - 1);
    }
  }

  void releaseText() => _linkedPages = null;

  Future<void> waitForCover() async {
    try {
      await _preparing;
    } catch (_) {
      /* Unreadable links can still be removed. */
    }
  }

  File get cover => File(p.join(dir.path, 'cover.png'));
  int get count => data['count'];
  int get index => data['index'] ?? 0;
  int get stars => data['stars'] ?? 0;
  bool get rtl => data['rtl'] ?? false;
  bool get done => data['done'] ?? false;
  int get touched => data['opened'] ?? 0;
  String get status => done
      ? 'Finished'
      : touched == 0
      ? 'Unread'
      : 'Reading';
  String get title => issue.isEmpty ? series : '$series  $issue';
  List? _linkedPages;
  List? get _pages => linked ? (_linkedPages ?? data['pages']) : _savedPages;
  late final List? _savedPages = data['externalPages'] == true
      ? jsonDecode(File(p.join(dir.path, 'pages.json')).readAsStringSync())
            as List
      : data['pages'];
  String? textAt(int i) {
    final String? s = _pages?[i];
    return s != null && s.startsWith(textPrefix)
        ? s.substring(textPrefix.length)
        : null;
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
      canvas.drawColor(const ui.Color(0xfffff5db), ui.BlendMode.src);
      final paragraph =
          (ui.ParagraphBuilder(
                  ui.ParagraphStyle(fontFamily: 'serif', fontSize: width / 18),
                )
                ..pushStyle(ui.TextStyle(color: const ui.Color(0xff30273c)))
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
      final doc = pdf ?? await PdfDocument.openFile(path);
      try {
        final page = doc.pages[i];
        final scale = math.min(width / page.width, 4096 / page.height);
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
    final String filename = _pages![i];
    final source = path;
    final other = data['archive'] == true;
    final bounded = hasManifest;
    final bytes = other
        ? await Isolate.run(() => archivePage(source, filename))
        : await Isolate.run(() => extract(source, filename, bounded: bounded));
    return _decodeImage(bytes, width, bounded: bounded);
  }

  static Future<ui.Image> _decodeImage(
    Uint8List bytes,
    int width, {
    required bool bounded,
  }) async {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (w, h) {
        if (bounded) {
          // Inspect the actual image header, not potentially inaccurate
          // dimensions supplied by the manifest. Limit both output axes.
          if (w < 1 ||
              h < 1 ||
              w > 65535 ||
              h > 65535 ||
              w * h > manaMaxPixels) {
            throw const FormatException(
              'Image dimensions exceed the reading limit.',
            );
          }
          final scale = math.min(
            1.0,
            math.min(width / w, 4096 / math.max(w, h)),
          );
          return ui.TargetImageSize(
            width: math.max(1, (w * scale).round()),
            height: math.max(1, (h * scale).round()),
          );
        }
        return ui.TargetImageSize(
          width: math.max(1, math.min(math.min(width, w), 4096 * w ~/ h)),
          height: null,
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
    final resource = coverPath;
    if (resource == null || coverIndex != null) {
      return setCover(coverIndex ?? 0);
    }
    final source = path;
    final bytes = await Isolate.run(
      () => extract(source, resource, bounded: true),
    );
    await _saveCover(await _decodeImage(bytes, 420, bounded: true));
  }

  Future<void> setCover(int i) async {
    await _saveCover(await page(i, 420));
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

class Shelf {
  Shelf(this.root);
  final Directory root;
  final books = <Book>[];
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
            for (final kind in BookLabelKind.values)
              if (b.data.containsKey(kind.key)) kind.key: b.labels(kind),
          },
    ];
    final temp = File('${_linkIndex.path}.new');
    await temp.writeAsString(jsonEncode(records), flush: true);
    await retrySharingViolation(() => temp.rename(_linkIndex.path));
  }

  Future<void> addLinks(List<Book> pending) => _mutate(() async {
    if (pending.isEmpty) return;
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
  });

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

  void load() {
    root.createSync(recursive: true);
    _loadRemoved();
    final cached = <String, Map<String, dynamic>>{};
    for (final d in root.listSync(followLinks: false).whereType<Directory>()) {
      final id = p.basename(d.path);
      if (_removedIds.contains(id)) continue;
      if (RegExp(r'^link-[a-f0-9]{64}$').hasMatch(id)) {
        final state = File(p.join(d.path, 'book.json'));
        if (state.existsSync()) {
          try {
            cached[id] = jsonDecode(state.readAsStringSync());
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
        if (!File(b.path).existsSync()) {
          throw const FormatException();
        }
        books.add(b);
      } catch (_) {
        failed++;
      }
    }
    if (_linkIndex.existsSync()) {
      try {
        final entries = jsonDecode(_linkIndex.readAsStringSync()) as List;
        for (final entry in entries) {
          final dir = linkDir(entry['linkedPath']);
          if (_removedIds.contains(p.basename(dir.path))) continue;
          books.add(Book(dir, cached[p.basename(dir.path)] ?? entry));
        }
      } catch (_) {
        _brokenIndex = true;
        failed++;
      }
    }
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
  }) async {
    if (!supported(name)) {
      throw const FormatException('Unsupported file type');
    }
    final staging = await root.createTemp('incoming-');
    try {
      final path = p.join(staging.path, 'source');
      final copy = File(path);
      final sink = copy.openWrite();
      try {
        await sink.addStream(stream);
      } finally {
        await sink.close();
      }
      final hash = (await sha256.bind(copy.openRead()).first).toString();
      final dest = p.join(root.path, hash);
      if (books.any((b) => b.dir.path == dest)) return null;
      final b = Book(staging, await _inspect(staging, name, path, override));
      await b._setInitialCover();
      b.save();
      return await _mutate(() async {
        if (books.any((b) => b.dir.path == dest)) return null;
        if (_removedIds.contains(hash)) {
          await _finishCleanup(hash);
          await _clearRemoved(hash);
        }
        if (await FileSystemEntity.type(dest, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const FormatException('Existing copy needs recovery');
        }
        final stored = Book(
          await retrySharingViolation(() => staging.rename(dest)),
          b.data,
        );
        books.insert(0, stored);
        return stored;
      });
    } finally {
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
