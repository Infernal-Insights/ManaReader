import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/device_budget.dart';
import 'package:mana_reader/library_backup.dart';
import 'package:mana_reader/main.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Shelf shelf;
  const low = DeviceBudget(mode: PotatoMode.on);
  const standard = DeviceBudget(mode: PotatoMode.off);
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-stability-');
    shelf = Shelf(root.createTempSync('library'))..load();
    standard.activate();
  });
  tearDown(() async {
    const DeviceBudget().activate();
    await shelf.waitForRemovals();
    await shelf.retrySharingViolation(() => root.delete(recursive: true));
  });
  Future<Book> add(String name) async => (await shelf.add(
    '$name.txt',
    Stream.value(utf8.encode('Story $name.')),
  ))!;
  Future<List<int>> export() async =>
      (await MainLibraryBackup.plan(shelf)).write().expand((c) => c).toList();
  Stream<List<int>> pieces(List<int> bytes) async* {
    for (var i = 0; i < bytes.length; i += 11) {
      yield bytes.skip(i).take(11).toList();
    }
  }

  test('Potato Phone auto detection, override and restart', () async {
    expect(const DeviceBudget(memoryMiB: 2048).enabled, isTrue);
    expect(const DeviceBudget(memoryMiB: 4096, lowRam: true).enabled, isTrue);
    expect(const DeviceBudget(cores: 2).enabled, isTrue);
    expect(const DeviceBudget(free: 100 << 20).enabled, isTrue);
    expect(
      const DeviceBudget(memoryMiB: 8000, cores: 6, free: 15 << 30).enabled,
      isFalse,
    );
    expect(
      const DeviceBudget(memoryMiB: 1024, mode: PotatoMode.off).enabled,
      isFalse,
    );
    await low.save(root);
    expect((await DeviceBudget.read(root)).enabled, isTrue);
    expect(PaintingBinding.instance.imageCache.maximumSizeBytes, 6 << 20);
    await standard.save(root);
    expect((await DeviceBudget.read(root)).enabled, isFalse);
  });

  test(
    'real page decoder reduces decoded bytes without touching source or saved view',
    () async {
      final image = await createTestImage(width: 2100, height: 3150);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final bytes = png!.buffer.asUint8List();
      final zip = Archive()
        ..addFile(ArchiveFile.noCompress('page.png', bytes.length, bytes));
      final original = ZipEncoder().encode(zip);
      final b = (await shelf.add('A.cbz', Stream.value(original)))!;
      final normal = await b.page(0, 1800);
      low.activate();
      final reduced = await b.page(0, 1800);
      try {
        stdout.writeln(
          'RGBA normal ${normal.width} x ${normal.height} = ${normal.width * normal.height * 4} bytes, potato ${reduced.width} x ${reduced.height} = ${reduced.width * reduced.height * 4} bytes',
        );
        expect(reduced.width, 960);
        expect(reduced.width * reduced.height, lessThan(1501000));
        expect(
          reduced.width * reduced.height,
          lessThan(normal.width * normal.height / 2),
        );
        expect(await File(b.path).readAsBytes(), original);
      } finally {
        normal.dispose();
        reduced.dispose();
      }
    },
  );

  test(
    'main backup round trip skips duplicates, secrets and already private books',
    () async {
      final b = await add('Adventure');
      b.data.addAll({
        'stars': 5,
        'categories': ['Weekend'],
        'favorite': true,
        'bookmarks': [0],
        'opened': 2399,
      });
      b.saveTranslations({'0': 'At dawn'});
      final secret = await add('Secret');
      final hidden = shelf.loadPrivateLibrary();
      expect(await shelf.moveBooksTo(hidden, [secret]), isEmpty);
      final bytes = await export();
      final text = utf8.decode(bytes, allowMalformed: true);
      expect(text, isNot(contains('Secret')));
      expect(text, isNot(contains(root.path)));
      await expectLater(MainLibraryBackup.plan(hidden), throwsFormatException);
      final dest = Shelf(root.createTempSync())..load();
      expect((await restoreMainLibrary(dest, pieces(bytes))).added, 1);
      final opened = await Shelf.open(dest.root);
      final copy = opened.books.single;
      expect(copy.translationAt(0), 'At dawn');
      expect(copy.data['bookmarks'], [0]);
      expect(copy.stars, 5);
      expect(copy.data['categories'], ['Weekend']);
      copy.data['stars'] = 2;
      copy.save();
      expect((await restoreMainLibrary(opened, pieces(bytes))).skipped, 1);
      expect(copy.stars, 2);
      expect((await Shelf.open(shelf.root)).books.single.name, 'Adventure.txt');
    },
  );

  test(
    'backup interruption, corruption, retry and low-space handling are per book',
    () async {
      await add('A');
      await add('B');
      final data = await export();
      final target = Shelf(root.createTempSync())..load();
      await expectLater(
        restoreMainLibrary(target, pieces(data), capacity: (_) async => 12),
        throwsFormatException,
      );
      expect(target.books, isEmpty);
      await expectLater(
        restoreMainLibrary(target, pieces(data), cancel: () => true),
        throwsA(isA<BackupStopped>()),
      );
      final damaged = List<int>.of(data)..last ^= 1;
      await expectLater(
        restoreMainLibrary(target, pieces(damaged)),
        throwsFormatException,
      );
      expect(target.books, hasLength(1));
      await expectLater(
        restoreMainLibrary(target, pieces(data.sublist(0, data.length - 10))),
        throwsFormatException,
      );
      expect(target.books, hasLength(1));
      expect(
        target.root.listSync().any(
          (e) => p.basename(e.path).startsWith('incoming-'),
        ),
        isFalse,
      );
      expect(await restoreMainLibrary(target, pieces(data)), (
        added: 1,
        skipped: 1,
      ));
    },
  );

  test(
    'zip checksum failure, truncated input and interrupted writes leave no partial book',
    () async {
      final original = File('assets/storybook.png').readAsBytesSync();
      final zip = Archive()
        ..addFile(
          ArchiveFile.noCompress('page.png', original.length, original),
        );
      final bad = ZipEncoder().encode(zip);
      bad[400] ^= 1;
      await expectLater(
        shelf.add('broken.cbz', Stream.value(bad)),
        throwsFormatException,
      );
      await expectLater(
        shelf.add('short.zip', Stream.value(bad.sublist(0, 1500))),
        throwsFormatException,
      );
      Stream<List<int>> disconnected() async* {
        yield [4, 5];
        throw const FileSystemException('Media removed');
      }

      await expectLater(
        shelf.add('lost.txt', disconnected()),
        throwsA(isA<FileSystemException>()),
      );
      expect(shelf.root.listSync(), isEmpty);
      expect((await add('Recovered')).indexed, isTrue);
    },
  );

  test(
    'malformed item in links index does not hide remaining titles',
    () async {
      final path = p.join(root.path, 'Ready.cbz');
      File(p.join(shelf.root.path, 'links.json')).writeAsStringSync(
        jsonEncode([
          null,
          {
            'name': 'Ready.cbz',
            'linkedPath': path,
            'added': 1,
            'series': 'Ready',
            'issue': '',
          },
        ]),
      );
      final read = await Shelf.open(shelf.root);
      expect(read.failed, 1);
      expect(read.books.single.title, 'Ready');
    },
  );

  test(
    'restart removes only stale marked partial copies and preserves saved files',
    () async {
      Directory partial({
        bool stale = true,
        bool mark = true,
        bool extra = false,
      }) {
        final dir = shelf.root.createTempSync('incoming-');
        for (final filename in [
          'source',
          if (mark) '.mana-incoming-v1',
          if (extra) 'unrelated.txt',
        ]) {
          final file = File(p.join(dir.path, filename))..createSync();
          if (stale) {
            file.setLastModifiedSync(
              DateTime.now().subtract(const Duration(days: 2)),
            );
          }
        }
        return dir;
      }

      final stale = partial();
      final others = [
        partial(stale: false),
        partial(mark: false),
        partial(extra: true),
      ];
      final b = await add('Kept');
      final loaded = await Shelf.open(shelf.root);
      expect(loaded.books.single.title, b.title);
      expect(stale.existsSync(), isFalse);
      for (final d in others) {
        expect(d.existsSync(), isTrue);
      }
    },
  );

  test(
    'cancel stops a file before publication and retry imports exactly once',
    () async {
      final source = mangaSource();
      final name = p.basename(source.path);
      final scan = FolderScan([
        (
          name: name,
          path: source.path,
          relative: name,
          labels: null,
          size: source.lengthSync(),
        ),
      ], []);
      var stop = false;
      final cancelled = await importFolder(
        shelf,
        scan,
        link: false,
        cancelled: () => stop,
        progress: (_, _) {},
        copyProgress: (_) => stop = true,
      );
      expect(cancelled.stopped, isTrue);
      expect(shelf.books, isEmpty);
      expect(shelf.root.listSync(), isEmpty);
      for (final n in [1, 0]) {
        final retry = await importFolder(
          shelf,
          scan,
          link: false,
          cancelled: () => false,
          progress: (_, _) {},
        );
        expect(retry.added, n);
      }
      expect(shelf.books.single.count, greaterThan(1));
    },
    skip: skipWithoutManga,
  );

  test(
    'a linked source is backed up portably, keeps its chosen cover and obeys private folder rules',
    () async {
      final dir = root.createTempSync('external');
      final original = mangaSource();
      final file = original.copySync(
        p.join(dir.path, p.basename(original.path)),
      );
      final scan = await scanFolder(dir.path, shelf.root);
      final r = await importFolder(
        shelf,
        scan,
        link: true,
        cancelled: () => false,
        progress: (_, _) {},
      );
      expect(r.added, 1);
      final b = shelf.books.single;
      await b.prepare();
      await b.setCover(1);
      final backup = await export();
      expect(
        (await MainLibraryBackup.plan(
          shelf,
          privatePath: (path) => path == file.path,
        )).files,
        isEmpty,
      );
      expect(
        (await restoreMainLibrary(shelf, Stream.value(backup))).skipped,
        1,
      );
      final fresh = Shelf(root.createTempSync('new'))..load();
      final result = await restoreMainLibrary(fresh, Stream.value(backup));
      expect(result.added, 1);
      expect(fresh.books.single.linked, isFalse);
      expect(fresh.books.single.data['chosenCover'], 1);
      expect(
        fresh.books.single.cover.readAsBytesSync(),
        b.cover.readAsBytesSync(),
      );
      expect(
        File(fresh.books.single.path).readAsBytesSync(),
        file.readAsBytesSync(),
      );
    },
    skip: skipWithoutManga,
  );

  test(
    'private titles stay out of recents, favorites, category lists and backup after restart',
    () async {
      final hidden = await add('HiddenTest');
      hidden.data.addAll({
        'categories': ['For me'],
        'favorite': true,
        'opened': 500,
        'stars': 5,
        'bookmarks': [0],
      });
      hidden.save();
      await add('Public');
      final vault = shelf.loadPrivateLibrary();
      expect(await shelf.moveBooksTo(vault, [hidden]), isEmpty);
      final visible = await Shelf.open(shelf.root);
      expect(visible.books.single.name, 'Public.txt');
      expect(
        visible.books.where(
          (b) => b.touched > 0 || b.data['favorite'] == true || b.stars > 0,
        ),
        isEmpty,
      );
      expect(visible.loadPrivateLibrary().books.single.data['categories'], [
        'For me',
      ]);
      final bytes = await (await MainLibraryBackup.plan(
        visible,
      )).write().expand((v) => v).toList();
      expect(
        utf8.decode(bytes, allowMalformed: true),
        isNot(contains('For me')),
      );
    },
  );
  testWidgets('performance and backup controls are reachable from settings', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(home: Library(shelf)));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('More tools'));
    await tap(find.text('Library settings'));
    await tap(find.text('Potato Phone mode'));
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await t.pumpAndSettle();
    await tap(find.text('On'));
    await tap(find.text('Apply'));
    for (var i = 0; i < 24 && !DeviceBudget.potato; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pumpAndSettle();
    }
    expect(DeviceBudget.potato, true);
    await tap(find.byTooltip('More tools'));
    await tap(find.text('Library settings'));
    await tap(find.text('Back up & restore'));
    expect(find.text('Restore from file'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  if (const bool.fromEnvironment('MANA_STRESS')) {
    for (final n in [10000, 50000]) {
      testWidgets(
        'load, group and search $n linked records',
        (t) async {
          final result = await t.runAsync(() async {
            final list = List.generate(
              n,
              (i) => {
                'name': 'Library $i.cbz',
                'linkedPath': p.join(root.path, 'Book$i.cbz'),
                'series': 'Shelf ${i ~/ 5}',
                'issue': 'Vol. ${i % 5 + 1}',
                'added': n - i,
              },
            );
            File(
              p.join(shelf.root.path, 'links.json'),
            ).writeAsStringSync(jsonEncode(list));
            final timer = Stopwatch()..start();
            final active = await Shelf.open(shelf.root);
            stdout.writeln(
              'Cold $n linked records in ${timer.elapsedMilliseconds}ms',
            );
            return active;
          });
          final active = result!;
          expect(active.books, hasLength(n));
          final timer = Stopwatch()..start();
          await t.pumpWidget(MaterialApp(home: Library(active)));
          await t.pump();
          stdout.writeln(
            'First grouped build $n in ${timer.elapsedMilliseconds}ms',
          );
          expect(find.text('Shelf 0'), findsWidgets);
          timer.reset();
          await t.enterText(
            find.byType(EditableText).first,
            'Library ${n - 1}.cbz',
          );
          await t.pump(const Duration(milliseconds: 350));
          await t.pump();
          stdout.writeln('Search $n in ${timer.elapsedMilliseconds}ms');
          expect(find.textContaining('Shelf ${(n - 1) ~/ 5}'), findsWidgets);
          await t.pumpWidget(const SizedBox.shrink());
          await t.pump(const Duration(seconds: 1));
        },
        timeout: const Timeout(Duration(minutes: 4)),
      );
    }
  }
}
