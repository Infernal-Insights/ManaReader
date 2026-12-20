import 'dart:ui' show Rect;
import 'catalog.dart';
import 'local_librarian.dart';
import 'manga_ocr.dart';
import 'translation_memory.dart';
import 'translation_text.dart';

class EnglishDraft {
  final List<String> paragraphs = [];
  final regions = <Map<String, dynamic>>[];
  final warnings = <String>{};
  int recalled = 0, retried = 0;
  String get text => paragraphs.join('\n\n');
}

Set<String> verifyDialogue(
  String source,
  String english,
  List<String> requiredTerms,
) {
  final warnings = <String>{};
  final lower = english.toLowerCase();
  for (final value in requiredTerms) {
    if (!lower.contains(value.toLowerCase())) {
      warnings.add('Check the preferred term “$value”.');
    }
  }
  const times = {
    '今日': r'\b(today|tonight|this (morning|evening|afternoon)|nowadays)\b',
    '明日': r'\btomorrow\b',
    '昨日': r'\b(yesterday|last night)\b',
  };
  for (final entry in times.entries) {
    if (source.contains(entry.key) && !RegExp(entry.value).hasMatch(lower)) {
      warnings.add('Check the time reference ${entry.key}.');
    }
  }
  if (RegExp(r'[ぁ-ゖァ-ヺ一-鿿]{2}').hasMatch(english)) {
    warnings.add('Some Japanese may be untranslated.');
  }
  for (final match in RegExp(r'\d{2,}').allMatches(source)) {
    if (!english.contains(match[0]!)) warnings.add('Check the numbers.');
  }
  if (RegExp(
    r'(prior lines?|next lines?|professional japanese|source text|reference only|previous lines?|speaking style|current dialogue|reference context)[ :=]',
    caseSensitive: false,
  ).hasMatch(english)) {
    warnings.add('The translation may include context.');
  }
  if (source.length > 28 && english.length < source.length * .48) {
    warnings.add('The English may omit some dialogue.');
  }
  return warnings;
}

String priorDialogue(Book book, int page) {
  // Use only this volume's already-saved sources. Do not read extra pages
  // from disk or bridge a gap where a page is missing or unreadable.
  final context = <String>[];
  for (int i = page - 1; i >= 0 && i >= page - 2; i--) {
    final text = book.sourceAt(i).trim();
    if (text.isEmpty) break;
    context.insert(0, text);
  }
  return TranslationWindow.extended.nearby(context, prior: true);
}

MangaScan editableScan(String source, List<Map<String, dynamic>> regions) {
  final text = normalizeJapanese(source);
  final paragraphs = text.split('\n\n');
  if (regions.isNotEmpty && regions.length == paragraphs.length) {
    final lines = <Dialogue>[];
    for (final item in regions.indexed) {
      final r = item.$2;
      lines.add(
        Dialogue(
          paragraphs[item.$1],
          box: Rect.fromLTWH(r['x'], r['y'], r['w'], r['h']),
        ),
      );
    }
    return MangaScan(lines);
  }
  return MangaScan.plain(text);
}

