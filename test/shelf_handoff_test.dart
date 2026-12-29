import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/shelf_approval.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Loopback extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, source;
  late Manager manager;
  late Shelf reader;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-handoff-');
    source = root.createTempSync('books-');
    manager = Manager(root.createTempSync('index-'));
    reader = Shelf(root.createTempSync('reader-'));
  });
  tearDown(() async {
    manager.dispose();
    await reader.retrySharingViolation(() => root.delete(recursive: true));
  });

  test(
    'offline drive retains reviews across restart, but replacements start fresh',
    () async {
      final book = File(p.join(source.path, 'Blue River Ch.1-4.cbz'))
        ..writeAsStringSync('one');
      manager.roots.add(source.path);
      await manager.scan();
      final f = manager.files.single;
      manager.applyReply([
        f,
      ], '[{"id":0,"series":"Blue River","issue":"Ch. 1–4"}]');
      expect(manager.pendingAvailable, 1);
      expect(manager.reviewReason(f), contains('Filename rules'));
      final offline = source.renameSync('${source.path}-offline');
      await manager.scan();
      expect(manager.pendingAvailable, 0);
      expect(manager.pendingUnavailable, 1);
      manager.save();
      final next = Manager(manager.root);
      addTearDown(next.dispose);
      while (next.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(next.pendingUnavailable, 1);
      offline.renameSync(source.path);
      await next.scan();
      expect(next.pendingAvailable, 1);
      expect(
        next.reviewReason(next.files.single),
        contains('Full issue range'),
      );
      expect(next.uncheckedCount, 0);
      book.writeAsStringSync('new edition');
      await next.scan();
      expect(next.pending, isEmpty);
      expect(next.uncheckedCount, 1);
    },
  );

  test(
    'a download outside watched folders keeps its review across a disconnected startup',
    () async {
      final file = File(p.join(source.path, 'Blue River Ch.1-4.cbz'))
        ..writeAsStringSync('one');
      CompletedDownloads connect() => CompletedDownloads(
        9090,
        '',
        '',
        '',
        client: MockClient(
          (request) async => http.Response(
            jsonEncode([
              if (request.url.path.endsWith('info'))
                {'save_path': source.path, 'progress': 1, 'hash': 'test'}
              else
                {
                  'name': p.basename(file.path),
                  'size': file.lengthSync(),
                  'progress': 1,
                  'priority': 1,
                },
            ]),
            200,
          ),
        ),
      );
      manager.roots.add(root.createTempSync('watched-').path);
      manager.downloads = connect();
      await manager.scan();
      final downloaded = manager.files.single;
      manager.applyReply([
        downloaded,
      ], '[{"id":0,"series":"Blue River","issue":"Ch. 1–4"}]');
      expect(manager.pendingAvailable, 1);
      manager.disconnect();
      final restored = Manager(manager.root);
      addTearDown(restored.dispose);
      while (restored.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      restored.save();
      expect(restored.pendingUnavailable, 1);
      restored.downloads = connect();
      await restored.scan();
      expect(restored.pendingAvailable, 1);
      file.writeAsStringSync('replaced');
      await restored.scan();
      expect(restored.pending, isEmpty);
      expect(restored.uncheckedCount, 1);
    },
  );

  test(
    'send ten volumes, reopen offline and read back every label and file',
    () async {
      final receiver = Receiver(reader, (_) {});
      final target = Uri.parse(
        await receiver.start(InternetAddress.loopbackIPv4),
      );
      try {
        for (var i = 1; i <= 10; i++) {
          final name = 'Night Market v$i.txt';
          final file = File(p.join(source.path, name))
            ..writeAsStringSync('The lantern festival, part $i.');
          final result = await sendBook(
            target,
            receiver.code,
            file,
            name,
            (series: 'Night Market', issue: 'Vol. $i'),
            transport: _Loopback().createHttpClient(null),
          );
          expect(result, startsWith('Added'));
        }
      } finally {
        receiver.stop();
      }
      final reopened = Shelf(reader.root)..load();
      expect(reopened.books, hasLength(10));
      for (var i = 1; i <= 10; i++) {
        final book = reopened.books.singleWhere((b) => b.issue == 'Vol. $i');
        expect(book.series, 'Night Market');
        expect(
          File(book.path).readAsStringSync(),
          'The lantern festival, part $i.',
        );
      }
    },
  );

  test(
    '25 books advance in three batches, a no-change batch is counted, pause persists',
    () {
      manager.files.addAll([
        for (var i = 0; i < 25; i++)
          DesktopFile('Book $i.zip', i + 1, 2, 'Local'),
      ]);
      for (final count in [12, 12, 1]) {
        final batch = manager.unreviewed;
        expect(batch.length, count);
        final left = manager.uncheckedCount;
        manager.applyReply(
          batch,
          jsonEncode([
            for (final (id, f) in batch.indexed)
              {'id': id, 'series': f.guess.series, 'issue': f.guess.issue},
          ]),
        );
        expect(manager.uncheckedCount, left - count);
        expect(manager.pendingAvailable, 0);
      }
      manager.automatic = true;
      manager.schedule(15);
      expect(manager.autoPaused, isTrue);
      final next = Manager(manager.root)..files.addAll(manager.files);
      addTearDown(next.dispose);
      expect(next.automatic, isFalse);
      expect(next.autoPaused, isTrue);
      expect(next.uncheckedCount, 0);
    },
  );

  for (final action in [
    'same',
    'Update both',
    'Mana Server only',
    'Cancel',
    'replaced',
  ]) {
    testWidgets('approve a title with a Reader link · $action', (t) async {
      final input = File(p.join(source.path, 'Blue River v03.txt'))
        ..writeAsStringSync('original');
      manager.registerDownload(input);
      final file = manager.files.single;
      const update = (series: 'The Blue River', issue: 'Vol. 3');
      final differs = action != 'same' && action != 'replaced';
      final name = differs ? 'My edited title' : file.guess.series;
      final book = Book(reader.linkDir(file.path), {
        'linkedPath': file.path,
        'series': name,
        'issue': 'Vol. 3',
        'name': file.filename,
        'index': 2,
        'count': 9,
        'stars': 4,
        'genres': ['Drama'],
        'categories': ['Favorites'],
      });
      reader.books.add(book);
      book.save();
      final copy = Book(reader.root.createTempSync(), {
        'series': name,
        'name': file.filename,
      });
      reader.books.add(copy);
      manager.pending[file.stamp] = update;
      if (action == 'replaced') input.writeAsStringSync('changed on disk');
      bool? saved;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () async {
                  saved = await approveShelfTitle(
                    c,
                    manager,
                    reader,
                    file,
                    update,
                  );
                },
                child: const Text('Approve'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Approve'));
      await t.pumpAndSettle();
      if (differs) {
        expect(find.text('Update the linked book too?'), findsOneWidget);
        await t.tap(find.text(action));
      }
      for (int i = 0; i < 35 && saved == null; i++) {
        await t.pump(const Duration(milliseconds: 40));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await t.pumpAndSettle();
      final approved = action != 'Cancel' && action != 'replaced';
      expect(saved, approved);
      expect(manager.pending.isEmpty, approved);
      expect(manager.label(file), approved ? update : file.guess);
      expect(copy.series, name);
      final restored = Book(
        book.dir,
        Map<String, dynamic>.from(
          jsonDecode(
            File(p.join(book.dir.path, 'book.json')).readAsStringSync(),
          ),
        ),
      );
      expect(
        restored.series,
        action == 'same' || action == 'Update both' ? update.series : name,
      );
      expect(restored.data['index'], 2);
      expect(restored.data['stars'], 4);
      expect(restored.data['genres'], ['Drama']);
      expect(restored.data['categories'], ['Favorites']);
      expect(
        input.readAsStringSync(),
        action == 'replaced' ? 'changed on disk' : 'original',
      );
    });
  }
}
