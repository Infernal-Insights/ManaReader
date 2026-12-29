import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/material.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/organizer.dart';
import 'package:mana_reader/transfer.dart';
import 'package:mana_reader/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

class LocalTransport extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, source;
  late Shelf receiverShelf;
  late Manager m;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-manager-');
    source = root.createTempSync('books');
    receiverShelf = Shelf(root.createTempSync('receiver'))..load();
    m = Manager(root.createTempSync('index'));
  });
  tearDown(() async {
    m.dispose();
    await receiverShelf.retrySharingViolation(
      () => root.delete(recursive: true),
    );
  });
  test(
    'Review retires saved title fragments and keeps valid pending and approved labels',
    () {
      const title = 'Backstabbed in a Backwater Dungeon';
      DesktopFile book(String name) =>
          DesktopFile(p.join(source.path, name), 20, 5, 'Test');
      final first = book('$title v01 [Publisher].epub');
      final second = book('$title v02 [Publisher].epub');
      final japanese = book('星空の旅 第03巻.zip');
      final edited = book('scan004.cbz');
      final short = book('Backwater v05.cbz');
      m.resolve(edited, (series: title, issue: 'Vol. 4'));
      m.pending.addAll({
        first.stamp: (series: 'Backwater', issue: 'Vol. 1'),
        second.stamp: (series: 'Backwater Dungeon', issue: 'Vol. 2'),
        japanese.stamp: (series: '星空の旅', issue: 'Vol. 3'),
        edited.stamp: (series: 'Backwater', issue: 'Vol. 4'),
        short.stamp: (series: 'Backwater', issue: 'Book 5'),
      });
      m.save();

      final restored = Manager(m.root);
      addTearDown(restored.dispose);
      restored.files.addAll([first, second, japanese, edited, short]);
      expect(
        restored.pending.keys,
        unorderedEquals([japanese.stamp, short.stamp]),
      );
      expect(restored.unreviewed, isEmpty);
      expect(restored.label(first), (series: title, issue: 'Vol. 1'));
      expect(restored.label(edited), (series: title, issue: 'Vol. 4'));
      restored.save();
      final reopened = Manager(m.root);
      addTearDown(reopened.dispose);
      expect(reopened.pending, restored.pending);
      expect(reopened.reviewed, restored.reviewed);
      expect(reopened.approved, m.approved);
    },
  );

  test('a local batch cannot undo an approved label or queue fragments', () {
    final edited = DesktopFile('scan_123.cbz', 20, 4, 'Test');
    final long = DesktopFile('A Very Long Title v01.epub', 20, 5, 'Test');
    final valid = DesktopFile('blue_reading_room_v02.cbz', 20, 6, 'Test');
    m.files.addAll([edited, long, valid]);
    m.resolve(edited, (series: 'My Preferred Title', issue: 'Vol. 3'));
    m.applyReply(
      m.files,
      jsonEncode([
        {'id': 0, 'series': 'scan', 'issue': '#123'},
        {'id': 1, 'series': 'Long Title', 'issue': 'Vol. 1'},
        {'id': 2, 'series': 'Blue Reading Room', 'issue': 'Vol. 2'},
      ]),
    );
    expect(m.pending.keys, [valid.stamp]);
    expect(m.unreviewed, isEmpty);
    expect(m.label(edited).series, 'My Preferred Title');
    expect(m.label(long).series, 'A Very Long Title');
    m.resolve(long, (series: 'Long Title', issue: 'Vol. 1'));
    expect(m.label(long).series, 'Long Title');
  });

  test(
    'short complete titles survive Review when only the credit was removed',
    () {
      final file = DesktopFile('[Team] Rain {Lighthouse}.zip', 20, 5, 'Test');
      m.applyReply([file], '[{"id":0,"series":"Rain","issue":""}]');
      final restored = Manager(m.root);
      addTearDown(restored.dispose);
      expect(restored.pending[file.stamp], (series: 'Rain', issue: ''));
      expect(restored.approved, isEmpty);
      expect(restored.label(file).series, 'Rain {Lighthouse}');
    },
  );

  test('offline sources do not hide readable books', () async {
    File(p.join(source.path, 'book.txt')).writeAsStringSync('one');
    m.roots.addAll([p.join(root.path, 'offline'), source.path]);
    await m.scan();
    expect(m.status, contains('offline'));
    expect(m.files.single.filename, 'book.txt');
  });
  test('scan with a live desktop listener', () async {
    final port = ReceivePort();
    addTearDown(port.close);
    m.addListener(() => port.sendPort.send(true));
    File(p.join(source.path, 'book.txt')).writeAsStringSync('one');
    m.roots.add(source.path);
    await m.scan();
    expect(m.status, isEmpty);
    expect(m.files.single.filename, 'book.txt');
  });
  test(
    'review, persist, then deliver with original bytes and new labels',
    () async {
      final f = File(p.join(source.path, '[Scanner] Test_v02.txt'))
        ..writeAsStringSync('First page of text');
      File(
        p.join(source.path, 'partial.cbz.!qB'),
      ).writeAsStringSync('unfinished');
      m.roots.add(source.path);
      await m.scan();
      expect(m.files.length, 1, reason: m.status);
      final book = m.files.single;
      m.applyReply([book], '[{"id":0,"series":"New title","issue":"#2"}]');
      expect(m.label(book).series, 'Test');
      m.resolve(book, m.pending[book.stamp]);
      expect(m.label(book).series, 'New title');
      expect(
        jsonDecode(
          m.settings.readAsStringSync(),
        )['approved'][book.stamp]['series'],
        'New title',
      );
      final receiver = Receiver(receiverShelf, (_) {});
      final url = await receiver.start(InternetAddress.loopbackIPv4);
      try {
        final result = await sendBook(
          Uri.parse(url),
          receiver.code,
          f,
          book.filename,
          m.label(book),
          transport: LocalTransport().createHttpClient(null),
        );
        expect(result, contains('Added'));
        final b = receiverShelf.books.single;
        expect(b.series, 'New title');
        expect(b.issue, '#2');
        expect(b.name, book.filename);
        expect(File(b.path).readAsBytesSync(), f.readAsBytesSync());
        expect(source.listSync().length, 2);
      } finally {
        receiver.stop();
      }
    },
  );
  test('invalid AI fields cannot change a file or approve a label', () {
    expect(
      () => parseSuggestions(
        '[{"id":0,"series":"Bad","issue":"","delete":true}]',
        1,
      ),
      throwsFormatException,
    );
    expect(
      () => parseSuggestions('[{"id":9,"series":"Bad","issue":""}]', 1),
      throwsFormatException,
    );
    expect(
      () => makePrompt('test', List.filled(13, 'Book')),
      throwsFormatException,
    );
  });
  test(
    'all developer API routes require manual selection and never run on a scan',
    () async {
      final f = File(p.join(source.path, 'Example.cbz'))
        ..writeAsStringSync('file content');
      m.roots.add(source.path);
      for (final provider in Provider.values) {
        m.reviewed.clear();
        m.pending.clear();
        int calls = 0;
        m.ai = Organizer(
          provider,
          provider.model,
          'secret',
          client: MockClient((req) async {
            calls++;
            expect(req.followRedirects, false);
            expect(req.body, contains(p.basename(f.path)));
            expect(req.body, isNot(contains(source.path)));
            expect(req.body, isNot(contains('file content')));
            const text = '[{"id":0,"series":"Clean","issue":""}]';
            final data = switch (provider) {
              Provider.claude => {
                'content': [
                  {'type': 'text', 'text': text},
                ],
              },
              Provider.gemini => {
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {'text': text},
                      ],
                    },
                  },
                ],
              },
              _ => {
                'output': [
                  {
                    'type': 'message',
                    'content': [
                      {'type': 'output_text', 'text': text},
                    ],
                  },
                ],
              },
            };
            return http.Response(jsonEncode(data), 200);
          }),
        );
        m.automatic = true;
        await m.scan();
        expect(calls, 0);
        await m.ask(m.files);
        await m.scan();
        expect(calls, 1, reason: m.status);
        expect(m.pending.values.single.series, 'Clean');
        expect(m.approved, isEmpty);
        m.ai!.close();
      }
      m.schedule(15);
      expect(m.timer!.isActive, true);
      expect(m.settings.readAsStringSync(), isNot(contains('secret')));
      m.schedule(0);
      expect(m.timer!.isActive, false);
    },
  );
  test(
    'completed downloads filter partial files, paths outside the save folder and categories',
    () async {
      File(p.join(source.path, 'valid.cbz')).writeAsStringSync('book');
      File(p.join(root.path, 'outside.cbz')).writeAsStringSync('book');
      final routes = <String>[];
      final q = CompletedDownloads(
        8080,
        'user',
        'secret',
        'books',
        client: MockClient((req) async {
          expect(req.url.host, '127.0.0.1');
          routes.add(req.url.path);
          if (req.url.path.endsWith('login')) {
            return http.Response(
              'Ok.',
              200,
              headers: {'set-cookie': 'SID=test; HttpOnly'},
            );
          }
          expect(req.headers['Cookie'], 'SID=test');
          if (req.url.path.endsWith('info')) {
            expect(req.url.queryParameters['filter'], 'completed');
            return http.Response(
              jsonEncode([
                {
                  'hash': 'id',
                  'progress': 1,
                  'category': 'books',
                  'save_path': source.path,
                },
                {'progress': .2},
                {'progress': 1, 'category': 'other'},
              ]),
              200,
            );
          }
          return http.Response(
            jsonEncode([
              for (final name in [
                'valid.cbz',
                '../outside.cbz',
                'no.txt',
                'skip.exe',
              ])
                {'name': name, 'size': 4, 'progress': 1},
              {'name': 'valid.cbz', 'progress': .3, 'size': 4},
            ]),
            200,
          );
        }),
      );
      final books = await q.completed();
      q.close();
      expect(books.single.filename, 'valid.cbz');
      expect(routes.length, 3);
    },
  );
  testWidgets(
    'Compact reader menu keeps AI inside Mana Server',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(500, 700);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(ManaReader(receiverShelf));
      await t.tap(find.byTooltip('More tools'));
      await t.pumpAndSettle();
      expect(find.text('Mana Server'), findsOneWidget);
      expect(find.text('AI cleanup preferences'), findsNothing);
      expect(find.text('AI'), findsNothing);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );
  testWidgets(
    'Desktop companion can be opened from an empty library',
    (t) async {
      await t.pumpWidget(ManaReader(receiverShelf));
      expect(find.text('AI'), findsNothing);
      expect(find.byTooltip('AI cleanup preferences'), findsNothing);
      await t.ensureVisible(find.text('Open Mana Server'));
      await t.tap(find.text('Open Mana Server'));
      await t.pumpAndSettle();
      expect(find.text('AI cleanup'), findsNothing);
      await t.tap(find.text('Review'));
      await t.pumpAndSettle();
      expect(find.text('Title settings'), findsOneWidget);
      await t.tap(find.text('Files'));
      await t.pumpAndSettle();
      expect(find.textContaining('qBittorrent'), findsNothing);
      final add = find.widgetWithText(FilledButton, 'Choose a folder');
      final connect = find.widgetWithText(OutlinedButton, 'Browse connections');
      expect(t.getRect(add).height, t.getRect(connect).height);
      await t.tap(find.text('Connections'));
      await t.pumpAndSettle();
      expect(find.text('qBittorrent'), findsOneWidget);
      await t.tap(find.text('Watched folders'));
      await t.pumpAndSettle();
      expect(find.text('Add folder'), findsOneWidget);
      expect(find.text('Scan schedule'), findsOneWidget);
      expect(find.textContaining('qBittorrent'), findsNothing);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );
  testWidgets(
    'Mana Server shares the reader typography and adapts to window width',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1256, 680);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(MaterialApp(home: DesktopManager(m, receiverShelf)));
      await t.pumpAndSettle();
      expect(
        t.widget<Text>(find.text('Mana Server')).style,
        headline.copyWith(fontSize: 22, color: paper),
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is BrandMark && w.asset == 'manaserver',
        ),
        findsOneWidget,
      );
      expect(
        find.image(const AssetImage('site/assets/desktop-reader.webp')),
        findsOneWidget,
      );
      expect(find.text('Back to Mana Reader'), findsOneWidget);
      await t.tap(find.text('Review'));
      await t.pumpAndSettle();
      await t.tap(find.text('Title settings'));
      await t.pumpAndSettle();
      expect(find.text('Suggest titles with'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('No titles to review'), findsOneWidget);
      m.files.add(DesktopFile('Book.cbz', 4096, 1, 'Books'));
      await t.tap(find.text('Browse files'));
      await t.pumpAndSettle();
      expect(find.text('Your files'), findsOneWidget);
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      t.view.physicalSize = const Size(520, 600);
      await t.pumpAndSettle();
      expect(find.text('Back to Mana Reader'), findsNothing);
      await t.tap(find.text('Connections'));
      await t.pumpAndSettle();
      await t.tap(find.text('Watched folders'));
      await t.pumpAndSettle();
      expect(find.text('Watch folders'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  const folder = String.fromEnvironment('DESKTOP_SCAN');
  if (folder.isNotEmpty) {
    test(
      'read-only discovery at library scale',
      () async {
        final port = ReceivePort();
        addTearDown(port.close);
        m.addListener(() => port.sendPort.send(true));
        m.roots.addAll(folder.split(','));
        await m.scan();
        stdout.writeln(
          '${m.files.length} supported books discovered, ${m.status}',
        );
        expect(m.files, isNotEmpty);
        expect(m.status, isEmpty);
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
