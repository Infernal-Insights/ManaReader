import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/local_librarian.dart';
import 'mock_translation.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/manga_ocr.dart';
import 'package:mana_reader/translation_engine.dart';
import 'package:mana_reader/translation_memory.dart';
import 'package:mana_reader/translation_text.dart';
import 'package:mana_reader/translation_page.dart';
import 'package:mana_reader/translation_bubbles.dart';
import 'package:mana_reader/memory_dialog.dart';
import 'package:mana_reader/book_translation.dart' show BookTranslationJob;
import 'manga_corpus.dart';
import 'package:path/path.dart' as p;

class Model extends LocalLibrarian {
  Model(this.respond);
  final String Function(String, String) respond;
  final prompts = <String>[];
  int loads = 0;
  @override
  Future<void> checkTranslationModel() async {}
  @override
  Future<void> startTranslation({bool cpu = false}) async {
    loads++;
  }

  @override
  Future<void> endTranslation() async {}
  @override
  Future<String> translateInContext(
    String text,
    String guidance, {
    required bool cpu,
    required bool batch,
  }) async {
    prompts.add(guidance);
    return respond(text, guidance);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Latin page noise cannot veto a clear Japanese balloon', () {
    const raw = 'abc def ghij klmno pqrst uvwxyz';
    const strong = '20\t60\t100\t190\t500\t800\t92\t1\tおはようございます';
    final hit = selectDialogue(raw, strong);
    expect(hit.source, 'おはようございます');
    expect(hit.rescued, isTrue);
    expect(hit.warnings, isNotEmpty);
    expect(selectDialogue(raw, '').skipReason, ScanSkip.latin);
    expect(selectDialogue('', '').skipReason, ScanSkip.noText);
    expect(
      selectDialogue('', strong.replaceFirst('92', '43')).skipReason,
      ScanSkip.uncertain,
    );
  });
  test(
    'Rescue keeps strong short kana, rejecting repetitions, mixed text and weak guesses',
    () {
      MangaScan rescue(String s, {int score = 99, String raw = ''}) =>
          selectDialogue(
            raw,
            '20\t60\t100\t190\t500\t800\t$score\t1\t$s',
            neural: true,
          );
      expect(rescue('おはよ！').lines.single.box, isNotNull);
      expect(rescue('おはよ！').warnings.single, contains('Manga OCR'));
      expect(rescue('おはよ！', score: 90).source, isEmpty);
      expect(
        rescue('おはよ！', raw: 'An ordinary English sentence').source,
        isEmpty,
      );
      for (final s in [
        'あああああ',
        'だめだめだめだめ',
        '今すぐに逃げてA',
        'はい',
        '完全中文',
        'Hello',
      ]) {
        expect(rescue(s).source, isEmpty);
      }
      expect(rescue('今すぐに逃げて', score: 83).source, isEmpty);
    },
  );
  test(
    'Short replies require a compatible adjacent question and a known subject',
    () {
      DialogueRepair? repair(String q, String a) => DialogueRepair.forLine(
        a,
        q,
        knownName: (s) => s == '葵' ? 'Aoi' : null,
      );
      final hint = repair('葵はどこ？', '今は学校にいるよ。')!;
      expect(hint.needsRetry('You are at school.'), isTrue);
      expect(hint.needsRetry("She's at school."), isTrue);
      expect(hint.needsRetry('At school.'), isFalse);
      expect(hint.needsRetry('Aoi is at school.'), isFalse);
      expect(hint.accepts('Aoi is waiting for me.'), isFalse);
      expect(hint.accepts('Aoi is in her room.'), isFalse);
      expect(hint.needsRetry('Aoi is in his room.'), isTrue);
      expect(hint.accepts('Aoiro is at school.'), isFalse);
      expect(repair('葵はどこ？', '俺は学校にいるよ。'), isNull);
      expect(repair('葵はいつ帰る？', '学校にいるよ。'), isNull);
      expect(repair('葵はどこ？', '明日帰るよ。'), isNull);
      expect(repair('葵と蓮はどこ？', '学校にいるよ。'), isNull);
      expect(repair('葵はどこ？\n別の話だよ。', '学校にいるよ。'), isNull);
      expect(
        repair('お母さんはどこ？', '学校にいるよ。')!.needsRetry("He's at school."),
        isTrue,
      );
    },
  );
  test(
    'Japanese reading order keeps right and left columns within top and bottom bands',
    () {
      const tl = Dialogue('左上', box: Rect.fromLTWH(.05, .05, .1, .2));
      const tr = Dialogue('右上', box: Rect.fromLTWH(.75, .09, .1, .2));
      const bl = Dialogue('左下', box: Rect.fromLTWH(.05, .66, .1, .14));
      const br = Dialogue('右下', box: Rect.fromLTWH(.61, .7, .1, .14));
      expect(mangaOrder([bl, tr, br, tl]), [tr, tl, br, bl]);
    },
  );
  test(
    'Balloon rescan rejects low confidence and malformed boxes, preserves reliable page text',
    () {
      const good = '50\t50\t120\t200\t500\t800\t87\t1\tおはようございます';
      final hit = selectDialogue('', '$good\n$good\ninvalid');
      expect(hit.source, 'おはようございます');
      expect(hit.rescued, isTrue);
      expect(hit.lines.single.box!.left, .1);
      expect(selectDialogue('', good.replaceFirst('87', '12')).source, isEmpty);
      expect(
        selectDialogue('', good.replaceFirst('500', '42')).source,
        isEmpty,
      );
      expect(
        selectDialogue(
          '',
          '50\t50\t120\t200\t500\t800\t87\t1\tっッらミミENGLISH',
        ).source,
        isEmpty,
      );
      expect(
        selectDialogue('おはようございます。今日も元気ですね。', good).lines.single.box,
        isNull,
      );
    },
  );
  test(
    '4B defaults to 16K and uses the selected window for load and every chunk',
    () async {
      final defaults = LocalLibrarian();
      expect(defaults.selectedModel, 'translategemma:4b');
      expect(defaults.window.tokens, 16384);
      defaults.close();
      for (final window in TranslationWindow.values) {
        final seen = <int>[];
        final model = MockTranslation(
          window: window,
          client: MockClient((req) async {
            if (req.url.path.endsWith('/tags')) {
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
            final body = jsonDecode(req.body);
            seen.add(body['options']['num_ctx']);
            expect(body['options']['num_gpu'], 0);
            if (!body.containsKey('prompt')) {
              return http.Response(
                '{"done":true,"done_reason":"load","model":"translategemma:4b"}',
                200,
              );
            }
            return http.Response('{"response":"Wait!"}', 200);
          }),
        );
        addTearDown(model.close);
        await model.startTranslation(cpu: true);
        await model.translateJapanese('待って！' * 150, cpu: true, batch: true);
        expect(seen, [window.tokens, window.tokens, window.tokens]);
      }
    },
  );
  test('Clipping keeps the nearest lines and complete Unicode characters', () {
    const compact = TranslationWindow.compact,
        extended = TranslationWindow.extended;
    expect(
      extended.nearby(['1\n2\n3', '4\n5\n6\n7'], prior: true),
      '2\n3\n4\n5\n6\n7',
    );
    expect(extended.nearby(['1\n2\n3', '4'], prior: false), '1\n2');
    expect(
      compact.nearby(['前', '𠮷' * 140 + '終'], prior: true),
      '𠮷' * 119 + '終',
    );
    expect(
      compact.nearby(["始${'𠮷' * 140}", '後'], prior: false),
      "始${'𠮷' * 119}",
    );
    expect(
      verifyDialogue('明日', 'Prior lines = ["tomorrow"]', []),
      contains('The translation may include context.'),
    );
  });

  test('Only unambiguous reported commands need a second negative reading', () {
    final hint = DialogueRepair.forLine('行くなって言ったのに。', '')!;
    expect(hint.input, '「行くな」って言ったのに。');
    expect(hint.needsRetry('I told you to go!'), isTrue);
    expect(hint.needsRetry('But I told you not to!'), isTrue);
    expect(hint.needsRetry('I told you not to go.'), isFalse);
    expect(hint.needsRetry("Don't go!"), isFalse);
    for (final s in [
      '行ってと言った。',
      '行くなとは言わなかった。',
      'きれいだなって言った。',
      '「行くな」って言ったのに。',
      '来るなって言ったのに。\n別の人',
    ]) {
      expect(DialogueRepair.forLine(s, ''), isNull);
    }
  });
  test(
    'Omitted subjects need an adjacent explicit question and a short implicit response',
    () {
      final subject = DialogueRepair.forLine('昨日からずっと病院にいるよ。', '明日\n兄さんはどこ？')!;
      expect(subject.input, '彼は昨日からずっと病院にいるよ。');
      expect(subject.needsRetry("I've been there."), isTrue);
      expect(subject.needsRetry('At the hospital.'), isFalse);
      expect(subject.accepts('He is there.'), isTrue);
      expect(subject.accepts('I think he left.'), isFalse);
      expect(DialogueRepair.forLine('もう寝てるよ。', '妹は？')!.input, '彼女はもう寝てるよ。');
      expect(DialogueRepair.forLine('僕は家にいるよ。', '兄さんはどこ？'), isNull);
      expect(DialogueRepair.forLine('家にいるよ。', 'どこ？'), isNull);
      expect(DialogueRepair.forLine('家にいるよ。', '姉さんはどこ？\n君は？'), isNull);
    },
  );
  test('Remove only added balloon wrappers, keeping real quotes', () {
    expect(cleanBalloon('待って！', '"Wait!"'), 'Wait!');
    expect(cleanBalloon('待って！', '“Wait!”'), 'Wait!');
    expect(cleanBalloon('「待って！」', '"Wait!"'), '"Wait!"');
    expect(cleanBalloon('待ってと言った', '"Wait," she said.'), '"Wait," she said.');
    expect(cleanBalloon('待って！', '"Wait!"\n"No!"'), '"Wait!"\n"No!"');
  });
  if (!Platform.isWindows || skipWithoutManga != false) return;
  late Directory root;
  late Shelf shelf;
  late Manager manager;
  late Book book;
  late SeriesMemory memory;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('mana-memory-');
    shelf = Shelf(root);
    manager = Manager(root);
    final f = mangaSource();
    book = Book(shelf.linkDir(f.path), {
      'name': p.basename(f.path),
      'linkedPath': f.path,
      'added': 0,
      'series': 'qa',
      'issue': '1',
    });
    expect(await shelf.addLinks([book]), 1);
    await book.prepare();
    memory = SeriesMemory.open(shelf, book);
  });
  tearDown(() async {
    manager.dispose();
    await shelf.retrySharingViolation(() => root.delete(recursive: true));
  });
  void put(MemoryKind kind, String source, String target) {
    final item = MemoryEntry(kind, source, target);
    memory.entries[item.id] = item;
  }

  test(
    'Approved names clarify replies without overwriting the transcript or exact corrections',
    () async {
      put(MemoryKind.name, '葵', 'Aoi');
      put(MemoryKind.term, '東', 'East');
      expect(memory.characterName('東'), isNull);
      expect(memory.characterName('葵さん'), 'Aoi');
      expect(memory.characterName('双葉葵さん'), isNull);
      memory.honorifics = Honorifics.keep;
      expect(memory.characterName('葵さん'), 'Aoi-san');
      memory.honorifics = Honorifics.natural;
      const transcript = '葵さんはどこ？\n\n今は学校にいるよ。';
      final scan = MangaScan.plain(transcript);
      final model = Model(
        (s, _) => s.contains('どこ')
            ? 'Where is Aoi?'
            : s.startsWith('Aoiは')
            ? 'Aoi is at school.'
            : "I'm at school.",
      );
      addTearDown(model.close);
      Future<EnglishDraft> translate() => translateScan(
        scan: scan,
        memory: memory,
        model: model,
        cpu: true,
        allowed: () => true,
      );
      final draft = await translate();
      expect(draft.text, 'Where is Aoi?\n\nAoi is at school.');
      expect(draft.retried, 1);
      expect(draft.warnings, isEmpty);
      expect(scan.source, transcript);
      put(MemoryKind.phrase, '今は学校にいるよ。', 'At school.');
      expect((await translate()).text, 'Where is Aoi?\n\nAt school.');
      put(MemoryKind.phrase, transcript, 'My approved exchange.');
      expect((await translate()).text, 'My approved exchange.');
    },
  );

  test(
    'Retry fixes a dropped negative, retaining the original source',
    () async {
      final inputs = <String>[];
      final model = Model((s, _) {
        inputs.add(s);
        return s.startsWith('「')
            ? '"I told you not to go!"'
            : 'I told you to go.';
      });
      addTearDown(model.close);
      final scan = MangaScan.plain('行くなって言ったのに。');
      final draft = await translateScan(
        scan: scan,
        memory: memory,
        model: model,
        cpu: true,
        allowed: () => true,
      );
      expect(inputs, ['行くなって言ったのに。', '「行くな」って言ったのに。']);
      expect(scan.source, inputs.first);
      expect(draft.text, 'I told you not to go!');
      expect(draft.retried, 1);
      expect(draft.warnings.single, contains('who gave the warning'));
      expect(
        DialogueRepair.uncertainAttribution(
          '行くなって言ったのに。',
          'You told me not to go!',
        ),
        isTrue,
      );
      expect(
        DialogueRepair.uncertainAttribution(
          '僕が行くなって言ったのに。',
          'I told you not to go!',
        ),
        isFalse,
      );
    },
  );
  test(
    'A misleading retry cannot remove a warning at the expense of a new one',
    () async {
      final model = Model(
        (s, _) => s.startsWith('彼は')
            ? 'He is in the hospital.'
            : "I've been in the hospital since yesterday.",
      );
      addTearDown(model.close);
      final draft = await translateScan(
        scan: MangaScan.plain('昨日からずっと病院にいるよ。'),
        memory: memory,
        previous: '兄さんはどこ？',
        model: model,
        cpu: false,
        allowed: () => true,
      );
      expect(draft.retried, 1);
      expect(draft.warnings.single, contains('refers to'));
      expect(draft.text, contains('yesterday'));
    },
  );
  test(
    'Approved memory and already accurate replies need no correction',
    () async {
      put(MemoryKind.phrase, '行くなって言ったのに。', '"Stay here!"');
      final model = Model((s, _) => 'I told you not to wait.');
      addTearDown(model.close);
      final draft = await translateScan(
        scan: MangaScan(const [
          Dialogue('行くなって言ったのに。'),
          Dialogue('待つなって言ったのに。'),
        ]),
        memory: memory,
        model: model,
        cpu: false,
        allowed: () => true,
      );
      expect(draft.text, '"Stay here!"\n\nI told you not to wait.');
      expect(draft.retried, 0);
      expect(draft.recalled, 1);
      expect(model.prompts, hasLength(1));
    },
  );
  test(
    'Corrected lines survive app restart, follow series across volumes and use no model calls',
    () async {
      put(MemoryKind.phrase, 'ま た 明 日', 'See you tomorrow.');
      memory.save();
      final again = Shelf(root)..load();
      final second = again.books.single;
      second.data['issue'] = '2';
      expect(
        SeriesMemory.open(again, second).lookup('また明日'),
        'See you tomorrow.',
      );
      second.data['series'] = 'Unrelated';
      expect(SeriesMemory.open(again, second).lookup('また明日'), isNull);
      final model = Model((_, _) => throw StateError('called'));
      final job = BookTranslationJob(
        shelf,
        manager,
        book,
        pages: {0},
        recognizer: (_) async => 'また明日',
        model: model,
      );
      addTearDown(job.dispose);
      await job.run();
      expect(job.recalled, 1);
      expect(model.loads, 0);
      expect(job.saved, 1);
      expect(book.translationAt(0), 'See you tomorrow.');
      expect(model.prompts, isEmpty);
    },
  );
  test(
    'Stale edits cannot overwrite another window and clearing deletes the profile',
    () {
      final stale = SeriesMemory.open(shelf, book);
      put(MemoryKind.term, '桜', 'Sakura');
      memory.save();
      expect(stale.save, throwsFormatException);
      memory.entries.clear();
      memory.save();
      expect(memory.file.existsSync(), isFalse);
    },
  );
  test(
    'Conversation follows at most two previous pages and stops at gaps',
    () async {
      book.saveTranslatedPage(0, 'Earlier', japanese: 'oldest');
      book.saveTranslatedPage(1, 'Before', japanese: 'older\nlast');
      book.saveTranslatedPage(2, 'Now', japanese: 'recent');
      expect(priorDialogue(book, 3), 'older\nlast\nrecent');
      expect(priorDialogue(book, 4), isEmpty);
      final model = Model((s, g) => 'Hello.');
      addTearDown(model.close);
      await translateScan(
        scan: MangaScan(const [
          Dialogue('甲'),
          Dialogue('乙'),
          Dialogue('丙'),
          Dialogue('丁'),
          Dialogue('戊'),
        ]),
        memory: memory,
        model: model,
        cpu: true,
        batch: true,
        previous: priorDialogue(book, 3),
        allowed: () => true,
      );
      expect(model.prompts[1], contains('["older","last","recent","甲"]'));
      expect(model.prompts[1], contains('["丙","丁"]'));
      expect(model.prompts[1], isNot(contains('乙')));
      expect(model.prompts[1], isNot(contains('戊')));
    },
  );
  test(
    'Use longest local name and preserve honorifics and only relevant guidance',
    () {
      put(MemoryKind.name, '葵', 'Aoi');
      put(MemoryKind.name, '山田葵', 'Aoi Yamada');
      put(MemoryKind.voice, '葵', 'Speaks formally');
      put(MemoryKind.relationship, '葵', 'Older sister');
      put(MemoryKind.voice, '佐藤', 'Unrelated note');
      memory.honorifics = Honorifics.keep;
      memory.save();
      final m = SeriesMemory.open(shelf, book);
      expect(m.prepare('山田葵さん、葵くん').input, 'Aoi Yamada-san、Aoi-kun');
      m.honorifics = Honorifics.natural;
      expect(m.prepare('葵さん').input, 'Aoi');
      final hint = m.guidance('葵', '', '');
      expect(hint, contains('Speaks formally'));
      expect(hint, contains('Older sister'));
      expect(hint, isNot(contains('Unrelated note')));
    },
  );
  test(
    'Context, one targeted retry, persistent review and aligned boxes',
    () async {
      final model = Model(
        (s, context) => s.contains('今日')
            ? (context.contains('dates') ? 'Today.' : 'Fine.')
            : 'Next.',
      );
      addTearDown(model.close);
      final scan = MangaScan(const [
        Dialogue('今日です', box: Rect.fromLTWH(.6, .1, .1, .2)),
        Dialogue('明日です', box: Rect.fromLTWH(.1, .1, .1, .2)),
      ]);
      final draft = await translateScan(
        scan: scan,
        memory: memory,
        model: model,
        cpu: true,
        batch: true,
        previous: '昨日の話',
        allowed: () => true,
      );
      expect(model.prompts.first, contains('昨日の話'));
      expect(model.prompts.first, contains('明日です'));
      expect(model.prompts[1], isNot(contains('昨日の話')));
      expect(draft.text, 'Today.\n\nNext.');
      expect(draft.retried, 2);
      expect(draft.warnings.single, contains('明日'));
      expect(draft.regions.first['english'], 'Today.');
      book.saveTranslatedPage(
        1,
        draft.text,
        japanese: scan.source,
        regions: draft.regions,
        review: draft.warnings,
      );
      final restored = (Shelf(root)..load()).books.single;
      expect(restored.translationWarnings(1).single, contains('明日'));
      expect(restored.bubblesAt(1), hasLength(2));
      restored.saveTranslatedPage(1, draft.text, japanese: scan.source);
      expect(restored.translationWarnings(1), isEmpty);
    },
  );
  testWidgets(
    'Studio only learns reviewed text with explicit opt in and recalls it on another page',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1320, 1500));
      addTearDown(() => t.binding.setSurfaceSize(null));
      book.saveTranslatedPage(0, 'See you tomorrow.', japanese: 'また明日');
      await t.pumpWidget(
        MaterialApp(home: TranslationPage(shelf, manager, initialBook: book)),
      );
      Future<void> loaded() async {
        for (
          int i = 0;
          i < 150 && find.byType(TranslationCanvas).evaluate().isEmpty;
          i++
        ) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(TranslationCanvas), findsOneWidget);
        await t.pumpAndSettle();
      }

      await loaded();
      await t.tap(find.text('Advanced settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('Automatic hardware and context'));
      await t.pumpAndSettle();
      final window = find.byType(DropdownButton<TranslationWindow>);
      expect(
        t.widget<DropdownButton<TranslationWindow>>(window).value,
        TranslationWindow.extended,
      );
      await t.tap(window);
      await t.pumpAndSettle();
      await t.tap(find.text('8K context').last);
      await t.pumpAndSettle();
      expect(
        t.widget<DropdownButton<TranslationWindow>>(window).value,
        TranslationWindow.balanced,
      );
      await t.tap(find.text('Advanced settings'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'See you tomorrow!');
      await t.pumpAndSettle();
      expect(memory.file.existsSync(), isFalse);
      final check = find.textContaining('Remember corrected lines');
      expect(check, findsOneWidget);
      await t.tap(check);
      await t.pumpAndSettle();
      await t.tap(find.text('Save to this page'));
      await t.pumpAndSettle();
      expect(
        SeriesMemory.open(shelf, book).lookup('また明日'),
        'See you tomorrow!',
      );
      await t.tap(find.byTooltip('Next page'));
      await t.pump();
      await loaded();
      await t.enterText(find.byType(TextField).first, 'また明日');
      await t.pumpAndSettle();
      await t.tap(find.text('Translate to English'));
      await t.pumpAndSettle();
      expect(find.text('See you tomorrow!'), findsOneWidget);
      expect(find.textContaining('Used series memory'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'Series memory can be edited, saved and removed from a narrow studio',
    (t) async {
      await t.binding.setSurfaceSize(const Size(375, 720));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => showDialog<bool>(
                  context: c,
                  builder: (_) => MemoryDialog(
                    memory: SeriesMemory.open(shelf, book),
                    series: book.series,
                    allowed: () => true,
                  ),
                ),
                child: const Text('Open memory'),
              ),
            ),
          ),
        ),
      );
      Future<void> click(String s) async {
        await t.tap(find.text(s));
        await t.pumpAndSettle();
      }

      await click('Open memory');
      await click('Add entry');
      await t.enterText(find.byType(TextField).first, '葵');
      await t.enterText(find.byType(TextField).last, 'Aoi');
      await click('Done');
      await click('Save memory');
      expect(
        SeriesMemory.open(shelf, book).entries.values.singleOrNull,
        isNotNull,
      );
      await click('Open memory');
      await t.ensureVisible(find.byTooltip('Remove entry'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Remove entry'));
      await t.pumpAndSettle();
      await click('Save memory');
      expect(memory.file.existsSync(), isFalse);
      expect(t.takeException(), isNull);
    },
  );
}
