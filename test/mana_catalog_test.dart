import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:path/path.dart' as p;

// Distinct image widths let assertions check the decoded page and chosen cover
// rather than merely trusting the index written by the importer.
Future<Uint8List> _image(int width) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xffeeccaa), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, 12);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.sublistView(bytes!);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

int _coverWidth(Book book) =>
    ByteData.sublistView(book.cover.readAsBytesSync()).getUint32(16);

// Alter one central directory CRC while preserving the actual PNG bytes.
Uint8List _badChecksum(List<int> archive, String path) {
  final bytes = Uint8List.fromList(archive);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i + 46 < bytes.length; i++) {
    if (data.getUint32(i, Endian.little) != 0x02014b50) continue;
    final length = data.getUint16(i + 28, Endian.little);
    if (String.fromCharCodes(bytes, i + 46, i + 46 + length) == path) {
      bytes[i + 16] ^= 1;
      return bytes;
    }
  }
  throw StateError('Missing fixture entry');
}

Future<void> _checkPages(Book book, List<int> widths) async {
  expect(book.count, widths.length);
  for (final (index, width) in widths.indexed) {
    final image = await book.page(index, 100);
    try {
      expect(image.width, width);
    } finally {
      image.dispose();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;
  late Shelf shelf;
  late Uint8List a, b, cover;
  setUpAll(() async {
    a = await _image(11);
    b = await _image(22);
    cover = await _image(33);
  });
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mana-profile-');
    shelf = Shelf(sandbox.createTempSync('shelf'))..load();
  });
  tearDown(() async {
    await shelf.retrySharingViolation(() => sandbox.delete(recursive: true));
  });

  const divina = 'https://readium.org/webpub-manifest/profiles/divina';
  const mana =
      'https://github.com/Infernal-Insights/ManaReader/blob/main/docs/mana-book-format.md';
  const title = 'Vol. 7 [Unabridged]';
  const identifier = 'urn:uuid:3012ae67-bc21-4c50-ac89-254c06a66ccc';
  const comicInfo =
      '<ComicInfo><Series>Blue River</Series><Number>4</Number></ComicInfo>';
  List<int> comic({
    bool marker = true,
    bool separateCover = false,
    bool withInfo = false,
    bool collection = false,
    String? raw,
    String second = '1.png',
  }) {
    final avif = second.endsWith('.avif');
    final manifest = {
      'metadata': {
        'conformsTo': [divina, if (marker) mana],
        'title': title,
        'identifier': identifier,
        'readingProgression': 'rtl',
        'layout': 'scrolled',
        if (collection)
          'belongsTo': {
            'series': [
              {'name': 'Sea Wind', 'position': 8},
            ],
          },
      },
      'readingOrder': [
        {
          'href': '2.png',
          'type': 'image/png',
          'id': 'front',
          'width': 22,
          'height': 12,
          'properties': {'page': 'right'},
        },
        {
          'href': second,
          'type': avif ? 'image/avif' : 'image/png',
          'id': 'back',
          if (!separateCover) 'rel': 'cover',
        },
      ],
      if (separateCover)
        'resources': [
          {'href': 'art.png', 'type': 'image/png', 'rel': 'cover'},
        ],
    };
    final zip = Archive();
    if (marker) zip.addFile(ArchiveFile.string('mana-format', '1\n'));
    zip.addFile(
      ArchiveFile.string('manifest.json', raw ?? jsonEncode(manifest)),
    );
    zip.addFile(ArchiveFile.bytes(avif ? second : '1.png', a));
    zip.addFile(ArchiveFile.bytes('2.png', b));
    if (separateCover) zip.addFile(ArchiveFile.bytes('art.png', cover));
    if (withInfo) zip.addFile(ArchiveFile.string('ComicInfo.xml', comicInfo));
    return ZipEncoder().encode(zip);
  }

  test(
    'Mana order, cover, page metadata and user choices survive restart',
    () async {
      final book = (await shelf.add('guess_v9.cbz', Stream.value(comic())))!;
      expect(book.hasManifest, isTrue);
      expect(book.isMana, isTrue);
      expect(book.title, title);
      expect(book.manifestTitle, title);
      expect(book.editionId, identifier);
      expect(book.rtl, isTrue);
      expect(book.scrolled, isTrue);
      expect(book.coverIndex, 1);
      expect(_coverWidth(book), 11);
      expect(book.pageId(0), 'front');
      expect(book.pageId(1), 'back');
      expect(book.pageInfo(0)?['width'], 22);
      expect(book.pageInfo(0)?['height'], 12);
      expect(book.pageInfo(0)?['placement'], 'right');
      expect(book.pageInfo(1)?['path'], '1.png');
      expect(scan(book.path).pages, ['2.png', '1.png']);
      await _checkPages(book, [22, 11]);
      await book.setCover(0);
      book.data.addAll({'index': 1, 'rtl': false});
      book.save();
      expect(book.data['lastPageId'], 'back');
      expect(Book(book.dir, {...book.data, 'index': 0}).index, 1);
      expect(
        Book(book.dir, {
          ...book.data,
          'index': 0,
          'lastPageId': 'unknown',
        }).index,
        0,
      );
      final restored = (Shelf(shelf.root)..load()).books.single;
      expect(restored.rtl, isFalse);
      expect(restored.scrolled, isTrue);
      expect(restored.editionId, identifier);
      expect(restored.pageId(restored.index), 'back');
      expect(restored.pageInfo(1)?['isCover'], isTrue);
      expect(_coverWidth(restored), 22);
      await _checkPages(restored, [22, 11]);
    },
  );

  test(
    'Plain Divina link honors a separate cover without adding an extra page',
    () async {
      final data = comic(
        marker: false,
        separateCover: true,
        withInfo: true,
        collection: true,
      );
      final source = File(p.join(sandbox.path, 'name.zip'))
        ..writeAsBytesSync(data);
      final link = Book(shelf.linkDir(source.path), {
        'linkedPath': source.path,
        'name': 'name.zip',
        'series': 'name',
        'issue': '',
        'customLabels': false,
        'added': 1,
      });
      await shelf.addLinks([link]);
      await link.openLink();
      expect(link.editionId, identifier);
      expect(link.isMana, isFalse);
      expect(link.title, 'Blue River  #4');
      expect(link.manifestTitle, title);
      expect(link.coverPath, 'art.png');
      expect(link.coverIndex, isNull);
      expect(_coverWidth(link), 33);
      await _checkPages(link, [22, 11]);
      final restored = (Shelf(shelf.root)..load()).books.single;
      expect(restored.pageId(0), 'front');
      expect(restored.rtl, isTrue);
      expect(_coverWidth(restored), 33);
      expect(source.readAsBytesSync(), data);
    },
  );

  test(
    'Declared collection and position take precedence over filename guesses',
    () async {
      final book = (await shelf.add(
        'bad-source-v09.cbz',
        Stream.value(comic(collection: true)),
      ))!;
      expect(book.series, 'Sea Wind');
      expect(book.issue, '#8');
      expect(book.manifestTitle, title);
    },
  );

  test(
    'User-approved text supersedes ComicInfo and the publication title',
    () async {
      final book = (await shelf.add(
        'guess.cbz',
        Stream.value(comic(withInfo: true)),
        override: (series: 'Edited name', issue: 'Issue one'),
      ))!;
      expect(book.title, 'Edited name  Issue one');
      expect(book.manifestTitle, title);
      expect(scan(book.path).metadata, comicInfo);
    },
  );

  test(
    'Unrelated JSON preserves ordinary CBZ order and legacy settings',
    () async {
      final book = (await shelf.add(
        'normal.cbz',
        Stream.value(
          comic(marker: false, raw: '{"theme":"other"}', withInfo: true),
        ),
      ))!;
      expect(book.hasManifest, isFalse);
      expect(book.title, 'Blue River  #4');
      expect(book.editionId, isNull);
      expect(book.pageId(0), isNull);
      expect(book.pageInfo(1), isNull);
      expect(book.scrolled, isFalse);
      expect(_coverWidth(book), 11);
      await _checkPages(book, [11, 22]);
    },
  );

  test(
    'Invalid declared publications cannot silently become partial CBZs',
    () async {
      for (final bytes in [
        comic(raw: '{'),
        comic(second: 'missing.png'),
        comic(second: 'bad.avif'),
        comic(marker: false, second: 'missing.png'),
        _badChecksum(comic(), '1.png'),
        _badChecksum(comic(separateCover: true), 'art.png'),
      ]) {
        await expectLater(
          shelf.add('broken.cbz', Stream.value(bytes)),
          throwsA(isA<FormatException>()),
        );
        expect(shelf.books, isEmpty);
        expect(shelf.root.listSync(), isEmpty);
      }
    },
  );

  test(
    'Page reads verify CRC even when the declared cover was valid',
    () async {
      final bytes = _badChecksum(comic(), '2.png');
      final book = (await shelf.add('damaged.cbz', Stream.value(bytes)))!;
      expect(_coverWidth(book), 11);
      await expectLater(book.page(0, 400), throwsA(isA<FormatException>()));
    },
  );
}
