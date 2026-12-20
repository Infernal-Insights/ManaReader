/// Common to the single-page editor and background processing. OCR fragments
/// must never turn a page of English lettering into invented dialogue.
final _jp = RegExp(r'[ぁ-ゖァ-ヺ一-鿿々]');
final _latin = RegExp(r'[a-zA-Z]');
final _pair = RegExp(r'[ぁ-ゖァ-ヺ一-鿿々][ぁ-ゖァ-ヺ一-鿿々ー]');
String normalizeJapanese(String input) {
  return input
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r'[\x00-\x09\x0b-\x1f\u200b\ufeff]'), ' ')
      .split('\n')
      .map(
        (line) => line
            .trim()
            .replaceAll(RegExp(r'[ \u3000]+'), ' ')
            .replaceAll(
              RegExp(r'(?<=[ぁ-ゖァ-ヺ一-鿿々ー]) (?=[ぁ-ゖァ-ヺ一-鿿々ー。、？！])'),
              '',
            ),
      )
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      // A vertical run sometimes arrives with one character per line.
      // Preserve paragraph gaps, multi-character lines and speaker changes.
      .replaceAllMapped(
        RegExp(
          r'^(?:[ぁ-ゖァ-ヺ一-鿿々ー]\n){1,}[ぁ-ゖァ-ヺ一-鿿々ー](?:\n[。、？！…])?(?=\n|$)',
          multiLine: true,
        ),
        (match) => match[0]!.replaceAll('\n', ''),
      )
      .trim();
}

bool hasJapaneseDialogue(String raw) {
  final source = normalizeJapanese(raw);
  final count = _jp.allMatches(source).length;
  final latin = _latin.allMatches(source).length;
  if (count < 2 || latin > count * 2) return false;
  if (count < 5 && latin > 0) return false;
  if (!_pair.hasMatch(source.replaceAll('\n', ''))) return false;
  // A repeated glyph alone is often a texture in the art.
  if (_jp.allMatches(source).map((m) => m[0]).toSet().length == 1 &&
      !RegExp(r'[!?？！…。]').hasMatch(source)) {
    return false;
  }
  return true;
}

String cleanJapaneseOcr(String raw) {
  final text = normalizeJapanese(raw);
  if (!hasJapaneseDialogue(text)) return '';
  final paragraphs = <String>[];
  for (final block in text.split('\n\n')) {
    if (!_jp.hasMatch(block)) continue;
    final lines = block
        .split('\n')
        .where(
          (line) =>
              _jp.hasMatch(line) ||
              RegExp(r'^[0-9０-９「」『』…!?！？。、〜ー・]+$').hasMatch(line),
        )
        .toList();
    if (lines.isNotEmpty) paragraphs.add(lines.join('\n'));
  }
  final cleaned = paragraphs.join('\n\n');
  return hasJapaneseDialogue(cleaned) ? cleaned : '';
}

const maxJapanesePage = 12000;

/// Split on dialogue boundaries before falling back to a character boundary.
/// No code point, including supplementary CJK characters, is cut in half.
List<String> dialogueChunks(String input, {int limit = 460}) {
  if (limit < 2) throw ArgumentError.value(limit, 'limit');
  var rest = normalizeJapanese(input);
  final chunks = <String>[];
  while (rest.length > limit) {
    var at = limit;
    for (final mark in [
      RegExp(r'\n\n'),
      RegExp(r'[。！？!?」』\n]'),
      RegExp(r'[、，, ]'),
    ]) {
      final split =
          mark.allMatches(rest.substring(0, limit)).lastOrNull?.end ?? 0;
      if (split > 0 && split >= limit ~/ 3) {
        at = split;
        break;
      }
    }
    if ((rest.codeUnitAt(at - 1) & 0xfc00) == 0xd800) at--;
    final piece = rest.substring(0, at).trim();
    if (piece.isNotEmpty) chunks.add(piece);
    rest = rest.substring(at).trimLeft();
  }
  if (rest.isNotEmpty) chunks.add(rest);
  return chunks;
}

bool usableTranslation(String source, String result) {
  if (result.isEmpty || result.length > 6000 || !_latin.hasMatch(result)) {
    return false;
  }
  if (_jp.hasMatch(source) && result.trim() == source.trim()) return false;
  final japanese = _jp.allMatches(result).length;
  if (japanese > 3 && japanese * 2 > _latin.allMatches(result).length) {
    return false;
  }
  // Catch a stuck decoder without rejecting brief repeated exclamations.
  if (result.length > 160 &&
      RegExp(r'(.{8,64}?)\1{6,}', dotAll: true).hasMatch(result)) {
    return false;
  }
  return true;
}

/// A second reading of one line for the local translator. Never applied to
/// the stored transcript, exact memory matches or already-correct drafts.
class DialogueRepair {
  const DialogueRepair(
    this.input,
    this.warning,
    this.expected, {
    this.speaker = false,
    this.named = false,
  });
  final bool speaker, named;
  final String input, warning;
  final RegExp expected;

  // A bare "I told you not to!" drops the verb in an explicit command.
  static final _droppedAction = RegExp(
    r'''\bnot to[.?!…\s"”]*$''',
    caseSensitive: false,
  );

  bool accepts(String english) =>
      expected.hasMatch(english) &&
      !(named && _thirdPerson.hasMatch(english)) &&
      (speaker
          ? !_participants.hasMatch(english)
          : !_droppedAction.hasMatch(english));

