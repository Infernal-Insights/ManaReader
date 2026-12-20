import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:http/io_client.dart';
import 'package:mana_reader/book_translation.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/local_librarian.dart';
import 'mock_translation.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/translation_bubbles.dart';
import 'package:mana_reader/translation_page.dart';
import 'package:mana_reader/translation_text.dart';
import 'package:mana_reader/translation_workspace.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

class TestModel extends LocalLibrarian {
  @override
  Future<void> checkTranslationModel() async {}
  @override
  Future<void> startTranslation({bool cpu = false}) async {}
  @override
  Future<void> endTranslation() async {}
  @override
  Future<String> translateJapanese(
    String japanese, {
    bool cpu = false,
    bool batch = false,
  }) async => 'See you tomorrow.';
}

LocalLibrarian checkedModel(Map<String, dynamic> Function(Map body) request) {
  return MockTranslation(
    client: MockClient((req) async {
      expect(req.url.host, '127.0.0.1');
      final result = req.url.path == '/api/tags'
          ? {
              'models': [
                {
                  'name': LocalLibrarian.translationModel,
                  'digest': LocalLibrarian.translationDigest,
                },
              ],
            }
          : request(jsonDecode(req.body));
      return http.Response.bytes(utf8.encode(jsonEncode(result)), 200);
    }),
  );
}

