import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/translation_workspace.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:mana_reader/book_translation.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/local_librarian.dart';
import 'package:mana_reader/main.dart' show Library;
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

class _TestModel extends LocalLibrarian {
  _TestModel(this.book, {this.gate});
  final Future<void>? gate;
  final Book book;
  int calls = 0;
  @override
  Future<void> checkTranslationModel() async {
    await gate;
  }

  @override
  Future<void> startTranslation({bool cpu = false}) async {}
  @override
  Future<String> translateJapanese(
    String japanese, {
    bool cpu = false,
    bool batch = false,
  }) async {
    calls++;
    return book.title;
  }

  @override
  Future<void> endTranslation() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows || skipWithoutManga != false) return;
  late Directory root;
  late Shelf pc;
  late File source;
  late Manager manager;
  late Book book;
  setUp(() async {
    source = mangaSource();
    root = await Directory.systemTemp.createTemp('mana-reader-actions-');
    pc = Shelf(await root.createTemp('pc-'));
    manager = Manager(pc.root);
    book = (await pc.add(p.basename(source.path), source.openRead()))!;
  });
  tearDown(() async {
    manager.dispose();
    await pc.retrySharingViolation(() => root.delete(recursive: true));
  });

  test(
    'Offline PC send survives restart, shares only the chosen book, syncs notes and excludes private links',
    () async {
      final tablet = Shelf(await root.createTemp('fire-'));
      final identity = WifiIdentity.temporary();
      ShelfHost create() =>
          ShelfHost(pc, manager, network: false, port: 0, identity: identity);
      var host = create();
      final link = ReaderLink(
        tablet,
        network: false,
        identity: WifiIdentity.temporary(),
        overrides: _Local(),
      );
      final reader = link.identity!.pin;
      final hash = await sha256.bind(source.openRead()).first;
      try {
        await host.start();
        await link.start();
        await host.allowPairing();
        final pairing = link.pair('127.0.0.1:${host.boundPort}');
        for (int i = 0; i < 300 && host.pending == null && link.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(host.pending, isNotNull);
        host.approve(host.pending!, library: true, folders: []);
        await pairing;
        await link.confirmPair();
        link.option('automatic', false);
        host.share(reader, false, []);
        await host.enable(false);
        book.saveTranslatedPage(0, book.title, japanese: '明日。');
        await host.queueLibraryBooks(reader, [book, book]);
        expect(host.pendingCount(reader), 1);
        expect(manager.files, isEmpty);
        host.dispose();
        host = create();
        await host.start();
        expect(host.pendingCount(reader), 1);
        await host.enable(true);
        await link.tryAddress('127.0.0.1:${host.boundPort}');
        expect(tablet.books, hasLength(1), reason: link.status);
        expect(host.pendingCount(reader), 0, reason: link.status);
        final copy = tablet.books.single;
        expect(copy.translationAt(0), book.title);
        expect(copy.data.containsKey('translationSources'), isFalse);
        expect(await sha256.bind(File(copy.path).openRead()).first, hash);
        await link.sync(manual: true);
        expect(link.catalog, isEmpty);
        host.share(reader, true, []);
        await link.sync(manual: true);
        book.saveTranslations({'0': book.title, '1': book.name});
        await link.sync(manual: true);
        expect(copy.translationAt(1), book.name);
        expect(tablet.books, hasLength(1));
        host.share(reader, false, []);
        await pc.remove(book);
        final labels = identify(p.basename(source.path));
        final linked = Book(pc.linkDir(source.path), {
          'name': p.basename(source.path),
          'linkedPath': source.path,
          'series': labels.series,
          'issue': labels.issue,
          'added': DateTime.now().millisecondsSinceEpoch,
        });
        await pc.addLinks([linked]);
        await host.queueLibraryBooks(reader, [linked]);
        await link.sync(manual: true);
        expect(host.pendingCount(reader), 0, reason: link.status);
        expect(link.catalog.single.name, linked.name);
        expect(tablet.books, hasLength(1));
        await host.queueLibraryBooks(reader, [linked]);
        manager.setPrivacy([source.path], private: true);
        await link.sync(manual: true);
        expect(host.pendingCount(reader), 0);
        expect(link.catalog, isEmpty);
        await expectLater(
          host.queueLibraryBooks(reader, [linked]),
          throwsFormatException,
        );
        expect(canTranslateBook(pc, manager, linked), isFalse);
        expect(await sha256.bind(source.openRead()).first, hash);
      } finally {
        link.dispose();
        host.dispose();
      }
    },
  );

  test(
    'Whole-book progress is resumable and preserves a manual translation',
    () async {
      final model = _TestModel(book);
      book.saveTranslations({'0': book.name});
      BookTranslationJob make() => BookTranslationJob(
        pc,
        manager,
        book,
        model: model,
        recognizer: (bytes) async {
          expect(bytes, isNotEmpty);
          return '日本語';
        },
      );
      final first = make();
      first.addListener(() {
        if (first.completed == 2) first.cancel();
      });
      await first.run();
      expect(first.completed, 2);
      expect(first.kept, 1);
      expect(first.saved, 1);
      expect(first.cancelled, isTrue);
      first.dispose();
      final second = make();
      await second.run();
      expect(second.kept, 2);
      expect(second.fraction, 1);
      expect(book.translationAt(0), book.name);
      expect(model.calls, book.count - 1);
      expect(
        (Shelf(pc.root)..load()).books.single.translationAt(1),
        book.title,
      );
      second.dispose();
    },
  );

  const ocr = String.fromEnvironment('MANA_TEST_OCR');
  if (ocr.isNotEmpty) {
    test(
      'Real PC OCR and installed Ollama process a local manga without modifying it',
      () async {
        final before = await sha256.bind(source.openRead()).first;
        final ai = LocalLibrarian(
          client: IOClient(
            _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
          ),
        );
        final job = BookTranslationJob(
          pc,
          manager,
          book,
          model: ai,
          cpu: true,
          recognizer: (bytes) =>
              recognizeJapanese(bytes, helperPath: ocr, allowEmpty: true),
        );
        try {
          await job.run();
          // ignore: avoid_print
          print(
            'PC job: ${job.completed} pages, ${job.saved} translated, ${job.empty} without Japanese, ${job.failed} errors',
          );
          expect(job.problem, isNull);
          expect(job.completed, book.count);
          expect(job.failed, 0, reason: job.pageErrors.values.firstOrNull);
          expect(await sha256.bind(source.openRead()).first, before);
        } finally {
          job.dispose();
        }
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }

  testWidgets(
    'Background translation survives navigation, allows stop, resume and dismissal',
    (tester) async {
      book.saveTranslations({
        for (var i = 0; i < book.count; i++) '$i': book.title,
      });
      final ready = Completer<void>();
      final fractions = <double>[];
      final queue = TranslationQueue(
        pc,
        manager,
        createJob: (book, cpu) {
          final job = BookTranslationJob(
            pc,
            manager,
            book,
            model: _TestModel(book, gate: ready.future),
          );
          job.addListener(() {
            if (job.fraction != null) fractions.add(job.fraction!);
          });
          return job;
        },
      );
      try {
        await tester.pumpWidget(
          MaterialApp(
            builder: (_, child) =>
                TranslationWorkspace(queue: queue, child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(body: Text('Reading')),
                    ),
                  ),
                  child: const Text('Open a book'),
                ),
              ),
            ),
          ),
        );
        queue.enqueue(book);
        await tester.pump();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('Checking Ollama'), findsOneWidget);
        await tester.tap(find.text('Open a book'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Reading'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await tester.tap(find.byTooltip('Stop translation'));
        ready.complete();
        await tester.pumpAndSettle();
        expect(find.text('Resume'), findsOneWidget);
        await tester.tap(find.text('Resume'));
        await tester.pumpAndSettle();
        expect(fractions, contains(1 / book.count));
        expect(find.textContaining('100%'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          1,
        );
        await tester.tap(find.text('Details'));
        await tester.pumpAndSettle();
        expect(find.textContaining('already saved'), findsOneWidget);
        await tester.tap(find.byTooltip('Dismiss translation'));
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        queue.dispose();
      }
    },
  );

  test(
    'An unreachable Ollama server stops the job with a retryable error',
    () async {
      final client = MockClient(
        (request) async => throw http.ClientException('Connection refused'),
      );
      final job = BookTranslationJob(
        pc,
        manager,
        book,
        model: LocalLibrarian(client: client),
      );
      addTearDown(job.dispose);
      await job.run();
      expect(job.finished, isTrue);
      expect(job.problem, contains('Cannot reach Ollama'));
      expect(job.modelAttempted, isFalse);
      expect(job.completed, 0);
    },
  );

  test('Ollama startup error is reported before sending any text', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/tags') {
        return http.Response(
          jsonEncode({
            'models': [
              {
                'name': LocalLibrarian.translationModel,
                'digest': LocalLibrarian.translationDigest,
              },
            ],
          }),
          200,
        );
      }
      expect(jsonDecode(request.body)['prompt'], isNull);
      return http.Response('{"error":"insufficient memory"}', 500);
    });
    final job = BookTranslationJob(
      pc,
      manager,
      book,
      model: LocalLibrarian(client: client),
      recognizer: (_) async => '日本語',
    );
    addTearDown(job.dispose);
    await job.run();
    expect(job.modelAttempted, isTrue);
    expect(job.modelStarted, isFalse);
    expect(job.problem, contains('insufficient memory'));
    expect(job.problem, contains('start TranslateGemma'));
    expect(job.saved, 0);
  });

  test('Page errors retain the page numbers and continue scanning', () async {
    final job = BookTranslationJob(
      pc,
      manager,
      book,
      model: _TestModel(book),
      recognizer: (_) async => throw const FormatException('OCR failed.'),
    );
    addTearDown(job.dispose);
    await job.run();
    expect(job.modelAttempted, isFalse);
    expect(job.failed, book.count);
    expect(job.pageErrors.keys.first, 1);
    expect(job.pageErrors.keys.last, book.count);
  });

  testWidgets(
    'Missing model stays visible with retry and instructions on a narrow window',
    (tester) async {
      final queue = TranslationQueue(
        pc,
        manager,
        createJob: (book, cpu) => BookTranslationJob(
          pc,
          manager,
          book,
          model: LocalLibrarian(
            client: MockClient(
              (req) async => http.Response('{"models":[]}', 200),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(380, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: TranslationWorkspace(queue: queue, child: const Scaffold()),
          ),
        );
        await tester.runAsync(() async {
          queue.enqueue(book);
          for (var i = 0; i < 60 && queue.active != null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        });
        expect(queue.current!.finished, isTrue, reason: queue.current!.status);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Install the supported local'),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Details'));
        await tester.pumpAndSettle();
        expect(find.text('ollama pull translategemma:4b'), findsOneWidget);
        expect(find.text('Retry book'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        queue.dispose();
      }
    },
  );

  testWidgets(
    'Windows Reader offers both actions on details and selection and opens paired devices',
    (tester) async {
      final gate = Completer<void>();
      final queue = TranslationQueue(
        pc,
        manager,
        createJob: (book, cpu) => BookTranslationJob(
          pc,
          manager,
          book,
          model: _TestModel(book, gate: gate.future),
        ),
      );
      final host = ShelfHost(pc, manager, network: false, port: 0);
      host.devices['a' * 64] = {'library': true, 'folders': <String>[]};
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          WifiScope(
            node: host,
            child: MaterialApp(
              builder: (_, child) =>
                  TranslationWorkspace(queue: queue, child: child!),
              home: Library(pc, manager: manager),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Book details').first);
        await tester.pumpAndSettle();
        expect(find.text('Translate this book'), findsOneWidget);
        await tester.tap(find.text('Send to device'));
        await tester.pumpAndSettle();
        expect(find.text('Mana Reader AAAAAA'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Select books').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(book.format).first);
        await tester.pumpAndSettle();
        expect(find.text('Send to device'), findsOneWidget);
        expect(find.text('Translate this book'), findsOneWidget);
        await tester.tap(find.text('Translate this book'));
        await tester.pump();
        expect(queue.active?.book, book);
        queue.enqueue(book);
        expect(queue.jobs, hasLength(1));
        queue.toggle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byTooltip('Select books'), findsOneWidget);
        await tester.tap(find.byTooltip('Book details').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Book details'), findsOneWidget);
        expect(find.byTooltip('Stop translation'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        queue.dispose();
        gate.complete();
        host.dispose();
      }
    },
  );
}