  // A dictionary-form verb + な + reported speech. Restrict this to single
  // commands and affirmative reporting verbs, excluding adjective endings,
  // double negatives, explicit quotations and multi-speaker transcripts.
  static final _command = RegExp(
    r'^([ぁ-ゖァ-ヺ一-鿿々ー]{1,32}[うくぐすつぬぶむる]な)(って|と)((?:言|い)った(?:のに|だろう?|じゃないか|よね|よ|んだ|んだよ)?[。…！!？?]*)$',
  );
  static final _negative = RegExp(
    r"\b(not|never|no|don['’]t|mustn['’]t|shouldn['’]t|wasn['’]t|weren['’]t|stay (?:still|away|put|out)|stop|avoid|keep (?:away|out|still|quiet))\b",
    caseSensitive: false,
  );
  // Only use a directly preceding question with one identifiable subject.
  // A bare yes/no, new subject, other person, or change of scene is ambiguous.
  static final _question = RegExp(
    r'^([ぁ-ゖァ-ヺ一-鿿々ー]{1,32})は(どこ(?:にいる|ですか)?|いつ(?:戻る|帰る|帰ってくる))?[？?]+$',
  );
  static final _relative = RegExp(
    r'^(?:お?(?:兄|姉|父|母)(?:さん|ちゃん|様|さま)?|妹|弟|彼女|彼)$',
  );
  static final _answer = RegExp(
    r'^(?:(?:今朝|昨日|今日|明日|今|朝|夕方|さっき|昼|夜)(?:から|も|は)?[、,]?)?(?:ずっと|まだ|もう)?(?:(?:病院|図書館|学校|家|部屋|会社|駅|教室|職員室|店|公園|外|そこ|ここ)(?:にい(?:る|ます)|で(?:待って|勉強して)(?:る|いる|います))|寝て(?:る|いる|います)|(?:帰ってくる|戻る|帰る))(?:よ|よね|んだ|んだよ)?[。！!…]*$',
  );
  static final _participants = RegExp(
    r'\b(i|me|my|we|us|our|you|your)\b',
    caseSensitive: false,
  );
  static final _thirdPerson = RegExp(
    r'\b(he|she|him|her|his|hers|they|them|their|theirs)\b',
    caseSensitive: false,
  );
  static final _female = RegExp('姉|母|妹|彼女');

  // On an isolated warning the grammar can encode the command but omit
  // both participants. A fluent choice of direction isn't proof of it.
  static bool uncertainAttribution(String source, String english) =>
      _command.hasMatch(source) &&
      !RegExp('私|僕|俺|君|お前|あなた|彼|あたし|は|が|に言').hasMatch(source) &&
      RegExp(
        r'\b(i told you|you told me|i warned you|you warned me)\b',
        caseSensitive: false,
      ).hasMatch(english);

  static DialogueRepair? forLine(
    String source,
    String before, {
    String? Function(String)? knownName,
  }) {
    final command = _command.firstMatch(source);
    if (command != null) {
      // Keep the reporting particle. When both verbs mean "say", separate
      // them with the formal quotative comma to avoid swallowing the first.
      final order = command[1]!;
      final clarified = order.endsWith('言うな') || order.endsWith('いうな')
          ? '$order、と${command[3]}'
          : '「$order」${command[2]}${command[3]}';
      return DialogueRepair(
        clarified,
        'Check whether the warning lost its negative meaning.',
        _negative,
      );
    }
    if (before.isEmpty || !_answer.hasMatch(source)) return null;
    final q = _question.firstMatch(before.trim().split('\n').last.trim());
    if (q == null) return null;
    final returning = RegExp('帰る|帰ってくる|戻る').hasMatch(source);
    if (q[2] != null && q[2]!.startsWith('いつ') != returning) return null;
    final name = knownName?.call(q[1]!);
    if (name != null) {
      if (!RegExp(
        r"^[\p{L}][\p{L} .’'-]{0,49}$",
        unicode: true,
      ).hasMatch(name)) {
        return null;
      }
      // Supply the name without inferring gender. A sentence-final よ on
      // 待ってる often makes 4B invent a person being waited for.
      final reply = source
          .replaceFirst(RegExp(r'待ってるよ。?$'), '待ってる。')
          .replaceFirst(RegExp(r'帰るよ。?$'), '帰ります。');
      return DialogueRepair(
        '$nameは$reply',
        'Check who the reply refers to.',
        RegExp(
          '(?<![a-z])${RegExp.escape(name)}(?![a-z])',
          caseSensitive: false,
        ),
        speaker: true,
        named: true,
      );
    }
    if (!_relative.hasMatch(q[1]!)) return null;
    final female = _female.hasMatch(q[1]!);
    return DialogueRepair(
      '${female ? "彼女" : "彼"}は$source',
      'Check who the reply refers to.',
      RegExp(female ? r'\b(she|her)\b' : r'\b(he|him)\b', caseSensitive: false),
      speaker: true,
    );
  }

  bool needsRetry(String answer) => !speaker
      ? !accepts(answer)
      : _participants.hasMatch(answer) ||
            (_thirdPerson.hasMatch(answer) &&
                (named || !expected.hasMatch(answer)));
}

/// Drop a single pair of wrapper quotes generated for a whole balloon.
/// Preserve quotes in the source, multi-line exchanges and attributed speech.
String cleanBalloon(String japanese, String text) {
  if (japanese.contains(RegExp(r'["「」『』“”\n]'))) return text;
  final quotes = RegExp(r'^(?:"([^"\n]+)"|“([^“”\n]+)”)$').firstMatch(text);
  if (quotes == null) return text;
  final inner = (quotes[1] ?? quotes[2]!).trim();
  return inner.isEmpty ? text : inner;
}