// Controlled OCR calibration. Render only text in memory, using a local font.
Future<Uint8List> glyphs(bool vertical) async {
  const line = '明日は駅で会いましょう';
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  for (final c in line.split('').indexed) {
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(fontFamily: 'StudioJapanese', fontSize: 56),
          )
          ..pushStyle(ui.TextStyle(color: Colors.black))
          ..addText(c.$2);
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: 90));
    canvas.drawParagraph(
      paragraph,
      Offset(
        vertical ? 24 : 24 + c.$1 * 60.0,
        vertical ? 24 + c.$1 * 64.0 : 24,
      ),
    );
    paragraph.dispose();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    vertical ? 112 : line.length * 60 + 48,
    vertical ? line.length * 64 + 48 : 112,
  );
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return Uint8List.sublistView(bytes!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Filter lettering artifacts while preserving short and vertical dialogue',
    () {
      for (final noise in ['a.\r\nっ>ミミco', 'ENGLISH', 'ミミミミ', 'あ', ' \n ']) {
        expect(cleanJapaneseOcr(noise), isEmpty);
      }
      expect(cleanJapaneseOcr('明 日 は 駅 で。\r\nENGLISH'), '明日は駅で。');
      expect(cleanJapaneseOcr('待\nっ\nて'), '待って');
      expect(
        normalizeJapanese('明\n日\nは\n駅\nで\n会\nい\nま\nし\nょ\nう\n\nうん！'),
        '明日は駅で会いましょう\n\nうん！',
      );
      expect(cleanJapaneseOcr('行く！'), '行く！');
      expect(usableTranslation('そうです', 'そうです'), isFalse);
      expect(usableTranslation('そうです', 'I am here. ' * 22), isFalse);
      expect(usableTranslation('そうです', 'It is.'), isTrue);
    },
  );
  test(
    'Chunking preserves characters, sentence order and supplementary glyphs',
    () {
      final line = '行ってきます。' * 510;
      final chunks = dialogueChunks(line);
      expect(chunks.join(), line);
      expect(chunks.every((c) => c.endsWith('。') && c.length <= 460), isTrue);
      final cjk = dialogueChunks('家𠮷名𠮷駅', limit: 2);
      expect(cjk.join(), '家𠮷名𠮷駅');
      for (final chunk in cjk) {
        expect(utf8.decode(utf8.encode(chunk)), chunk);
      }
    },
  );
  test(
    'Over 3000 characters translate in order with CPU on every request',
    () async {
      final source = 'おはようございます。' * 350;
      final parts = dialogueChunks(source);
      var calls = 0;
      final ai = checkedModel((body) {
        expect(body['images'], isNull);
        expect(body['options']['num_gpu'], 0);
        expect(body['prompt'], endsWith(parts[calls]));
        expect(body['keep_alive'], calls == parts.length - 1 ? 0 : '90s');
        return {'response': 'Line ${++calls}'};
      });
      addTearDown(ai.close);
      expect(
        await ai.translateJapanese(source, cpu: true),
        List.generate(parts.length, (i) => 'Line ${i + 1}').join('\n\n'),
      );
    },
  );
  test(
    'Only retry an incomplete chunk, reject echoes and avoid partial output',
    () async {
      int calls = 0;
      final ai = checkedModel((body) {
        calls++;
        if (calls == 1) return {'done_reason': 'length', 'response': 'Partial'};
        if (calls >= 4) return {'response': '明日'};
        return {'response': 'Pass $calls'};
      });
      addTearDown(ai.close);
      expect(await ai.translateJapanese('また明日。' * 16), 'Pass 2\n\nPass 3');
      await expectLater(ai.translateJapanese('明日'), throwsFormatException);
      expect(calls, 4);
    },
  );
  const helper = String.fromEnvironment('MANA_TEST_OCR');
  final font = File(r'C:\Windows\Fonts\msgothic.ttc');
  if (Platform.isWindows && helper.isNotEmpty && font.existsSync()) {
    test(
      'Bundled Windows OCR reads horizontal and vertical Japanese',
      () async {
        final loader = FontLoader('StudioJapanese')
          ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b)));
        await loader.load();
        for (final mode in [
          JapaneseLayout.horizontal,
          JapaneseLayout.vertical,
        ]) {
          final bytes = await glyphs(mode == JapaneseLayout.vertical);
          final crop = await bubblePng(bytes, const Rect.fromLTWH(0, 0, 1, 1));
          final result = normalizeJapanese(
            await recognizeJapanese(
              crop,
              helperPath: helper,
              layout: mode,
              allowEmpty: true,
            ),
          ).replaceAll('\n', '');
          debugPrint('${mode.name} OCR = $result');
          expect(result, '明日は駅で会いましょう');
          if (mode == JapaneseLayout.vertical &&
              const bool.fromEnvironment('MANA_TRANSLATE_CPU')) {
            final ai = LocalLibrarian(
              client: IOClient(
                _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
              ),
            );
            addTearDown(ai.close);
            final english = await ai.translateJapanese(result, cpu: true);
            debugPrint('Vertical bubble translated locally = $english');
            expect(english.toLowerCase(), contains('station'));
            expect(english.toLowerCase(), contains('tomorrow'));
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
  if (!Platform.isWindows || skipWithoutManga != false) return;
  late Shelf shelf;
  late Manager manager;
  late Book book;
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('mana-studio-');
    shelf = Shelf(await root.createTemp('pc-'));
    manager = Manager(shelf.root);
    final source = mangaSource();
    book = (await shelf.add(p.basename(source.path), source.openRead()))!;
  });
  tearDown(() async {
    manager.dispose();
    await shelf.retrySharingViolation(() => root.delete(recursive: true));
  });
  test(
    'Ranges preserve prior notes and retry only failed pages with original numbers',
    () async {
      book.saveTranslations({'1': 'Keep.'});
      var calls = 0;
      final job = BookTranslationJob(
        shelf,
        manager,
        book,
        model: TestModel(),
        pages: {4, 2, 1, 3},
        recognizer: (_) async {
          calls++;
          if (calls == 1) throw const FormatException('Unreadable');
          return calls == 2 ? 'a.\r\nっ>ミミco' : '明日。' * 1100;
        },
      );
      addTearDown(job.dispose);
      await job.run();
      expect(job.problem, isNull);
      expect(job.total, 4);
      expect(job.completed, 4);
      expect(job.kept, 1);
      expect(job.saved, 1);
      expect(job.failed, 1);
      expect(job.pageErrors.keys, [3]);
      expect(job.retryPages, {2});
      expect(job.emptyPages, {3});
      expect(book.translationAt(0), isNull);
      expect(book.translationAt(1), 'Keep.');
      expect(book.sourceAt(4), '明日。' * 1100);
      final retry = BookTranslationJob(
        shelf,
        manager,
        book,
        model: TestModel(),
        pages: job.retryPages,
        recognizer: (_) async => '明日。',
      );
      addTearDown(retry.dispose);
      await retry.run();
      expect(retry.total, 1);
      expect(retry.saved, 1);
      expect(book.translationAt(2), 'See you tomorrow.');
    },
  );
  test(
    'Bubble text reloads locally, failed saves roll back and removing a note clears its source',
    () {
      book.saveTranslatedPage(
        1,
        'Tomorrow',
        japanese: '明日',
        regions: [
          {'x': 0.5, 'y': 0.1, 'w': 0.1, 'h': 0.2, 'english': 'Tomorrow'},
        ],
      );
      expect(
        () => book.saveTranslatedPage(1, 'X' * 6001, japanese: '違う'),
        throwsFormatException,
      );
      expect(book.sourceAt(1), '明日');
      final copy = (Shelf(shelf.root)..load()).books.single;
      expect(copy.sourceAt(1), '明日');
      expect(copy.bubblesAt(1).single['english'], 'Tomorrow');
      copy.saveTranslations({'1': 'Changed on another device'});
      expect(copy.sourceAt(1), isEmpty);
      expect(copy.bubblesAt(1), isEmpty);
      copy.saveTranslatedPage(1, '', japanese: '明日');
      expect(copy.translationAt(1), isNull);
      expect(copy.data.containsKey('translationSources'), isFalse);
    },
  );

  testWidgets(
    'Reverse drags use the image bounds, and the local crop is padded',
    (tester) async {
      final bytes = await tester.runAsync(() async {
        final image = await book.page(0, 900);
        try {
          return Uint8List.sublistView(
            (await image.toByteData(format: ui.ImageByteFormat.png))!,
          );
        } finally {
          image.dispose();
        }
      });
      Rect? area;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TranslationCanvas(
              bytes: bytes!,
              aspect: .7,
              selecting: true,
              onRegion: (r) => area = r,
              regions: const [],
              showEnglish: false,
            ),
          ),
        ),
      );
      final box = tester.getRect(find.byKey(const ValueKey('bubbleRegion')));
      final start = box.topLeft + Offset(box.width * .8, box.height * .9);
      await tester.dragFrom(start, Offset(-box.width * .5, -box.height * .5));
      await tester.pump();
      expect(area, isNotNull);
      expect(area!.left, closeTo(.3, .01));
      expect(area!.top, closeTo(.4, .01));
      expect(area!.right, closeTo(.8, .01));
      expect(area!.bottom, closeTo(.9, .01));
      await tester.runAsync(() async {
        final crop = await bubblePng(bytes, area!);
        final codec = await ui.instantiateImageCodec(crop);
        final image = (await codec.getNextFrame()).image;
        expect(image.width, greaterThan(100));
        expect(image.height, lessThanOrEqualTo(1832));
        image.dispose();
        codec.dispose();
      });
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Files opens Translation studio without copying or losing selection at narrow and desktop widths',
    (t) async {
      // Exercise sequential link preparation in the same fake clock, as the
      // linked book decoder serializes work on a shared future.
      for (final width in [375.0, 1280.0]) {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 800);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final file = mangaSource();
        final stat = file.statSync();
        manager.files = [
          DesktopFile(
            file.path,
            stat.size,
            stat.modified.millisecondsSinceEpoch,
            file.parent.path,
          ),
        ];
        final linked = Shelf(root.createTempSync('links-'));
        await t.pumpWidget(
          MaterialApp(
            theme: readerTheme,
            home: DesktopManager(manager, linked),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byType(Checkbox).last);
        await t.pumpAndSettle();
        if (width < 600) {
          await t.tap(find.byTooltip('More book actions'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text('Translate'));
        await t.pumpAndSettle();
        await t.tap(find.text('Link and open'));
        for (
          int i = 0;
          i < 170 && find.byType(TranslationCanvas).evaluate().isEmpty;
          i++
        ) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(linked.books.single.linked, isTrue);
        expect(linked.books.single.path, file.path);
        expect(
          find.byType(TranslationCanvas),
          findsOneWidget,
          reason:
              'width=$width indexed=${linked.books.single.indexed} text=${t.widgetList<Text>(find.byType(Text)).map((it) => it.data).join(" ")}',
        );
        await t.pumpAndSettle();
        await t.pageBack();
        await t.pumpAndSettle();
        expect(t.widget<Checkbox>(find.byType(Checkbox).last).value, isTrue);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      }
    },
  );
  testWidgets(
    'Studio opens the selected book, validates a range and protects edits',
    (tester) async {
      final queue = TranslationQueue(shelf, manager);
      addTearDown(queue.dispose);
      await tester.binding.setSurfaceSize(const Size(1230, 810));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) =>
              TranslationWorkspace(queue: queue, child: child!),
          home: TranslationPage(shelf, manager, initialBook: book),
        ),
      );
      for (
        int i = 0;
        i < 50 && find.byType(TranslationCanvas).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();
      }
      expect(find.byType(TranslationCanvas), findsOneWidget);
      final cpu = find.widgetWithText(CheckboxListTile, 'Use CPU only');
      expect(cpu, findsNothing);
      expect(find.text('Automatic · 4B'), findsOneWidget);
      await tester.tap(find.text('Advanced settings'));
      await tester.pumpAndSettle();
      expect(cpu, findsNothing);
      await tester.tap(find.text('Automatic hardware and context'));
      await tester.pumpAndSettle();
      await tester.tap(cpu);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(cpu).value, isTrue);
      expect(find.byType(DropdownButton<bool>), findsNothing);
      await tester.binding.setSurfaceSize(const Size(375, 650));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(const Size(1230, 810));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(cpu).value, isTrue);
      await tester.tap(find.text('Automatic hardware and context'));
      await tester.pumpAndSettle();
      expect(cpu, findsNothing);
      await tester.tap(find.text('Advanced settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Page range'));
      await tester.tap(find.text('Page range'));
      await tester.pumpAndSettle();
      final from = find.byType(TextFormField).first;
      await tester.enterText(from, '0');
      await tester.pump();
      expect(find.text('Enter a valid first and last page.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '明日');
      await tester.pump();
      await tester.ensureVisible(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(find.text('Discard the unsaved translation?'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.text('明日'), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(375, 650));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
