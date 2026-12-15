import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/mana_format.dart';
import 'package:mana_reader/tablet_export.dart';
import 'package:mana_reader/tablet_optimizer.dart';
import 'package:path/path.dart' as p;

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

  group(
    'Packaged WebP encoder',
    () {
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
    skip: encoder.isEmpty || !Platform.isWindows
        ? 'Requires --dart-define=MANA_TEST_CWEBP=<packaged cwebp.exe>'
        : false,
  );
}
