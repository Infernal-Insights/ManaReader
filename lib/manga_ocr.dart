import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:path/path.dart' as p;
import 'translation_text.dart';

enum JapaneseLayout { page, vertical, horizontal, bubbles, rescue }

enum ScanSkip {
  noText('No readable text detected'),
  latin('Mostly Latin letters detected'),
  uncertain('Could not confirm Japanese dialogue');

  const ScanSkip(this.label);
  final String label;
}

Future<String> recognizeJapanese(
  Uint8List bytes, {
  bool allowEmpty = false,
  JapaneseLayout layout = JapaneseLayout.page,
  String? helperPath,
  void Function(Process? process)? track,
}) async {
  final helper =
      helperPath ??
      p.join(p.dirname(Platform.resolvedExecutable), 'mana_ocr.exe');
  if (!Platform.isWindows || !File(helper).existsSync()) {
    throw const FormatException(
      'Windows OCR is unavailable. Check that mana_ocr.exe is installed with Mana Reader.',
    );
  }
  final process = await Process.start(helper, [
    if (layout != JapaneseLayout.page) '--${layout.name}',
  ]);
  track?.call(process);
  final stdout = process.stdout.transform(utf8.decoder).join();
  unawaited(process.stderr.drain<void>());
  var timedOut = false;
  final timer = Timer(const Duration(seconds: 45), () {
    timedOut = true;
    process.kill();
  });
  try {
    try {
      process.stdin.add(bytes);
      await process.stdin.close();
    } on IOException {
      // If the language pack is absent the helper exits before reading.
    }
    final result = await process.exitCode;
    final lines = (await stdout).trim();
    if (timedOut) {
      throw const FormatException(
        'Text recognition timed out after 45 seconds.',
      );
    }
    if (result == 2) {
      throw const FormatException(
        'Japanese recognition is unavailable. Check the PC app installation or install Windows Japanese text recognition.',
      );
    }
    if (result != 0) {
      throw const FormatException('Text recognition failed for this page.');
    }
    if (!allowEmpty && lines.isEmpty) {
      throw const FormatException(
        'No text recognized. Paste or type the dialogue below.',
      );
    }
    return lines;
  } finally {
    track?.call(null);
    timer.cancel();
  }
}

class Dialogue {
  const Dialogue(this.text, {this.box, this.confidence = 100});
  final String text;
  final Rect? box;
  final int confidence;
  Map<String, dynamic> region(String english) => {
    'x': box!.left,
    'y': box!.top,
    'w': box!.width,
    'h': box!.height,
    'japanese': text,
    'english': english,
  };
}

class MangaScan {
  final List<Dialogue> lines;
  final bool rescued;
  final Set<String> warnings;
  final ScanSkip? skipReason;
  String get source => lines.map((x) => x.text).join('\n\n');
  MangaScan(
    this.lines, {
    this.rescued = false,
    this.warnings = const {},
    this.skipReason,
  });
  factory MangaScan.plain(String source) =>
      MangaScan([if (source.isNotEmpty) Dialogue(source)]);
}

// Read a band of overlapping balloons right-to-left. A clear horizontal
// gutter starts another row. Recursively separate columns within each band.
List<Dialogue> mangaOrder(List<Dialogue> input) {
  if (input.length < 2) return input;
  for (final row in [true, false]) {
    double start(Dialogue d) => row ? d.box!.top : -d.box!.right;
    double end(Dialogue d) => row ? d.box!.bottom : -d.box!.left;
    final sorted = input.toList()..sort((a, b) => start(a).compareTo(start(b)));
    var edge = end(sorted.first);
    var split = 0;
    double gap = row ? 0.025 : 0.014;
    for (int i = 1; i < sorted.length; i++) {
      final distance = start(sorted[i]) - edge;
      if (distance > gap) {
        gap = distance;
        split = i;
      }
      if (end(sorted[i]) > edge) edge = end(sorted[i]);
    }
    if (split > 0) {
      return [
        ...mangaOrder(sorted.sublist(0, split)),
        ...mangaOrder(sorted.sublist(split)),
      ];
    }
  }
  return input.toList()..sort((a, b) => a.box!.top.compareTo(b.box!.top));
}

int _glyphs(String s) => RegExp(r'[ぁ-ゖァ-ヺ一-鿿々]').allMatches(s).length;
int _latin(String s) => RegExp('[A-Za-z]').allMatches(s).length;
int _hiragana(String s) => RegExp(r'[ぁ-ゖ]').allMatches(s).length;

bool _mostlyLatin(String raw) =>
    _latin(raw) > 18 && _latin(raw) > _glyphs(raw) * 2;

// English lettering can produce confident but fictitious Japanese when
// forced through the Japanese-only decoder. Check for actual words after
// giving the bilingual page and ordinary bubble scans a chance.
bool _englishLettering(String raw, String blocks) {
  final words = RegExp(
    r'\b(the|and|with|this|that|what|are|was|were|but|have|has|for|from|they|she|you|your|here|just|can|will|not|how|why|his|her|there|would|could|now|about|when|who|really|out|please|don)\b',
    caseSensitive: false,
  );
  final text = '$raw\n$blocks';
  return _latin(text) >= 20 &&
      words.allMatches(text.toLowerCase()).map((m) => m[0]).toSet().length >= 3;
}

// An image-to-text decoder can guess Japanese from English lettering or
// texture. Its mean token probability alone isn't a language detector.
bool _credibleRescue(String source, int score, int jp, int kana) {
  final letters = RegExp(
    r'[ぁ-ゖァ-ヺ一-鿿々]',
  ).allMatches(source).map((m) => m[0]).toSet();
  if (letters.length < 3 ||
      kana < 2 ||
      RegExp(r'([ぁ-ゖァ-ヺ一-鿿々]{1,8})\1\1').hasMatch(source)) {
    return false;
  }
  if (jp < 5) return score >= 95 && kana >= 3;
  return score >= 85 && kana >= 3 && letters.length >= 4;
}

