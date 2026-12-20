/// Capacity in Ollama tokens, distinct from the bounded number of dialogue
/// lines sent as reference. Keep nearby lines when either budget is reached.
enum TranslationWindow {
  compact(4096, 1, 1, 120, 120),
  balanced(8192, 3, 2, 480, 240),
  extended(16384, 6, 2, 1440, 480);

  const TranslationWindow(
    this.tokens,
    this.priorLines,
    this.nextLines,
    this.priorChars,
    this.nextChars,
  );
  final int tokens, priorLines, nextLines, priorChars, nextChars;
  String get label => '${tokens ~/ 1024}K context';

  String nearby(Iterable<String> dialogue, {required bool prior}) {
    final lines = dialogue
        .expand((s) => s.split('\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (lines.isEmpty) return '';
    final ordered = prior ? lines.reversed : lines;
    int left = prior ? priorChars : nextChars;
    final result = <String>[];
    for (final line in ordered.take(prior ? priorLines : nextLines)) {
      if (left <= 0) break;
      final chars = line.runes.toList();
      final piece = chars.length <= left
          ? line
          : String.fromCharCodes(
              prior ? chars.skip(chars.length - left) : chars.take(left),
            );
      result.add(piece);
      left -= piece.runes.length + 1;
    }
    return (prior ? result.reversed : result).join('\n');
  }
}
