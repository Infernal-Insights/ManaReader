import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/categories.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/private_access.dart';
import 'package:mana_reader/reader.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Shelf library;
  late PrivateAccess access;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-private-');
    library = Shelf(root.createTempSync('library-'))..load();
    access = PrivateAccess(library.root);
  });
  tearDown(() async {
    await library.waitForRemovals();
    await library.retrySharingViolation(() => root.delete(recursive: true));
  });
  Future<Book> add(String name, String data) async =>
      (await library.add('$name.txt', Stream.value(utf8.encode(data))))!;

  test(
    'PIN setup, wrong PIN, change and missing verifier fail closed',
    () async {
      expect(access.configured, isFalse);
      expect(PrivateAccess.valid('12345'), isFalse);
      await access.create('076341');
      expect(access.configured, isTrue);
      expect(await PrivateAccess(library.root).check('111111'), isFalse);
      expect(await access.check('076341'), isTrue);
      await expectLater(access.create('123456'), throwsStateError);
      await access.change('076341', '121212');
      expect(await access.check('076341'), isFalse);
      expect(await access.check('121212'), isTrue);
      library.loadPrivateLibrary();
      final file = File(p.join(library.root.path, '.private', 'access.json'));
      expect(file.readAsStringSync(), isNot(contains('121212')));
      file.deleteSync();
      expect(access.configured, isTrue);
      await expectLater(access.create('123456'), throwsStateError);
      await expectLater(
        access.check('121212'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('repeated PIN failures impose a delay across restarts', () async {
    await access.create('076341');
    for (var i = 0; i < 4; i++) {
      expect(await access.check('111111'), isFalse);
    }
    await expectLater(access.check('111111'), throwsA(isA<PinDelay>()));
    await expectLater(
      PrivateAccess(library.root).check('076341'),
      throwsA(isA<PinDelay>()),
    );
  });

  test(
    'private copies retain history, covers and labels across reload, clear and restore',
    () async {
      final a = await add('First', 'One');
      final b = await add('Hidden', 'Reading words. ' * 180);
      final c = await add('Other', 'Three');
      a.data.addAll({'series': 'A story', 'issue': 'Vol. 1'});
      a.save();
      b.data.addAll({
        'series': 'A story',
        'issue': 'Vol. 2',
        'opened': 10,
        'index': 1,
        'stars': 4,
        'genres': ['Secret'],
      });
      b.save();
      final cover = b.cover.readAsBytesSync();
      final hidden = library.loadPrivateLibrary();
      expect(await library.moveBooksTo(hidden, [b, c]), isEmpty);
      expect(library.books, [a]);
      expect(library.labels(BookLabelKind.genre), isEmpty);
      expect(nextInSeries(a, library.books), isNull);
      expect(b.dir.existsSync(), isFalse);
      expect(
        await library.add('Again.txt', Stream.value(utf8.encode('Three'))),
        isNull,
      );
      final fresh = Shelf(library.root)..load();
      expect(fresh.books.single.issue, 'Vol. 1');
      expect(await fresh.removeBooks(fresh.books), isEmpty);
      await fresh.waitForRemovals();
      final locked = fresh.loadPrivateLibrary();
      expect(locked.books.length, 2);
      final saved = locked.books.singleWhere((b) => b.stars == 4);
      expect(saved.index, 1);
      expect(saved.cover.readAsBytesSync(), orderedEquals(cover));
      expect(saved.status, 'Reading');
      expect(saved.labels(BookLabelKind.genre), ['Secret']);
      expect(await locked.moveBooksTo(fresh, [saved]), isEmpty);
      expect((Shelf(fresh.root)..load()).books.single.stars, 4);
      expect(fresh.loadPrivateLibrary().books.single.name, 'Other.txt');
    },
  );

  test(
    'linked and directly imported private books stay out of public rescans',
    () async {
      final sources = root.createTempSync('source-');
      final file = File(p.join(sources.path, 'Secret.txt'))
        ..writeAsStringSync('Test words');
      Future<ImportReport> scan(Shelf shelf) async => importFolder(
        shelf,
        await scanFolder(sources.path, shelf.libraryRoot),
        link: true,
        cancelled: () => false,
        progress: (_, _) {},
      );
      await scan(library);
      final hidden = library.loadPrivateLibrary();
      expect(await library.moveBooksTo(hidden, library.books), isEmpty);
      expect(
        File(p.join(library.root.path, 'links.json')).readAsStringSync(),
        isNot(contains('Secret')),
      );
      File(
        p.join(sources.path, 'More.txt'),
      ).writeAsStringSync('Another original');
      expect((await scan(hidden)).added, 1);
      expect((await scan(library)).duplicates, 2);
      final fresh = Shelf(library.root)..load();
      expect(fresh.books, isEmpty);
      final secret = fresh.loadPrivateLibrary();
      expect(secret.books.length, 2);
      final first = secret.books.singleWhere((b) => b.name == 'Secret.txt');
      await first.openLink();
      expect(first.textAt(0), 'Test words');
      expect(await secret.moveBooksTo(fresh, [first]), isEmpty);
      expect((Shelf(fresh.root)..load()).books.single.path, file.path);
      expect(file.readAsStringSync(), 'Test words');
      expect(fresh.loadPrivateLibrary().books.single.name, 'More.txt');
    },
  );

  test('a failed index update rolls back the move', () async {
    final src = File(p.join(root.path, 'Keep.txt'))..writeAsStringSync('Test');
    final b = Book(library.linkDir(src.path), {
      'linkedPath': src.path,
      'name': 'Keep.txt',
      'added': 1,
      'series': 'Keep',
      'issue': '',
    });
    await library.addLinks([b]);
    Directory(p.join(library.root.path, 'links.json.new')).createSync();
    final hidden = library.loadPrivateLibrary();
    expect(await library.moveBooksTo(hidden, [b]), [b]);
    expect(library.books.single, b);
    expect(hidden.books, isEmpty);
    expect((Shelf(library.root)..load()).books.single.name, b.name);
    expect(src.readAsStringSync(), 'Test');
  });

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  test('private receiver stores books only on its own shelf', () async {
    final hidden = library.loadPrivateLibrary();
    final receiver = Receiver(hidden, (_) {});
    addTearDown(receiver.stop);
    final target = Uri.parse(
      await receiver.start(InternetAddress.loopbackIPv4),
    );
    final input = File(p.join(root.path, 'Only here.txt'))
      ..writeAsStringSync('Local test book');
    final reply = await sendBook(
      target,
      receiver.code,
      input,
      'Only here.txt',
      null,
      transport: _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
    );
    expect(reply, startsWith('Added'));
    final reload = Shelf(library.root)..load();
    expect(reload.books, isEmpty);
    expect(reload.loadPrivateLibrary().books.single.name, 'Only here.txt');
  });

  Future<void> submit(WidgetTester t, String action) async {
    await t.tap(find.text(action));
    // The PIN verifier, file handles and directory renames complete outside
    // Flutter's fake clock. Let them run before settling any animation.
    for (var i = 0; i < 250; i++) {
      await t.pump(const Duration(milliseconds: 32));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (i > 4 && find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await t.pumpAndSettle();
  }

  Future<void> start(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1050, 800);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(ManaReader(library));
    await t.pumpAndSettle();
  }

  Future<void> openPrivate(WidgetTester t) async {
    await tap(t, find.byTooltip('Library settings'));
    await tap(t, find.text('Private library'));
  }

  Finder pin(int index) =>
      find.byWidgetPredicate((w) => w is TextField && w.obscureText).at(index);

  testWidgets('series and multi-select moves are scoped on a narrow screen', (
    t,
  ) async {
    await t.runAsync(() async {
      await access.create('234567');
      for (final i in [3, 4, 1, 2]) {
        final book = await add('Book $i', 'Page $i');
        book.data.addAll({
          'series': i <= 2 ? 'Pair' : 'Novel $i',
          'issue': i <= 2 ? 'Vol. $i' : '',
        });
        book.save();
        await book.cover.delete();
      }
    });
    await start(t);
    t.view.physicalSize = const Size(360, 720);
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Series options'));
    await tap(t, find.text('Move to private library'));
    await t.enterText(pin(0), '234567');
    await submit(t, 'Move');
    expect(library.books.length, 2);
    expect(find.text('Pair'), findsNothing);
    // The move confirmation temporarily covers the lower book on small screens.
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap(t, find.text('Select'));
    for (final b in library.books) {
      await tap(t, find.text(b.title));
    }
    expect(find.text('2 selected'), findsOneWidget);
    await tap(t, find.byTooltip('Move to private library'));
    await t.enterText(pin(0), '234567');
    await submit(t, 'Move');
    expect(library.books, isEmpty);
    expect(library.loadPrivateLibrary().books, hasLength(4));
    await tap(t, find.byTooltip('More tools'));
    await tap(t, find.text('Library settings'));
    await tap(t, find.text('Private library'));
    await t.enterText(pin(0), '234567');
    await submit(t, 'Unlock');
    await t.scrollUntilVisible(
      find.text('Pair'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Pair'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Pair'), findsNothing);
    expect(find.text('Mana Reader'), findsWidgets);
  });

  testWidgets(
    'hide, authenticate, lock over a private dialog and return to main',
    (t) async {
      // Flutter's fake clock can leave Windows image file handles open.
      // Cover preservation is verified in the storage test above.
      await t.runAsync(() async {
        final book = await add('Orchid', 'A secret chapter');
        await book.cover.delete();
      });
      await start(t);
      await tap(t, find.byTooltip('Book details'));
      await tap(t, find.text('Move to private library'));
      await t.enterText(pin(0), '012345');
      await t.enterText(pin(1), '123456');
      await tap(t, find.text('Set PIN and move'));
      expect(find.textContaining('don’t match'), findsOneWidget);
      await t.enterText(pin(1), '012345');
      await submit(t, 'Set PIN and move');
      expect(library.books, isEmpty);
      expect(find.textContaining('Orchid'), findsNothing);
      await openPrivate(t);
      await t.enterText(pin(0), '123456');
      await submit(t, 'Unlock');
      expect(find.textContaining('Incorrect PIN'), findsOneWidget);
      expect(find.textContaining('Orchid'), findsNothing);
      await t.enterText(pin(0), '012345');
      await submit(t, 'Unlock');
      expect(find.textContaining('Orchid'), findsWidgets);
      await tap(t, find.byTooltip('Book details'));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('Book details'), findsNothing);
      expect(find.textContaining('Orchid'), findsNothing);
      await t.enterText(pin(0), '012345');
      await submit(t, 'Unlock');
      expect(find.text('Book details'), findsOneWidget);
      await tap(t, find.text('Move to main library'));
      await submit(t, 'Move');
      await tap(t, find.byTooltip('Lock and return to main library'));
      expect(library.books.single.name, 'Orchid.txt');
      expect(find.textContaining('Orchid'), findsWidgets);
    },
  );

  testWidgets(
    'direct private import, close a locked reader without exposing its page',
    (t) async {
      await t.runAsync(() async {
        await access.create('876543');
        final shelf = library.loadPrivateLibrary();
        await shelf.add(
          'Journal.txt',
          Stream.value(utf8.encode('Private text inside')),
        );
        await shelf.books.single.cover.delete();
      });
      await start(t);
      await openPrivate(t);
      await t.enterText(pin(0), '876543');
      await submit(t, 'Unlock');
      await tap(t, find.text('Journal'));
      expect(find.text('Private text inside'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('Private text inside'), findsNothing);
      await tap(t, find.text('Cancel'));
      expect(find.textContaining('Journal'), findsNothing);
      expect(find.text('Private text inside'), findsNothing);
      expect(find.text('Mana Reader'), findsWidgets);
    },
  );
}
