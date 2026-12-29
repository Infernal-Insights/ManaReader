import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/windows_open.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;
  late Shelf shelf;
  late File comic;
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mana-shell-');
    shelf = Shelf(sandbox.createTempSync('library'))..load();
    final image = File('assets/manareader.png').readAsBytesSync();
    comic = File(p.join(sandbox.path, '冒険 (vol. 2) [#1].CBZ'))
      ..writeAsBytesSync(
        ZipEncoder().encode(
          Archive()
            ..addFile(ArchiveFile.bytes('1.png', image))
            ..addFile(ArchiveFile.bytes('2.png', image)),
        ),
      );
  });
  tearDown(() async {
    await shelf.waitForRemovals();
    await shelf.retrySharingViolation(() => sandbox.delete(recursive: true));
  });

  test('recognize shell documents and leave ordinary archives alone', () {
    for (final flag in ['--manaserver', '--manashelf']) {
      expect(isServerLaunch(flag), isTrue);
      expect(windowsBookArgument([flag, comic.path]), comic.path);
    }
    expect(isServerLaunch('--reader'), isFalse);
    for (final ext in [
      'cbz',
      'CBR',
      'cb7',
      'cbt',
      'ePub',
      'azw3',
      'mobi',
      'fb2',
      'djvu',
    ]) {
      final name = 'A book.$ext';
      expect(windowsBookArgument([name]), p.absolute(name));
    }
    for (final arg in [
      '--manaserver',
      '--setting=test.cbz',
      'x.Zip',
      'a.rar',
      'b.7z',
      'c.tar',
      'x.cbz.exe',
    ]) {
      expect(windowsBookArgument([arg]), isNull);
    }
  });

  test(
    'read in place, resume after restart, and leave the source unchanged',
    () async {
      final original = comic.readAsBytesSync();
      final book = await windowsBook(shelf, null, comic.path);
      expect(book.linked, isTrue);
      expect(book.count, 2);
      expect(book.path, comic.path);
      book.data['index'] = 1;
      book.save();
      expect(await windowsBook(shelf, null, comic.path), same(book));
      shelf = Shelf(shelf.root)..load();
      final reopened = await windowsBook(shelf, null, comic.path);
      expect(reopened.index, 1);
      expect(shelf.books, hasLength(1));
      await shelf.remove(reopened);
      final fresh = await windowsBook(shelf, null, comic.path);
      expect(fresh.cover.existsSync(), isTrue);
      expect(fresh.index, 0);
      expect(comic.readAsBytesSync(), original);
    },
  );

  test('reuse a saved copy and never expose a private copy', () async {
    final book = (await shelf.add('Old name.cbz', comic.openRead()))!;
    expect(await windowsBook(shelf, null, comic.path), same(book));
    expect(shelf.books, hasLength(1));
    expect(
      await shelf.moveBooksTo(shelf.loadPrivateLibrary(), [book]),
      isEmpty,
    );
    await expectLater(
      windowsBook(shelf, null, comic.path),
      throwsFormatException,
    );
    expect(shelf.books, isEmpty);
  });

  test(
    'blocked, missing and malformed documents leave no library entry',
    () async {
      final manager = Manager(shelf.root, reader: shelf);
      addTearDown(manager.dispose);
      manager.setPrivacy([comic.path], private: true);
      await expectLater(
        windowsBook(shelf, manager, comic.path),
        throwsFormatException,
      );
      final bad = File(p.join(sandbox.path, 'missing.cbz'));
      await expectLater(
        windowsBook(shelf, manager, bad.path),
        throwsFormatException,
      );
      bad.writeAsStringSync('Not a comic');
      await expectLater(
        windowsBook(shelf, manager, bad.path),
        throwsA(anything),
      );
      expect(shelf.books, isEmpty);
      expect((Shelf(shelf.root)..load()).books, isEmpty);
    },
  );
}
