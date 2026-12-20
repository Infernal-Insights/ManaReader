import 'package:path/path.dart' as p;

import 'catalog.dart';

// Only Review uses these extra rules. They never rename a book on disk or
// change how Reader imports an unreviewed file.
final _release = RegExp(
  r'\s+(?:x\d{3,5}\s+(?:Updated\s+)?(?:FAKKU|Irodori(?: Comics)?|Digital)|'
  r'\{(?:[^{}]+\.[a-z]{2,63}|[^{}]+\s+(?:scans|scanlations|translations)|r\d+)\})$',
  caseSensitive: false,
);
final _part = RegExp(
  r'\s+(part|ep(?:isode)?)\.?\s*(\d{1,4}(?:\.\d+)?)$',
  caseSensitive: false,
);
final _bracketPart = RegExp(
  r'\(part\s+(\d{1,4}|[ivx]+)\)$',
  caseSensitive: false,
);
final _range = RegExp(
  r'[\s.-](?:vol(?:ume)?|v|ch(?:apter)?|c|issue|book|#)\.?\s*#?(\d{1,4}(?:\.\d+)?)'
  r'\s*([-–~&])\s*(\d{1,4}(?:\.\d+)?)(\s*\+\s*(?:epilogue|extras?|bonus(?: chapter)?))?$',
  caseSensitive: false,
);
final _subtitle = RegExp(
  r'[\s.-](?:vol(?:ume)?|v|ch(?:apter)?|c|book)\.?\s*#?\d+(?:\.\d+)?\s+[-–—]\s+(.+)$',
  caseSensitive: false,
);

Labels reviewFilename(String filename) {
  final name = filename.replaceAllMapped(
    RegExp(r'第[ _]*(\d+(?:\.\d+)?)[ _]*([巻話])'),
    (m) => ' ${m[2] == '巻' ? 'v' : 'c'}${m[1]} ',
  );
  final original = identify(name);
  final base = p
      .basenameWithoutExtension(name)
      .replaceAll('_', ' ')
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(
        RegExp(r'\((?!part\s+[\divx]+\))[^)]*\)', caseSensitive: false),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final trimmed = base.replaceFirst(_release, '');
  var series = original.series;
  var issue = original.issue;
  if (base != trimmed && trimmed.isNotEmpty) {
    // Strip only the observed suffix. In particular, don't reinterpret a
    // newly exposed number in a title as a volume, or guess the author's name.
    final suffix = clean(base.substring(trimmed.length).replaceAll('.', ' '));
    if (series.endsWith(' $suffix')) {
      final kept = clean(series.substring(0, series.length - suffix.length));
      if (kept.isNotEmpty) series = kept;
    }
  }

  final range = _range.firstMatch(trimmed);
  final subtitle = _subtitle.firstMatch(trimmed);
  final bracketPart = _bracketPart.firstMatch(trimmed);
  final part = _part.firstMatch(trimmed);
  if (range != null && issue.isNotEmpty) {
    final start = num.parse(range[1]!);
    final end = num.parse(range[3]!);
    if (end > start && issue.endsWith(' $start')) {
      final separator = range[2] == '&' ? ' & ' : '–';
      issue = '$issue$separator$end${range[4] ?? ''}';
    }
  } else if (subtitle != null && issue.isNotEmpty && !issue.contains(' · ')) {
    // Preserve the volume's own title without splitting the series in Files.
    final title = subtitle[1]!;
    if (RegExp(r'\p{L}', unicode: true).hasMatch(title) &&
        !RegExp(
          r'^(?:digital|scan|x\d+|raw|SE\d+)$',
          caseSensitive: false,
        ).hasMatch(title)) {
      issue = '$issue · $title';
    }
  } else if (bracketPart != null && issue.isEmpty && bracketPart.start > 0) {
    final number = bracketPart[1]!;
    issue = 'Part ${int.tryParse(number) ?? number.toUpperCase()}';
  } else if (part != null && issue == '#${num.parse(part[2]!)}') {
    final marker = part[1]!;
    if (series.toLowerCase().endsWith(' ${marker.toLowerCase()}')) {
      final kept = clean(
        series.substring(0, series.length - marker.length),
      ).replaceFirst(RegExp(r'[,，:：–—]$'), '').trimRight();
      if (kept.isNotEmpty) {
        series = kept;
        final kind = marker.toLowerCase() == 'part' ? 'Part' : 'Ep.';
        issue = '$kind ${num.parse(part[2]!)}';
      }
    }
  }
  if (issue.length > 100) return original;
  return (series: series, issue: issue);
}

// Require a separate release tag and a trailing brace group. Never let a
// credit decision consume an edition, an issue marker or the whole title.
String? withoutReleaseCredit(String name, String series) {
  final credit = RegExp(r'\s+\{([^{}]{1,64})\}$').firstMatch(series);
  if (credit == null ||
      credit.start == 0 ||
      !RegExp(r'\[[^\]]+\]').hasMatch(name)) {
    return null;
  }
  final publication = RegExp(
    r'\d|\b(?:part|edition|deluxe|special|volume|vol|book|chapter|extra|bonus|omnibus|revised|uncensored|decensored|color|colour)\b',
    caseSensitive: false,
  );
  if (publication.hasMatch(credit[1]!)) return null;
  return series.substring(0, credit.start);
}

// Old reviews sometimes appended the padded chapter to the series while
// retaining it as the issue too. Match the whole original series first so a
// number that is part of a real series name stays there.
bool repeatsIssue(Labels current, Labels proposed) {
  if (current.issue.isEmpty || current.issue != proposed.issue) return false;
  final issue = RegExp(
    r'^(?:#|Ch\. |Vol\. |Book )(\d+(?:\.\d+)?)(?: · SE\d+)?$',
  ).firstMatch(current.issue);
  if (issue == null) return false;
  final tail = RegExp(
    r'^(.+?)\s+(?:(?:#|ch(?:apter)?|c|vol(?:ume)?|v|book)\.?\s*)?(\d+(?:\.\d+)?)$',
    caseSensitive: false,
  ).firstMatch(proposed.series);
  return tail != null &&
      keyFor(tail[1]!) == keyFor(current.series) &&
      num.tryParse(tail[2]!) == num.tryParse(issue[1]!);
}

// Keep this in step with checkedLocalTitle. If neither of its two edits
// is possible, the filename rules already determine the final answer.
bool needsLocalModel(String name, Labels parsed) =>
    withoutReleaseCredit(name, parsed.series) != null ||
    (parsed.series == parsed.series.toLowerCase() &&
        parsed.series.toUpperCase() != parsed.series);

/// Give the model a narrow editing role. It can recognize a leftover release
/// credit or fix lowercase text. It cannot drop real words or assign a number
/// based on an export ID, a date, a title or even a .cb7 extension.
Labels checkedLocalTitle(String name, Labels parsed, String candidate) {
  if (p.extension(name).toLowerCase() == '.txt' &&
      RegExp(
        r'^(?:read ?me|.*\blog|changelog)$',
        caseSensitive: false,
      ).hasMatch(parsed.series)) {
    return parsed;
  }
  final alternative = withoutReleaseCredit(name, parsed.series);
  final series = candidate == alternative ? candidate : parsed.series;
  final proposed = candidate.toLowerCase();
  if (series == series.toLowerCase() &&
      proposed == series &&
      RegExp(r'^\p{Lu}', unicode: true).hasMatch(candidate) &&
      candidate != candidate.toUpperCase()) {
    return (series: candidate, issue: parsed.issue);
  }
  return (series: series, issue: parsed.issue);
}
