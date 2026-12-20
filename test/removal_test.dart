import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart'
    show
        CloseHandle,
        CreateFile,
        FILE_ATTRIBUTE_NORMAL,
        FILE_SHARE_READ,
        GENERIC_READ,
        INVALID_HANDLE_VALUE,
        OPEN_EXISTING;

class _BusyLink extends Book {
  _BusyLink(super.dir, super.data);
  final finished = Completer<void>();

  @override
  Future<void> waitForCover() => finished.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const text = 'An original page of text for these removal tests.';
  late Directory temp;
  late Shelf shelf;
  late File original;
  final opened = <Shelf>[];

  Shelf reopen() {
    final loaded = Shelf(shelf.root)..load();
    opened.add(loaded);
    return loaded;
  }

  setUp(() {
    opened.clear();
    temp = Directory.systemTemp.createTempSync('mana-removal-');
    shelf = Shelf(temp.createTempSync('library'))..load();
    original = File(p.join(temp.path, 'Example.txt'))..writeAsStringSync(text);
  });

  tearDown(() async {
    for (final library in [shelf, ...opened]) {
      await library.waitForRemovals();
    }
    await shelf.retrySharingViolation(() => temp.delete(recursive: true));
  });

  Map<String, dynamic> linkedRecord() => {
    'name': 'Example.txt',
    'linkedPath': original.path,
    'series': 'Example',
    'issue': '',
    'added': 0,
  };

  test(
    'a held Windows file cannot keep a deleted copy on the shelf',
    () async {
      final book = (await shelf.add('Example.txt', original.openRead()))!;
      final handle = using(
        (arena) => CreateFile(
          book.path.toNativeUtf16(allocator: arena),
          GENERIC_READ,
          FILE_SHARE_READ,
          nullptr,
          OPEN_EXISTING,
          FILE_ATTRIBUTE_NORMAL,
          0,
        ),
      );
      expect(handle, isNot(INVALID_HANDLE_VALUE));
      try {
        await expectLater(
          File(book.path).delete(),
          throwsA(isA<FileSystemException>()),
        );
        await shelf.remove(book);
        expect(shelf.books, isEmpty);
        expect(File(book.path).existsSync(), isTrue);
        final marker = File(
          p.join(shelf.root.path, '.removed', p.basename(book.dir.path)),
        );
        expect(marker.existsSync(), isTrue);
        // Simulate a restart after the background deletion hits the same lock.
        final reloaded = reopen();
        expect(reloaded.books, isEmpty);
        expect(reloaded.failed, 0);
      } finally {
        CloseHandle(handle);
      }
      final reloaded = reopen();
      final restored = await reloaded.add('Example.txt', original.openRead());
      expect(restored, isNotNull);
      expect(reopen().books, hasLength(1));
      expect(original.readAsStringSync(), text);
    },
    skip: !Platform.isWindows,
  );

  test(
    'an uncached link disappears immediately while its cover is busy',
    () async {
      final book = _BusyLink(shelf.linkDir(original.path), linkedRecord());
      await shelf.addLinks([book]);
      book.save();
      try {
        await shelf.remove(book).timeout(const Duration(seconds: 1));
        expect(shelf.books, isEmpty);
        expect(original.readAsStringSync(), text);
        // The older link registry entry exists until a subsequent import. Its
        // separate removal marker must win over both that row and cached state.
        final index = File(p.join(shelf.root.path, 'links.json'));
        expect(jsonDecode(index.readAsStringSync()) as List, hasLength(1));
        expect(reopen().books, isEmpty);
      } finally {
        book.finished.complete();
      }

      final revived = Book(shelf.linkDir(original.path), linkedRecord());
      await shelf.addLinks([revived]);
      await revived.prepare();
      expect(reopen().books.single.path, original.path);
      expect(original.readAsStringSync(), text);
    },
  );

  test(
    'a surviving link can be removed even if the index has a broken row',
    () async {
      final index = File(p.join(shelf.root.path, 'links.json'))
        ..writeAsStringSync(jsonEncode([linkedRecord(), null]));
      final damaged = reopen();
      expect(damaged.failed, 1);
      final b = damaged.books.single;
      await damaged.remove(b);
      expect(damaged.books, isEmpty);
      expect(reopen().books, isEmpty);
      expect(jsonDecode(index.readAsStringSync()) as List, hasLength(2));
      expect(original.readAsStringSync(), text);
    },
  );

  test(
    'one removal batch persists every selected book that can be removed',
    () async {
      final first = (await shelf.add(
        'First.txt',
        Stream.value(utf8.encode('A distinct library copy')),
      ))!;
      final second = (await shelf.add(
        'Second.txt',
        Stream.value(utf8.encode('Another library copy')),
      ))!;
      final link = Book(shelf.linkDir(original.path), linkedRecord());
      expect(await shelf.addLinks([link]), 1);
      final unsafe = Book(temp.createTempSync('outside-shelf-'), {
        'name': 'Outside.txt',
        'series': 'Outside',
        'issue': '',
        'added': 0,
      });
      shelf.books.add(unsafe);
      final checked = {first, link, unsafe};

      final operation = shelf.removeBooks(checked);
      checked
        ..clear()
        ..add(second);

      expect(await operation, [unsafe]);
      expect(shelf.books, unorderedEquals([second, unsafe]));
      expect(reopen().books.single.name, 'Second.txt');
      expect(original.readAsStringSync(), text);
      expect(unsafe.dir.existsSync(), isTrue);
    },
  );

  test(
    'clearing all copies and links leaves the source files readable',
    () async {
      final copy = (await shelf.add(
        'Stored.txt',
        Stream.value(utf8.encode('A distinct library copy')),
      ))!;
      final linked = Book(shelf.linkDir(original.path), linkedRecord());
      expect(await shelf.addLinks([linked]), 1);
      await linked.prepare();

      expect(await shelf.removeBooks(shelf.books), isEmpty);
      expect(shelf.books, isEmpty);
      expect(reopen().books, isEmpty);
      await shelf.waitForRemovals();
      expect(copy.dir.existsSync(), isFalse);
      expect(linked.dir.existsSync(), isFalse);
      expect(original.readAsStringSync(), text);
    },
  );

  test(
    'if the removal record cannot be saved the book stays visible',
    () async {
      final book = (await shelf.add('Example.txt', original.openRead()))!;
      File(p.join(shelf.root.path, '.removed')).writeAsStringSync('blocked');
      await expectLater(shelf.remove(book), throwsA(isA<FormatException>()));
      expect(shelf.books.single, same(book));
      expect(reopen().books, hasLength(1));
      expect(File(book.path).existsSync(), isTrue);
    },
  );
}
