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
    'all provider routes restrict input to the selected filenames and suggest once',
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
    'Compact reader menu keeps AI inside ManaShelf',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(500, 700);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(ManaReader(receiverShelf));
      await t.tap(find.byTooltip('More tools'));
      await t.pumpAndSettle();
      expect(find.text('ManaShelf'), findsOneWidget);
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
      await t.ensureVisible(find.text('Open ManaShelf'));
      await t.tap(find.text('Open ManaShelf'));
      await t.pumpAndSettle();
      await t.tap(find.text('AI'));
      await t.pumpAndSettle();
      expect(find.text('AI cleanup preferences'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('Connect qBittorrent'), findsOneWidget);
      await t.tap(find.text('Sources & schedule'));
      await t.pumpAndSettle();
      final add = find.widgetWithText(FilledButton, 'Add folder');
      final connect = find.widgetWithText(
        OutlinedButton,
        'Connect qBittorrent',
      );
      expect(t.getRect(add).height, t.getRect(connect).height);
      expect(t.getRect(add).top, t.getRect(connect).top);
      await t.scrollUntilVisible(
        find.text('Cleanup preferences'),
        150,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Cleanup preferences'), findsOneWidget);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );
  testWidgets(
    'ManaShelf shares the reader typography and adapts to window width',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1256, 680);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(MaterialApp(home: DesktopManager(m, receiverShelf)));
      await t.pumpAndSettle();
      expect(
        t.widget<Text>(find.text('ManaShelf')).style,
        headline.copyWith(fontSize: 22),
      );
      expect(
        find.byWidgetPredicate((w) => w is BrandMark && w.asset == 'manashelf'),
        findsNWidgets(2),
      );
      expect(find.text('Back to Mana Reader'), findsOneWidget);
      await t.tap(find.text('AI cleanup'));
      await t.pumpAndSettle();
      expect(find.text('AI cleanup preferences'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      await t.tap(find.text('Review'));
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
      await t.tap(find.text('Sources & schedule'));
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
