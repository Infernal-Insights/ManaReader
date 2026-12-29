import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/folder_dialog.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/private_access.dart';
import 'package:mana_reader/private_shelf.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;
import 'mac_access_stub.dart';

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, source;
  late Shelf library;
  late Manager manager;
  File book(String path) => File(p.join(source.path, p.fromUri(path)))
    ..createSync(recursive: true)
    ..writeAsStringSync('Test page for $path');
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-routing-');
    source = root.createTempSync('files-');
    library = Shelf(root.createTempSync('reader-'))..load();
    manager = Manager(library.root);
  });
  tearDown(() async {
    manager.dispose();
    await library.waitForRemovals();
    await library.retrySharingViolation(() => root.delete(recursive: true));
  });

  test(
    'private rules persist independently of scan stamps, scope and parent folders',
    () async {
      final first = book('Hidden/Nested/First.txt');
      final single = book('Hidden/Single.txt');
      final sibling = book('Hidden%20extra/Other.txt');
      final folder = single.parent.path;
      manager.roots.addAll([source.path, folder]);
      manager.downloadPath = folder;
      await manager.scan();
      expect(manager.files, hasLength(3));
      final stamp = manager.files.firstWhere((f) => f.path == first.path).stamp;
      manager.arrivals.add(stamp);
      manager.pending[stamp] = (series: 'First title', issue: '');
      manager.setPrivacy([single.path], private: true);
      manager.setPrivacy([folder], private: true, folder: true, watch: true);
      expect(manager.visibleRoots, [source.path]);
      expect(manager.visibleDownloadPath, isNull);
      expect(manager.arrivals, isEmpty);
      expect(manager.pendingAvailable, 0);
      expect(manager.pendingUnavailable, 0);
      expect(manager.unreviewed.single.path, sibling.path);
      expect(manager.privateFiles, hasLength(2));
      if (Platform.isWindows) {
        expect(manager.isPrivatePath(first.path.toUpperCase()), isTrue);
      }
      manager.dispose();
      single.writeAsStringSync('new edition');
      book('Hidden/Nested/Next.txt');
      manager = Manager(library.root);
      while (manager.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.privateFiles, hasLength(3));
      expect(manager.files.single.path, sibling.path);
      final late = book('Hidden/Download.txt');
      manager.registerDownload(late);
      expect(manager.privateFiles.first.path, late.path);
      expect(manager.files.single.path, sibling.path);
      manager.setPrivacy([folder], private: false, folder: true);
      expect(manager.privateFiles.single.path, single.path);
      expect(manager.pendingAvailable, 1);
      expect(manager.files, hasLength(4));
      expect(manager.visibleDownloadPath, folder);
    },
  );

  test('failure to write settings leaves watch and privacy rules intact', () {
    final input = book('Test.txt');
    manager.registerDownload(input);
    Directory('${manager.settings.path}.new').createSync();
    expect(
      () => manager.setPrivacy(
        [source.path],
        private: true,
        folder: true,
        watch: true,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(manager.roots, isEmpty);
    expect(manager.isPrivatePath(input.path), isFalse);
    expect(manager.files.single.path, input.path);
  });

  test(
    'marking a PC folder protects matching links and identical copies only',
    () async {
      final file = book('Link.txt');
      await importFolder(
        library,
        await scanFolder(source.path, library.libraryRoot),
        link: true,
        cancelled: () => false,
        progress: (_, _) {},
      );
      final other = book('Other.txt');
      await library.add('Renamed.txt', other.openRead());
      await library.add(
        'Another.txt',
        Stream.value(List<int>.filled(other.lengthSync(), 65)),
      );
      manager.setPrivacy(
        [source.path],
        private: true,
        folder: true,
        watch: true,
      );
      await manager.scan();
      expect(await protectLocalBooks(manager, library), 0);
      final fresh = Shelf(library.root)..load();
      expect(fresh.books.single.name, 'Another.txt');
      expect(
        fresh.loadPrivateLibrary().books.map((b) => b.name),
        unorderedEquals(['Link.txt', 'Renamed.txt']),
      );
      expect(file.existsSync(), isTrue);
      expect(other.existsSync(), isTrue);
    },
  );

  test(
    'unprepared or damaged private library refuses instead of importing publicly',
    () async {
      final input = book('Private.txt');
      final messages = <String>[];
      final receiver = Receiver(library, messages.add);
      addTearDown(receiver.stop);
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      Future<String> attempt() => sendBook(
        url,
        receiver.code,
        input,
        'Private.txt',
        null,
        private: true,
        transport: _Local().createHttpClient(null),
      );
      await expectLater(
        attempt(),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('set up Private library'),
          ),
        ),
      );
      await PrivateAccess(library.root).create('098713');
      File(
        p.join(library.root.path, '.private', 'access.json'),
      ).writeAsStringSync('{}');
      await expectLater(attempt(), throwsFormatException);
      expect(library.books, isEmpty);
      expect(messages.join(), isNot(contains('Private.txt')));
    },
  );

  test(
    'unconfirmed private destination never gets a filename, title or data',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final sent = <String>[];
      server.listen((r) async {
        sent.add(
          '${r.uri.path} ${r.headers.value("X-File")} ${r.headers.value("X-Series")} ${r.contentLength}',
        );
        await r.drain<void>();
        r.response.statusCode = 204;
        await r.response.close();
      });
      await expectLater(
        sendBook(
          Uri.parse('http://127.0.0.1:${server.port}'),
          '12345678',
          book('Private.txt'),
          'Private.txt',
          (series: 'Secret', issue: ''),
          private: true,
          transport: _Local().createHttpClient(null),
        ),
        throwsFormatException,
      );
      expect(sent, ['/private null null 0']);
    },
  );

  test(
    'a mixed Wi-Fi session routes automatically, masks private progress and protects previous downloads',
    () async {
      await PrivateAccess(library.root).create('098713');
      final input = book('Orchid.txt');
      final copy = book('Previously.txt');
      final existing = (await library.add('Existing.txt', copy.openRead()))!;
      existing.data.addAll({'stars': 4, 'index': 2, 'opened': 901});
      existing.save();
      final messages = <String>[];
      final receiver = Receiver(library, messages.add);
      addTearDown(receiver.stop);
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      Future<String> send(File f, bool marked) => sendBook(
        url,
        receiver.code,
        f,
        p.basename(f.path),
        marked ? (series: 'Secret', issue: '') : null,
        private: marked,
        preflight: true,
        transport: _Local().createHttpClient(null),
      );
      expect(await send(input, true), 'Added private book');
      expect(await send(book('Visible.txt'), false), startsWith('Added'));
      expect(await send(copy, true), 'Added private book');
      expect(await send(input, true), 'Already in library');
      expect(await send(copy, false), 'Already in library');
      for (final term in ['Orchid', 'Secret', 'Existing', 'Previously']) {
        expect(messages.join(), isNot(contains(term)));
      }
      expect(library.books.single.name, 'Visible.txt');
      final fresh = Shelf(library.root)..load();
      expect(fresh.books.single.name, 'Visible.txt');
      final hidden = fresh.loadPrivateLibrary();
      expect(hidden.books, hasLength(2));
      final old = hidden.books.singleWhere((b) => b.name == 'Existing.txt');
      expect(old.data['stars'], 4);
      expect(old.data['index'], 2);
      expect(
        hidden.books.singleWhere((b) => b.name == 'Orchid.txt').series,
        'Secret',
      );
    },
  );

  testWidgets(
    'public Reader folder preview excludes a protected source before linking',
    (t) async {
      stubMacAccess(t);
      book('Hidden/Orchid.txt');
      book('Public.txt');
      manager.setPrivacy(
        [p.join(source.path, 'Hidden')],
        private: true,
        folder: true,
      );
      final selection = await t.runAsync(
        () => scanFolder(source.path, library.libraryRoot),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FolderDialog(
              library,
              null,
              const {},
              selection: selection,
              isPrivateSource: manager.isPrivatePath,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Public.txt'), findsOneWidget);
      expect(find.textContaining('Orchid'), findsNothing);
    },
  );

  testWidgets(
    'locking a watched folder hides its path and all descendants in Mana Server',
    (t) async {
      stubMacAccess(t);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1220, 850);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final nested = book('Series/Orchid.txt');
      manager.roots.add(source.path);
      manager.registerDownload(nested);
      await t.runAsync(() => PrivateAccess(library.root).create('098713'));
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, library)));
      await t.pumpAndSettle();
      for (final target in [
        find.text('Connections'),
        find.text('Watched folders'),
        find.byTooltip('Make folder private'),
      ]) {
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }
      expect(
        find.textContaining('subfolders and future books'),
        findsOneWidget,
      );
      await t.enterText(find.byType(TextField).last, '098713');
      await t.tap(find.text('Mark private'));
      for (var i = 0; i < 250; i++) {
        await t.pump(const Duration(milliseconds: 32));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        if (!manager.busy &&
            manager.privateFiles.isNotEmpty &&
            manager.last != null) {
          break;
        }
      }
      await t.pumpAndSettle();
      expect(manager.privateFiles.single.path, nested.path);
      expect(manager.files, isEmpty);
      expect(find.textContaining(source.path), findsNothing);
      expect(find.byTooltip('Make folder private'), findsNothing);
      expect(find.text('Add private folder'), findsOneWidget);
      expect(find.textContaining('Orchid'), findsNothing);
    },
  );

  testWidgets(
    'Mana Server PIN gate, mixed batch and automatic lock keep private books out of Files',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1300, 900);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final orchid = book('Orchid.txt');
      manager.registerDownload(book('Public.txt'));
      manager.registerDownload(orchid);
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, library)));
      await t.pumpAndSettle();
      Future<void> tap(String text) async {
        await t.tap(find.text(text).first);
        await t.pumpAndSettle();
      }

      expect(find.textContaining('Orchid'), findsWidgets);
      await t.tap(find.byType(Checkbox).first);
      await t.pumpAndSettle();
      await tap('Make private');
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await t.enterText(fields.first, '098713');
      await t.enterText(fields.last, '098713');
      await t.tap(find.text('Set PIN and mark private'));
      for (var i = 0; i < 250 && manager.privateFiles.isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 32));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await t.pumpAndSettle();
      expect(manager.privateFiles.single.path, orchid.path);
      expect(find.textContaining('Orchid'), findsNothing);
      expect(find.text('1 selected'), findsNothing);
      await tap('Private library');
      expect(find.textContaining('Orchid'), findsNothing);
      await t.enterText(find.byType(TextField).last, '098713');
      await t.tap(find.text('Unlock'));
      for (var i = 0; i < 250; i++) {
        await t.pump(const Duration(milliseconds: 32));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        if (find.text('Include main books').evaluate().isNotEmpty) break;
      }
      await t.pumpAndSettle();
      expect(find.textContaining('Orchid'), findsWidgets);
      await tap('Include main books');
      await tap('Select shown');
      expect(find.text('1 private · 1 main'), findsOneWidget);
      await tap('Send to device');
      expect(find.text('Send 2 books over Wi-Fi'), findsOneWidget);
      expect(find.textContaining('1 going to'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pumpAndSettle();
      expect(find.textContaining('Orchid'), findsNothing);
      expect(find.text('Send 2 books over Wi-Fi'), findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
    },
  );
}
