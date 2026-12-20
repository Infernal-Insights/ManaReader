import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/formats.dart';
import 'package:path/path.dart' as p;

// Distinct widths let us check the order of the decoded pages, not just the
// names in the index. All images and archives are generated for this test.
Future<Uint8List> _page(int width, {int color = 0xffeeccaa}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(ui.Color(color), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, 20);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.sublistView(bytes!);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<void> _checkComic(Book book) async {
  expect(formatLabel(book.name), 'CBZ');
  expect(book.count, 3);
  expect(book.data['pages'], [
    '作品/Chapter 2/page 2.PnG',
    '作品/Chapter 2/page 10.png',
    '作品/Chapter 10/page 1.PNG',
  ]);
  for (final (index, width) in [6, 9, 12].indexed) {
    final image = await book.page(index, 160);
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
  late List<int> comic;
  const metadata =
      '<ComicInfo><Series>Blue River</Series><Number>7</Number></ComicInfo>';
  Future<List<int>> edition(int color) async {
    final first = await _page(6, color: color),
        second = await _page(9),
        last = await _page(12);
    return ZipEncoder().encode(
      Archive()
        ..addFile(ArchiveFile.bytes('作品/Chapter 10/page 1.PNG', last))
        ..addFile(ArchiveFile.bytes('作品/Chapter 2/page 10.png', second))
        ..addFile(ArchiveFile.bytes('作品/Chapter 2/page 2.PnG', first))
        ..addFile(ArchiveFile.string('作品/cOmIcInFo.xML', metadata))
        ..addFile(ArchiveFile.string('作品/credits.txt', 'Example'))
        ..addFile(ArchiveFile.bytes('__MACOSX/._cover.png', last))
        ..addFile(ArchiveFile.bytes('作品/.thumbnails/page 1.png', last))
        ..addFile(ArchiveFile.bytes('作品/.cover.png', last)),
    );
  }

  setUpAll(() async {
    comic = await edition(0xffeeccaa);
  });
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mana-parity-');
    shelf = Shelf(sandbox.createTempSync('shelf'))..load();
  });
  tearDown(() async {
    await shelf.retrySharingViolation(() => sandbox.delete(recursive: true));
  });

  for (final ext in ['ZiP', 'cBz']) {
    test(
      'Copied .$ext reads nested pages, metadata and saved progress',
      () async {
        final name = 'Unsorted_v03.$ext';
        final book = (await shelf.add(name, Stream.value(comic)))!;
        expect(book.series, 'Blue River');
        expect(book.issue, '#7');
        await _checkComic(book);
        final oldCover = book.cover.readAsBytesSync();
        await book.setCover(2);
        expect(book.cover.readAsBytesSync(), isNot(equals(oldCover)));
        book.data['index'] = 1;
        book.save();
        final alias = ext == 'ZiP' ? 'same.cbz' : 'same.zip';
        expect(await shelf.add(alias, Stream.value(comic)), isNull);
        final reloaded = (Shelf(shelf.root)..load()).books.single;
        expect(reloaded.index, 1);
        expect(reloaded.cover.readAsBytesSync(), book.cover.readAsBytesSync());
        expect(reloaded.name, name);
        await _checkComic(reloaded);
      },
    );

    test(
      'Invalid .$ext leaves no partial copy and does not block the next import',
      () async {
        final textOnly = ZipEncoder().encode(
          Archive()
            ..addFile(ArchiveFile.string('ComicInfo.xml', metadata))
            ..addFile(ArchiveFile.string('notes.txt', 'No pages')),
        );
        for (final invalid in [textOnly, comic.take(12).toList()]) {
          await expectLater(
            shelf.add('Broken.$ext', Stream.value(invalid)),
            throwsA(isA<FormatException>()),
          );
          expect(shelf.books, isEmpty);
          expect(shelf.root.listSync(), isEmpty);
        }
        expect(await shelf.add('Working.$ext', Stream.value(comic)), isNotNull);
      },
    );
  }

  test(
    'Linked ZIP and CBZ keep ComicInfo and approved titles after restart',
    () async {
      final source = sandbox.createTempSync('books');
      final nested = source.createTempSync('more');
      final zip = File(p.join(source.path, 'Unknown.ZiP'))
        ..writeAsBytesSync(comic);
      // The reader skips identical pages even across different extensions.
      // Give each edition a distinct first page while preserving its width.
      final cbz = File(p.join(nested.path, 'Other.cBz'))
        ..writeAsBytesSync(await edition(0xffaabbee));
      final custom = File(p.join(nested.path, 'Manual.zip'))
        ..writeAsBytesSync(await edition(0xffccaaee));
      final originals = {
        for (final file in [zip, cbz, custom])
          file.path: file.readAsBytesSync(),
      };
      final stat = custom.statSync();
      final stamp =
          '${stat.modified.millisecondsSinceEpoch}/${stat.size}/${custom.path}';
      final scan = await scanFolder(source.path, shelf.root);
      final result = await importFolder(
        shelf,
        scan,
        link: true,
        cancelled: () => false,
        progress: (_, _) {},
        approved: {stamp: (series: 'Approved name', issue: 'Vol. 1')},
      );
      expect(result.errors, isEmpty);
      expect(result.added, 3);

      // Reopen before lazy inspection, as when the app closes immediately
      // after linking a folder and the covers have not yet been generated.
      for (final book in (Shelf(shelf.root)..load()).books) {
        await book.openLink();
        await _checkComic(book);
        book.data['index'] = 2;
        book.save();
      }
      final restored = Shelf(shelf.root)..load();
      expect(restored.failed, 0);
      expect(
        restored.books.map((book) => book.path),
        unorderedEquals([zip.path, cbz.path, custom.path]),
      );
      for (final book in restored.books) {
        expect(book.linked, isTrue);
        expect(book.index, 2);
        expect(
          book.series,
          book.path == custom.path ? 'Approved name' : 'Blue River',
        );
        expect(book.issue, book.path == custom.path ? 'Vol. 1' : '#7');
        expect(File(p.join(book.dir.path, 'source')).existsSync(), isFalse);
        await _checkComic(book);
        expect(File(book.path).readAsBytesSync(), originals[book.path]);
      }
    },
  );
}