Future<EnglishDraft> translateScan({
  required MangaScan scan,
  required SeriesMemory memory,
  required LocalLibrarian model,
  required bool cpu,
  required bool Function() allowed,
  bool batch = false,
  String previous = '',
  String next = '',
  Future<void> Function()? start,
  void Function(int, int)? progress,
}) async {
  if (scan.source.isEmpty || scan.source.length > maxJapanesePage) {
    throw const FormatException(
      'Enter Japanese dialogue or select a smaller section.',
    );
  }
  final draft = EnglishDraft()..warnings.addAll(scan.warnings);
  final lines = <Dialogue>[];
  for (final line in scan.lines) {
    // Keep full transcripts intact unless a correction or a clear adjacent
    // question and answer needs individual handling.
    final split = line.text.split('\n\n');
    if (line.box == null &&
        split.length <= 24 &&
        memory.lookup(line.text) == null &&
        (split.any((s) => memory.lookup(s) != null) ||
            split.indexed
                .skip(1)
                .any(
                  (item) =>
                      DialogueRepair.forLine(
                        item.$2,
                        split[item.$1 - 1],
                        knownName: memory.characterName,
                      )?.speaker ==
                      true,
                ))) {
      lines.addAll(split.map((s) => Dialogue(s)));
    } else {
      lines.add(line);
    }
  }
  bool started = false;
  void check() {
    if (!allowed()) {
      throw const FormatException(
        'The book is no longer available for translation.',
      );
    }
  }

  try {
    for (final item in lines.indexed) {
      check();
      final i = item.$1, line = item.$2;
      progress?.call(i + 1, lines.length);
      final source = line.text;
      var output = memory.lookup(source);
      if (output != null) {
        draft.recalled++;
      } else {
        final vocab = memory.prepare(source);
        if (vocab.requiredTerms.length == 1 &&
            vocab.input.trim() == vocab.requiredTerms.single) {
          output = vocab.input;
          draft.recalled++;
        } else {
          if (!started) {
            if (start != null) await start();
            started = true;
          }
          check();
          final before = model.window.nearby([
            previous,
            for (final d in lines.take(i)) d.text,
          ], prior: true);
          final after = model.window.nearby([
            for (final d in lines.skip(i + 1)) d.text,
            next,
          ], prior: false);
          final hint = vocab.input == source
              ? DialogueRepair.forLine(
                  source,
                  before,
                  knownName: memory.characterName,
                )
              : null;
          Future<String> request({
            bool retry = false,
            DialogueRepair? repair,
          }) async {
            check();
            final instructions = memory.guidance(
              source,
              retry ? '' : before,
              retry ? '' : after,
              window: model.window,
              caution: repair?.named == true
                  ? 'Keep the stated location. Do not add a possessive pronoun or guess anyone’s gender.'
                  : retry && repair == null
                  ? 'Translate every detail including dates, numbers and names. Preserve romanized names exactly.'
                  : null,
            );
            return model.translateInContext(
              repair?.input ?? vocab.input,
              instructions,
              cpu: cpu,
              batch: batch || lines.length > 1,
            );
          }

          output = await request();
          check();
          var issues = verifyDialogue(source, output, vocab.requiredTerms);
          final repair = hint?.needsRetry(output) == true ? hint : null;
          if (repair != null) issues.add(repair.warning);
          if (issues.isNotEmpty) {
            draft.retried++;
            final alternative = await request(retry: true, repair: repair);
            check();
            final revised = verifyDialogue(
              source,
              alternative,
              vocab.requiredTerms,
            );
            if (hint != null &&
                (repair != null
                    ? !hint.accepts(alternative)
                    : hint.needsRetry(alternative))) {
              revised.add(hint.warning);
            }
            if (revised.length < issues.length && issues.containsAll(revised)) {
              output = alternative;
              issues = revised;
            }
          }
          if (issues.contains('The translation may include context.')) {
            throw const FormatException(
              'Could not produce a complete translation for this page. Check the source for extra context.',
            );
          }
          output = cleanBalloon(source, output);
          if (before.isEmpty &&
              after.isEmpty &&
              DialogueRepair.uncertainAttribution(source, output)) {
            issues.add(
              'Check who gave the warning. The Japanese leaves this open.',
            );
          }
          for (final issue in issues.take(3)) {
            draft.warnings.add(
              lines.length == 1 ? issue : 'Bubble ${i + 1} · $issue',
            );
          }
        }
      }
      if (output.trim().isEmpty) {
        throw const FormatException(
          'Could not produce a complete translation for this page.',
        );
      }
      // One paragraph per box keeps review, editing and preview aligned.
      final result = line.box == null
          ? output.trim()
          : output.trim().replaceAll(RegExp(r'\n{2,}'), '\n');
      draft.paragraphs.add(result);
      if (line.box != null) draft.regions.add(line.region(result));
      if (draft.text.length > 6000) {
        throw const FormatException(
          'Could not produce a complete translation for this page within 6,000 characters. Select individual bubbles.',
        );
      }
    }
    return draft;
  } finally {
    if (!batch && started && lines.length > 1 && allowed()) {
      await model.endTranslation();
    }
  }
}