MangaScan selectDialogue(String raw, String blocks, {bool neural = false}) {
  final latinPage = _mostlyLatin(raw);
  final plain = latinPage || neural ? '' : cleanJapaneseOcr(raw);
  final candidates = <Dialogue>[];
  bool strong = false;
  for (final line in blocks.split('\n').take(24)) {
    final row = line.split('\t');
    if (row.length != 9) continue;
    final values = row.take(8).map(int.tryParse).whereType<int>().toList();
    if (values.length != 8) continue;
    final [x, y, w, h, width, height, confidence, vertical] = values;
    if (w < 6 ||
        h < 6 ||
        x < 0 ||
        y < 0 ||
        x + w > width ||
        y + h > height ||
        confidence < 52 ||
        confidence > 100) {
      continue;
    }
    final source = cleanJapaneseOcr(row.last);
    final kana = _hiragana(source),
        jp = _glyphs(source),
        latin = _latin(source);
    if (source.isEmpty ||
        jp < 3 ||
        latin > 3 ||
        (latin * 5 > jp &&
            !(latin == 3 && jp >= 12 && kana >= 6 && confidence >= 67)) ||
        kana < 1 ||
        source.length > 800) {
      continue;
    }
    if (vertical == 0 && confidence < 70) continue;
    if (neural) {
      if (latin != 0 || !_credibleRescue(source, confidence, jp, kana)) {
        continue;
      }
      if (latinPage && (jp < 7 || kana < 5 || confidence < 94)) continue;
    } else if (latinPage && (jp < 7 || kana < 5 || confidence < 70)) {
      continue;
    }
    final box = Rect.fromLTWH(x / width, y / height, w / width, h / height);
    if (candidates.any(
      (other) =>
          other.box!.contains(box.center) || box.contains(other.box!.center),
    )) {
      continue;
    }
    if (neural ||
        confidence >= 62 &&
            jp >= 7 &&
            kana >= 5 &&
            RegExp(r'[ぁ-ゖァ-ヺ一-鿿々ー]{4}').hasMatch(source)) {
      strong = true;
    }
    candidates.add(Dialogue(source, box: box, confidence: confidence));
  }
  final enough =
      strong ||
      (plain.isNotEmpty && _hiragana(plain) >= 4 && candidates.isNotEmpty);
  final found = candidates.fold(0, (int n, d) => n + _glyphs(d.text));
  if (!enough || found < _glyphs(plain) * .85) {
    if (plain.isEmpty || (_hiragana(plain) == 0 && _latin(raw) > 5)) {
      return MangaScan(
        [],
        skipReason: latinPage
            ? ScanSkip.latin
            : raw.isEmpty && blocks.isEmpty
            ? ScanSkip.noText
            : ScanSkip.uncertain,
      );
    }
    return MangaScan(
      [Dialogue(plain)],
      warnings: {
        if (_hiragana(plain) < 3 ||
            _latin(plain) > 2 ||
            !RegExp(r'[ぁ-ゖァ-ヺ一-鿿々ー]{4}').hasMatch(plain))
          'Check the Japanese text. The full-page scan was unclear.',
      },
    );
  }
  return MangaScan(
    mangaOrder(candidates),
    rescued: plain.isEmpty,
    warnings: {
      if (neural)
        'Manga OCR recovered possible dialogue. Check the lettering and reading order.'
      else if (plain.isEmpty)
        'Dialogue found on a second scan. Check reading order.',
      if (candidates.any((d) => d.confidence < 70 || _latin(d.text) > 0))
        'Check lettering in the less certain bubbles.',
    },
  );
}

Future<MangaScan> scanManga(
  Uint8List bytes, {
  String? helperPath,
  void Function(Process?)? track,
  bool Function()? cancelled,
}) async {
  final raw = await recognizeJapanese(
    bytes,
    allowEmpty: true,
    helperPath: helperPath,
    track: track,
  );
  if (cancelled?.call() == true) return MangaScan.plain('');
  // Background art can look like Latin text, even with clearly readable
  // Japanese inside the balloons. Check individual boxes before skipping.
  final String blocks;
  try {
    blocks = await recognizeJapanese(
      bytes,
      allowEmpty: true,
      layout: JapaneseLayout.bubbles,
      helperPath: helperPath,
      track: track,
    );
  } on FormatException {
    if (_mostlyLatin(raw) || cleanJapaneseOcr(raw).isEmpty) rethrow;
    return MangaScan(
      [Dialogue(cleanJapaneseOcr(raw))],
      warnings: {'Bubble scan unavailable. Check the full-page text.'},
    );
  }
  final scan = selectDialogue(raw, blocks);
  if (scan.lines.isNotEmpty || cancelled?.call() == true) return scan;
  if (_englishLettering(raw, blocks)) {
    return MangaScan([], skipReason: ScanSkip.latin);
  }
  final dir = p.dirname(helperPath ?? Platform.resolvedExecutable);
  // Legacy installations can still use the ordinary Windows and Tesseract
  // paths. The optional worker exits before loading weights on empty art.
  if (!File(
    p.join(dir, 'data', 'ocr', 'manga', 'onnxruntime.dll'),
  ).existsSync()) {
    return scan;
  }
  final second = await recognizeJapanese(
    bytes,
    allowEmpty: true,
    layout: JapaneseLayout.rescue,
    helperPath: helperPath,
    track: track,
  );
  if (cancelled?.call() == true || second.isEmpty) return scan;
  return selectDialogue(raw, second, neural: true);
}
