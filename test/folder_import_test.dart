import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/folder_dialog.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/main.dart';
import 'package:path/path.dart' as p;
import 'mac_access_stub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox, source;
  late Shelf shelf;
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mana-folder-test-');
    source = sandbox.createTempSync('books');
    shelf = Shelf(sandbox.createTempSync('library'))..load();
  });
  tearDown(() async {
    await shelf.retrySharingViolation(() => sandbox.delete(recursive: true));
  });
  File make(String relative, List<int> bytes) {
    final file = File(p.normalize(p.join(source.path, relative)))
      ..createSync(recursive: true);
    return file..writeAsBytesSync(bytes);
  }

  final png = File(
    'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
  ).readAsBytesSync();
  final comic = ZipEncoder().encode(
    Archive()
      ..addFile(ArchiveFile.bytes('2.png', png))
      ..addFile(ArchiveFile.bytes('1.png', png)),
  );
  Future<ImportReport> add(FolderScan scan, {bool link = true}) => importFolder(
    shelf,
    scan,
    link: link,
    cancelled: () => false,
    progress: (_, _) {},
  );

  test(
    'scan all levels, prepare on demand and remove links without deleting source',
    () async {
      final originals = [
        make('Volume 1.CBZ', comic),
        make('story/深い/Volume 2.Zip', comic),
        make('story/novel.TXT', 'test book'.codeUnits),
      ];
      make('story/page.jpg', png);
      make('story/misc.dat', [1]);
      make('empty.pdf', []);
      final scan = await scanFolder(source.path, shelf.root);
      expect(scan.files.length, 3);
      expect(scan.bytes, 2 * comic.length + 9);
      expect(scan.skipped, isEmpty);
      final first = await add(scan);
      expect(first.added, 2);
      expect(first.duplicates, 1);
      expect((await add(scan)).duplicates, 3);
      expect(
        shelf.books.singleWhere((b) => b.format == 'TXT').path,
        originals.last.path,
      );
      expect(
        shelf.books.singleWhere((b) => b.format != 'TXT').path,
        isIn(originals.take(2).map((f) => f.path)),
      );
      expect(shelf.root.listSync().length, 1);
      for (final b in shelf.books) {
        expect(b.indexed, isFalse);
        await b.prepare();
        expect(b.count, b.format == 'TXT' ? 1 : 2);
        expect(b.cover.existsSync(), isTrue);
        expect(File(p.join(b.dir.path, 'source')).existsSync(), isFalse);
        b.data['stars'] = 4;
        b.save();
      }
      final reload = Shelf(shelf.root)..load();
      expect(reload.failed, 0);
      expect(reload.books.length, 2);
      for (final b in reload.books.toList()) {
        expect(b.stars, 4);
        expect(b.linked, isTrue);
        if (b.format == 'TXT') {
          expect(File(p.join(b.dir.path, 'pages.json')).existsSync(), isFalse);
          await b.openLink();
          expect(b.textAt(0), 'test book');
        } else {
          final image = await b.page(1, 128);
          image.dispose();
        }
        await reload.remove(b);
      }
      await reload.waitForRemovals();
      expect((Shelf(shelf.root)..load()).books, isEmpty);
      for (final f in originals) {
        expect(f.existsSync(), isTrue);
      }
      expect(originals.first.readAsBytesSync(), comic);
    },
  );

  test(
    'copy keeps original behavior, existing copied bytes are skipped when linking',
    () async {
      make('one/Volume.cbz', comic);
      final scan = await scanFolder(source.path, shelf.root);
      expect((await add(scan, link: false)).added, 1);
      expect(shelf.books.single.linked, isFalse);
      expect((await add(scan)).duplicates, 1);
      expect((await add(scan, link: false)).duplicates, 1);
      expect(shelf.books.length, 1);
    },
  );

  test('offline link stays removable after restart', () async {
    final file = make('sub/novel.txt', 'words'.codeUnits);
    await add(await scanFolder(source.path, shelf.root));
    await file.rename('${file.path}.moved');
    final reload = Shelf(shelf.root)..load();
    final b = reload.books.single;
    await expectLater(b.prepare(), throwsA(anything));
    await reload.remove(b);
    await reload.waitForRemovals();
    expect(File('${file.path}.moved').existsSync(), isTrue);
  });

  testWidgets(
    'Add books offers a recursive folder, individual files and a comic from images',
    (t) async {
      await t.pumpWidget(ManaReader(shelf));
      await t.tap(find.text('Add books'));
      await t.pumpAndSettle();
      expect(find.text('Choose a folder'), findsOneWidget);
      expect(find.text('Choose files'), findsOneWidget);
      expect(find.text('Import image folder'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(shelf.books, isEmpty);
    },
  );

  testWidgets(
    'Read in place is the desktop default, oversized copy cannot start',
    (t) async {
      stubMacAccess(t);
      final huge = FolderScan([
        (
          name: 'Huge.cbz',
          relative: 'Huge.cbz',
          path: 'Huge.cbz',
          size: 1 << 60,
          labels: null,
        ),
      ], []);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FolderDialog(shelf, null, const {}, selection: huge),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Read in place'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Add book'))
            .onPressed,
        isNotNull,
      );
      await t.tap(find.text('Copy into library'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Add book'))
            .onPressed,
        isNull,
      );
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  const collection = String.fromEnvironment('LINK_SCAN');
  if (collection.isNotEmpty) {
    test(
      'read-only full folder import into an isolated link index',
      () async {
        final scan = await scanFolder(collection, shelf.root);
        expect(scan.files, isNotEmpty);
        expect(scan.skipped, isEmpty);
        final r = await add(scan);
        expect(r.errors, isEmpty);
        expect(r.added + r.duplicates, scan.files.length);
        final reload = Shelf(shelf.root)..load();
        expect(reload.books.length, r.added);
        expect(reload.books.every((b) => b.linked), isTrue);
        expect(shelf.root.listSync().length, 1);
        expect((await add(scan)).duplicates, scan.files.length);
        stdout.writeln(
          'Added ${r.added} links for ${scan.bytes} bytes, index size ${File(p.join(shelf.root.path, "links.json")).lengthSync()} bytes. No originals copied.',
        );
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
