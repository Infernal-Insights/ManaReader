import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/library_duplicates.dart';
import 'package:mana_reader/main.dart' show Library;
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Duplicate imports', () {
    late Directory temp, folder;
    late File original, renamed, packed, variant;
    late Shelf shelf;
    late Manager manager;
    late Digest before;
    Future<ImportReport> add(Iterable<File> files, {bool link = true}) =>
        importFolder(
          shelf,
          FolderScan([
            for (final f in files)
              (
                name: p.basename(f.path),
                relative: p.relative(f.path, from: folder.path),
                size: f.lengthSync(),
                path: f.path,
                labels: null,
              ),
          ], []),
          link: link,
          cancelled: () => false,
          progress: (_, _) {},
        );
    void repack(File dest, {bool reverse = false}) {
      final pages = scan(original.path).pages;
      final zip = ZipFileEncoder()..create(dest.path);
      for (final e in (reverse ? pages.reversed : pages).indexed) {
        zip.addArchiveFile(
          ArchiveFile.bytes(
            'nested/${e.$1}${p.extension(e.$2)}',
            extract(original.path, e.$2),
          ),
        );
      }
      zip.closeSync();
    }

    Book linked(File file) {
      final name = p.basename(file.path);
      final labels = identify(name);
      return Book(shelf.linkDir(file.path), {
        'linkedPath': file.path,
        'name': name,
        'added': 1,
        'series': labels.series,
        'issue': labels.issue,
      });
    }

    setUpAll(() async {
      final source = mangaSource();
      before = await sha256.bind(source.openRead()).first;
      temp = Directory.systemTemp.createTempSync('mana-duplicate-books-');
      folder = temp.createTempSync('source-');
      original = source.copySync(p.join(folder.path, p.basename(source.path)));
      File nested(String sub, String extension) {
        final dir = Directory(p.join(folder.path, sub, 'nested'))
          ..createSync(recursive: true);
        return File(
          p.join(dir.path, p.setExtension(p.basename(source.path), extension)),
        );
      }

      renamed = original.copySync(nested('second', '.ZIP').path);
      packed = nested('repack', '.zip');
      repack(packed);
      variant = nested('variant', '.cbz');
      repack(variant, reverse: true);
    });
    setUp(() {
      shelf = Shelf(temp.createTempSync('library-'));
      manager = Manager(shelf.root, reader: shelf);
    });
    tearDown(() async {
      manager.dispose();
      await shelf.waitForRemovals();
    });
    tearDownAll(() async {
      expect(await sha256.bind(mangaSource().openRead()).first, before);
      temp.deleteSync(recursive: true);
    });
    test(
      'recursive scan skips renamed ZIP and archive with new filenames, retains a different page order',
      () async {
        final scan = await scanFolder(folder.path, shelf.root);
        expect(scan.files, hasLength(4));
        final r = await importFolder(
          shelf,
          scan,
          link: true,
          cancelled: () => false,
          progress: (_, _) {},
        );
        expect(r.errors, isEmpty);
        expect(r.added, 2);
        expect(r.duplicates, 2);
        expect(shelf.books, hasLength(2));
        expect(shelf.books.any((b) => b.path == variant.path), isTrue);
        shelf = await Shelf.open(shelf.root);
        final again = await add([renamed, packed, original, variant]);
        expect(again.duplicates, 4);
        expect(again.added, 0);
        expect(shelf.books, hasLength(2));
        final group = (await reviewLibrary(shelf.books)).single;
        expect(group.verified, isFalse);
      },
    );
    test(
      'mixed link and copied imports preserve the existing progress in either order',
      () async {
        expect((await add([original])).added, 1);
        final existing = shelf.books.single;
        existing.data
          ..['stars'] = 5
          ..['index'] = 1;
        existing.save();
        expect((await add([renamed, packed], link: false)).duplicates, 2);
        expect(shelf.books.single.stars, 5);
        expect(shelf.books.single.index, 1);
        await shelf.remove(existing);
        await shelf.waitForRemovals();
        expect((await add([packed], link: false)).added, 1);
        expect((await add([original, renamed])).duplicates, 2);
        expect(shelf.books.single.linked, isFalse);
        expect((await add([original], link: false)).duplicates, 1);
        expect((await add([variant], link: false)).added, 1);
        expect(shelf.books, hasLength(2));
      },
    );
    test(
      'concurrent imports share one winner, removal permits re-link and edits invalidate the cache',
      () async {
        final r = await Future.wait([
          add([original]),
          add([renamed]),
          add([packed]),
        ]);
        expect(r.map((x) => x.added).reduce((a, b) => a + b), 1);
        expect(shelf.books, hasLength(1));
        await shelf.remove(shelf.books.single);
        await shelf.waitForRemovals();
        await add([original]);
        final changed = renamed.copySync(
          p.join(temp.path, p.basename(renamed.path)),
        );
        expect((await add([changed])).duplicates, 1);
        variant.copySync(changed.path);
        expect((await add([changed])).added, 1);
      },
    );
    test(
      'existing links are identified after restart, safe cleanup rechecks the keeper and leaves the original intact',
      () async {
        final links = [linked(original), linked(packed), linked(renamed)];
        links.last.data['stars'] = 5;
        links.last.save();
        File(
          p.join(shelf.root.path, 'links.json'),
        ).writeAsStringSync(jsonEncode([for (final b in links) b.data]));
        shelf = await Shelf.open(shelf.root);
        final groups = await reviewLibrary(shelf.books);
        expect(groups.single.verified, isTrue);
        expect(groups.single.books.first.stars, 5);
        final removal = DuplicateRemoval(
          groups.single.books.skip(1).toList(),
          groups,
        );
        expect(await removal.stillSafe(shelf), isTrue);
        expect(
          await DuplicateRemoval(shelf.books, groups).stillSafe(shelf),
          isFalse,
        );
        final keep = groups.single.books.first;
        final old = keep.path;
        keep.data['linkedPath'] = variant.path;
        expect(await removal.stillSafe(shelf), isFalse);
        keep.data['linkedPath'] = old;
        expect(await shelf.removeBooks(removal.books), isEmpty);
        await shelf.waitForRemovals();
        expect((await Shelf.open(shelf.root)).books.single.stars, 5);
        for (final f in [original, renamed, packed]) {
          expect(f.existsSync(), isTrue);
        }
      },
    );
    test(
      'watched folders and paired browsing collapse only verified copies and acknowledge a queued repack',
      () async {
        manager.roots.add(folder.path);
        await manager.scan();
        expect(manager.files, hasLength(4));
        expect(manager.repeated, hasLength(2));
        expect(
          manager.repeated.values.every((f) => f.path == original.path),
          isTrue,
        );
        final tablet = Shelf(temp.createTempSync('tablet-'));
        final existing = (await tablet.add(
          p.basename(original.path),
          original.openRead(),
        ))!;
        existing.data
          ..['index'] = 1
          ..['stars'] = 4;
        existing.save();
        final host = ShelfHost(
          shelf,
          manager,
          network: false,
          port: 0,
          identity: WifiIdentity.temporary(),
        );
        final link = ReaderLink(
          tablet,
          network: false,
          identity: WifiIdentity.temporary(),
          overrides: _Local(),
        );
        try {
          await host.start();
          await link.start();
          await host.allowPairing();
          final pair = link.pair('127.0.0.1:${host.boundPort}');
          for (var i = 0; i < 250 && host.pending == null && link.busy; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          host.approve(host.pending!, library: false, folders: [folder.path]);
          await pair;
          await link.confirmPair();
          link.option('automatic', false);
          expect(link.catalog, hasLength(2), reason: link.status);
          final id = link.identity!.pin;
          host.share(id, false, []);
          host.queueBooks(id, [
            manager.files.singleWhere((f) => f.path == packed.path),
          ]);
          await link.sync(manual: true);
          expect(host.pendingCount(id), 0, reason: link.status);
          expect(tablet.books.single, existing);
          await link.sync(manual: true);
          expect(tablet.books.single.index, 1);
          expect(tablet.books.single.stars, 4);
          manager.setPrivacy([original.path], private: true);
          expect(manager.repeated, isEmpty);
          await manager.scan();
          expect(manager.repeated, hasLength(1));
          expect(manager.repeated.values.single.path, isNot(original.path));
        } finally {
          link.dispose();
          host.dispose();
        }
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
    testWidgets('small screen duplicate review protects the rated copy', (
      tester,
    ) async {
      final kept = linked(renamed)..data['stars'] = 4;
      shelf.books.addAll([kept, linked(original)]);
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: LibraryDuplicates(shelf)));
      await tester.runAsync(() async {
        for (
          int i = 0;
          i < 250 && find.text('Identical files').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Identical files'), findsOneWidget);
      await tester.tap(find.textContaining('Select unused extra links'));
      await tester.pumpAndSettle();
      expect(find.text('Review removal (1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
    testWidgets(
      'existing library settings reach verified extras and cancellation keeps all links',
      (tester) async {
        final a = linked(original)..data['stars'] = 5;
        shelf.books.addAll([a, linked(renamed)]);
        await tester.binding.setSurfaceSize(const Size(1150, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(MaterialApp(home: Library(shelf)));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Library settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Find duplicates'));
        await tester.pump();
        await tester.runAsync(() async {
          for (
            var i = 0;
            i < 220 && find.text('Identical files').evaluate().isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump(const Duration(milliseconds: 40));
          }
        });
        await tester.pumpAndSettle();
        expect(find.text('Identical files'), findsOneWidget);
        await tester.tap(find.byType(Checkbox).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Review removal (1)'));
        await tester.pumpAndSettle();
        expect(find.text('Remove from library?'), findsOneWidget);
        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();
        expect(shelf.books, hasLength(2));
        expect(shelf.books.first.stars, 5);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
    if (const bool.fromEnvironment('MANA_CHECK_INDEX')) {
      test('real library indexing cost', () async {
        manager.roots.add(const String.fromEnvironment('MANA_TEST_ROOT'));
        for (int i = 0; i < 2; i++) {
          final t = Stopwatch()..start();
          await manager.scan();
          expect(manager.files, isNotEmpty);
          debugPrint(
            '${manager.files.length} source files · ${manager.repeated.length} extra · ${t.elapsedMilliseconds}ms',
          );
        }
      }, timeout: const Timeout(Duration(minutes: 4)));
    }
  }, skip: skipWithoutManga);
}
