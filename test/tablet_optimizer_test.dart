import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/mana_format.dart';
import 'package:mana_reader/tablet_export.dart';
import 'package:mana_reader/tablet_optimizer.dart';
import 'package:path/path.dart' as p;

Future<Uint8List> _fullPixels(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return Uint8List.sublistView(data!);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const encoder = String.fromEnvironment('MANA_TEST_CWEBP');
  late Directory root;
  late File source, output;
  final image = File('assets/shelf_scene.png').readAsBytesSync();
  const xml =
      '<ComicInfo><Series>Test</Series><Pages><Page Image="1" Type="FrontCover"/></Pages></ComicInfo>';
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-export-test-');
    source = File(p.join(root.path, 'Source.ZiP'));
    output = File(p.join(root.path, 'Result.cbz'));
    source.writeAsBytesSync(
      ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile.string('volume/cOmIcInFo.XmL', xml))
          ..addFile(ArchiveFile.bytes('volume/page 10.png', image))
          ..addFile(ArchiveFile.bytes('volume/page 2.PNG', image)),
      ),
    );
  });
  tearDown(
    () => Shelf(root).retrySharingViolation(() => root.delete(recursive: true)),
  );

  test('Never replaces the source or an existing destination', () async {
    output.writeAsStringSync('existing');
    await expectLater(optimizeForTablet(source, output), throwsFormatException);
    await expectLater(optimizeForTablet(source, source), throwsFormatException);
    expect(output.readAsStringSync(), 'existing');
  });

  test('Cancellation is handled before opening the encoder', () async {
    await expectLater(
      optimizeForTablet(source, output, cancelled: () => true),
      throwsA(isA<TabletCancelled>()),
    );
    expect(root.listSync(), hasLength(1));
  });

  test(
    'Lossless preview and export reject resizing before any writes',
    () async {
      await expectLater(
        previewForTablet(source, maxWidth: 256, lossless: true),
        throwsFormatException,
      );
      await expectLater(
        optimizeForTablet(source, output, maxWidth: 256, lossless: true),
        throwsFormatException,
      );
      expect(root.listSync(), hasLength(1));
    },
  );

  group(
    'Packaged WebP encoder',
    () {
      test(
        'Lossless output matches every source pixel and the preview',
        () async {
          final opaque = File('assets/manareader.png').readAsBytesSync();
          source.writeAsBytesSync(
            ZipEncoder().encode(
              Archive()
                ..addFile(ArchiveFile.bytes('0.png', image))
                ..addFile(ArchiveFile.bytes('1.png', opaque))
                ..addFile(ArchiveFile.bytes('2.png', image)),
            ),
          );
          final preview = await previewForTablet(
            source,
            lossless: true,
            pageIndex: 1,
            quality: 1,
          );
          expect(preview.outputBytes, lessThan(preview.originalBytes));
          final result = await optimizeForTablet(
            source,
            output,
            lossless: true,
            extraEntries: (book, pages) =>
                tabletExportEntries(book, pages, includeManifest: true),
          );
          expect(result.converted, 1);
          final pages = scanComic(output.path).manifest!.pages;
          expect(pages[1].width, 1024);
          expect(pages[1].height, 1024);
          final encoded = extract(output.path, pages[1].path);
          expect(encoded, preview.optimized);
          expect(ascii.decode(encoded.sublist(12, 16)), 'VP8L');
          final original = await _fullPixels(opaque);
          final actual = await _fullPixels(encoded);
          expect(actual.length, 1024 * 1024 * 4);
          expect(actual.length, original.length);
          expect(
            actual.indexed.every((pair) => pair.$2 == original[pair.$1]),
            isTrue,
          );
          // Flutter premultiplies alpha. A transparent source stays intact.
          expect(extract(output.path, pages[2].path), image);
          expect(extract(output.path, pages.first.path), image);
        },
      );
      test(
        'Preview matches verified export and preserves cover, order and metadata',
        () async {
          final before = source.readAsBytesSync();
          final preview = await previewForTablet(source, maxWidth: 256);
          expect(preview.pageIndex, 0);
          expect(preview.outputBytes, lessThan(preview.originalBytes));
          final result = await optimizeForTablet(
            source,
            output,
            maxWidth: 256,
            extraEntries: (book, pages) =>
                tabletExportEntries(book, pages, includeManifest: true),
          );
          expect(result.pages, 2);
          expect(result.converted, 1);
          expect(result.outputBytes, output.lengthSync());
          expect(source.readAsBytesSync(), before);
          final comic = scanComic(output.path);
          expect(comic.manifest!.coverIndex, 1);
          expect(comic.manifest!.pages.first.width, 256);
          expect(comic.manifest!.pages.first.height, 128);
          expect(comic.scan.pages, ['pages/00001.webp', 'pages/00002.png']);
          expect(comic.scan.metadata, xml);
          expect(
            extract(output.path, comic.scan.pages.first),
            preview.optimized,
          );
          expect(extract(output.path, comic.scan.pages.last), image);
          final repeat = File(p.join(root.path, 'Standard.cbz'));
          final plain = await optimizeForTablet(
            output,
            repeat,
            extraEntries: (book, pages) =>
                tabletExportEntries(book, pages, includeManifest: false),
          );
          expect(plain.converted, 0);
          expect(scanComic(repeat.path).manifest, isNull);
          expect(
            extract(repeat.path, comic.scan.pages.first),
            preview.optimized,
          );
        },
      );
      test(
        'Explicit reading order and separate cover survive a new edition',
        () async {
          final tiny = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          );
          final manifest = jsonEncode({
            'metadata': {
              'conformsTo': divinaProfile,
              'title': 'A test book',
              'identifier': 'test:1',
            },
            'readingOrder': [
              {'href': 'b.png', 'id': 'first'},
              {'href': 'a.png', 'id': 'second'},
            ],
            'resources': [
              {'href': 'art.png', 'rel': 'cover'},
            ],
          });
          source.writeAsBytesSync(
            ZipEncoder().encode(
              Archive()
                ..addFile(ArchiveFile.string(manaManifestName, manifest))
                ..addFile(ArchiveFile.bytes('a.png', image))
                ..addFile(ArchiveFile.bytes('b.png', tiny))
                ..addFile(ArchiveFile.bytes('art.png', image)),
            ),
          );
          final copied = await optimizeForTablet(
            source,
            output,
            maxWidth: 256,
            keepSeparateCover: true,
            extraEntries: (book, pages) =>
                tabletExportEntries(book, pages, includeManifest: true),
          );
          final book = scanComic(output.path).manifest!;
          expect(copied.pages, 2);
          expect(book.pages.map((e) => e.id), ['first', 'second']);
          expect(book.pages.first.width, 1);
          expect(book.pages.last.width, 256);
          expect(book.editionId, 'test:1');
          expect(book.coverIndex, isNull);
          expect(extract(output.path, book.coverPath!), image);
          final plain = File(p.join(root.path, 'Plain.cbz'));
          await optimizeForTablet(
            source,
            plain,
            extraEntries: (book, pages) =>
                tabletExportEntries(book, pages, includeManifest: false),
          );
          final plainRead = scanComic(plain.path);
          expect(plainRead.scan.pages, hasLength(2));
          expect(plainRead.manifest, isNull);
          expect(plainRead.scan.metadata, contains('A test book'));
        },
      );
      test(
        'Keeps smaller original pages and color-sensitive PNGs intact',
        () async {
          // A 256x256 one-bit black page takes fewer bytes than lossy WebP.
          final small = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAQAAAAEAAQAAAAB0CZXLAAAAH0lEQVR4nO3BAQ0AAADCoPdPbQ43oAAAAAAAAAAAvg0hAAAB8Wch7gAAAABJRU5ErkJggg==',
          );
          // Tag a second, compressible page with non-sRGB gamma after IHDR.
          final gamma = Uint8List.fromList([
            ...ascii.encode('gAMA'),
            0,
            1,
            134,
            160,
          ]);
          final crc = ByteData(4)..setUint32(0, getCrc32(gamma));
          final tagged = Uint8List.fromList([
            ...image.take(33),
            0,
            0,
            0,
            4,
            ...gamma,
            ...crc.buffer.asUint8List(),
            ...image.skip(33),
          ]);
          source.writeAsBytesSync(
            ZipEncoder().encode(
              Archive()
                ..addFile(ArchiveFile.bytes('0.png', image))
                ..addFile(ArchiveFile.bytes('1.png', small))
                ..addFile(ArchiveFile.bytes('2.png', tagged)),
            ),
          );
          final result = await optimizeForTablet(source, output);
          expect(result.converted, 0);
          final pages = scan(output.path).pages;
          expect(extract(output.path, pages[1]), small);
          expect(extract(output.path, pages[2]), tagged);
        },
      );
      test(
        'No partial output after cancellation, failed metadata validation or save race',
        () async {
          var cancelled = false;
          await expectLater(
            optimizeForTablet(
              source,
              output,
              cancelled: () => cancelled,
              progress: (i, total) => cancelled = i == 1,
            ),
            throwsA(isA<TabletCancelled>()),
          );
          expect(root.listSync(), hasLength(1));
          await expectLater(
            optimizeForTablet(
              source,
              output,
              extraEntries: (book, pages) => {'mana-format': utf8.encode('1')},
            ),
            throwsFormatException,
          );
          expect(root.listSync(), hasLength(1));
          await expectLater(
            optimizeForTablet(
              source,
              output,
              progress: (i, total) {
                if (i == 1) output.writeAsStringSync('winner');
              },
            ),
            throwsFormatException,
          );
          expect(root.listSync(), hasLength(2));
          expect(output.readAsStringSync(), 'winner');
        },
      );
    },
    skip: encoder.isEmpty || !(Platform.isWindows || Platform.isMacOS)
        ? 'Requires --dart-define=MANA_TEST_CWEBP=<packaged encoder>'
        : false,
  );
}
