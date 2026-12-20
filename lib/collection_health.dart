import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'curation_page.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'formats.dart';

typedef Finding = ({String title, String reason, List<DesktopFile> files});

List<Finding> reviewNumbers(
  List<DesktopFile> files,
  Labels Function(DesktopFile) label,
) {
  final runs = <String, Map<int, List<DesktopFile>>>{};
  final ends = <DesktopFile, int>{};
  final byIssue = <String, List<DesktopFile>>{};
  final result = <Finding>[];
  final numbered = RegExp(
    r'^(Vol\.|Book|Ch\.|Ep\.|Part|#)\s*(\d+)(?:\s*[-–]\s*(\d+))?(?:\s*·\s*(SE\d+|.+))?$',
    caseSensitive: false,
  );
  for (final file in files) {
    final entry = label(file);
    final matches = numbered.firstMatch(entry.issue);
    if (entry.series.trim().isEmpty) continue;
    final ext = p.extension(file.filename).toLowerCase();
    final kind =
        documentExtensions.contains(ext) || ext == '.txt' || ext == '.epub'
        ? 'text'
        : 'pages';
    final issue = issueIdentity(entry);
    if (issue != null) (byIssue['$kind/$issue'] ??= []).add(file);
    if (matches == null) continue;
    final number = int.tryParse(matches[2]!);
    if (number == null) continue;
    final end = int.tryParse(matches[3] ?? '') ?? number;
    if (end < number) continue;
    ends[file] = end;
    final suffix = matches[4]?.toLowerCase() ?? '';
    final edition = RegExp(r'^se\d+$').hasMatch(suffix) ? suffix : '';
    final id =
        '${keyFor(entry.series)}/${matches[1]!.toLowerCase()}/$edition/$kind';
    ((runs[id] ??= {})[number] ??= []).add(file);
  }
  for (final items in byIssue.values.where((v) => v.length > 1)) {
    final book = label(items.first);
    result.add((
      title: '${book.series} · ${book.issue}',
      reason: 'Same number · check the edition',
      files: items,
    ));
  }
  for (final run in runs.values) {
    int? prior;
    DesktopFile? last;
    for (final number in run.keys.toList()..sort()) {
      final items = run[number]!;
      final book = label(items.first);
      if (prior != null && number - prior > 1) {
        final gap = number == prior + 2
            ? '${prior + 1}'
            : '${prior + 1}–${number - 1}';
        result.add((
          title: book.series,
          reason:
              'Possible gap · $gap between ${label(last!).issue} and ${book.issue}',
          files: [last, items.first],
        ));
      }
      for (final f in items) {
        if (prior == null || ends[f]! > prior) {
          prior = ends[f];
          last = f;
        }
      }
    }
  }
  return result;
}

Future<Uint8List> visualSample(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (w, h) {
      if (w * h > 32000000 || w > 24000 || h > 24000 || w < 16 || h < 16) {
        throw const FormatException('Unsupported sample size.');
      }
      return const ui.TargetImageSize(width: 128, height: 128);
    },
  );
  try {
    final page = (await codec.getNextFrame()).image;
    try {
      final rgba = (await page.toByteData())!;
      // Average areas rather than individual pixels. Re-encoding a halftone
      // screen or changing its resolution can move every dot by a pixel.
      final blocks = List.filled(256, 0);
      for (int y = 0; y < 128; y++) {
        for (int x = 0; x < 128; x++) {
          final j = (y * 128 + x) * 4;
          blocks[(y ~/ 8) * 16 + x ~/ 8] +=
              rgba.getUint8(j) * 3 +
              rgba.getUint8(j + 1) * 6 +
              rgba.getUint8(j + 2);
        }
      }
      final sample = Uint8List.fromList([for (final n in blocks) n ~/ 640]);
      return sample;
    } finally {
      page.dispose();
    }
  } finally {
    codec.dispose();
  }
}

bool _informative(Uint8List a) {
  var contrast = 0;
  for (int i = 1; i < a.length; i++) {
    if (i % 16 != 0 && (a[i] - a[i - 1]).abs() > 18) contrast++;
  }
  return contrast >= 24;
}

bool _closePages(Uint8List a, Uint8List b) {
  var distance = 0;
  for (int i = 0; i < a.length; i++) {
    distance += (a[i] - b[i]).abs();
    if (distance > 8 * a.length) return false;
  }
  return true;
}

Future<List<Uint8List>> visualSamples(
  String path,
  bool Function() cancel,
) async {
  final names = await Isolate.run(() => scan(path).pages);
  final samples = <Uint8List>[];
  if (names.length < 3) return samples;
  for (final i in [1, 2, 3]) {
    if (cancel()) return [];
    final name = names[names.length * i ~/ 4];
    final bytes = await Isolate.run(() => extract(path, name, bounded: true));
    samples.add(await visualSample(bytes));
  }
  return samples;
}

bool sameArtwork(List<Uint8List> a, List<Uint8List> b) {
  if (a.length != 3 || b.length != 3) return false;
  // A matched blank page is neutral. Require at least two different,
  // detailed pages and reject a mismatch anywhere in the sample.
  Uint8List? first;
  var distinct = false;
  for (int i = 0; i < 3; i++) {
    if (!_closePages(a[i], b[i])) return false;
    if (!_informative(a[i]) || !_informative(b[i])) continue;
    first ??= a[i];
    if (!_closePages(first, a[i])) distinct = true;
  }
  return distinct;
}

int identicalBytes(List<Finding> findings) => findings
    .where((g) => g.title == 'Identical files')
    .fold(0, (sum, g) => sum + g.files.first.size * (g.files.length - 1));

Future<List<Finding>> findDuplicates(
  List<DesktopFile> files, {
  bool visual = false,
  void Function(DesktopFile file, String reason)? onSkip,
  void Function(int checked, int total)? artworkProgress,
  required bool Function() cancelled,
  required void Function(int checked, int skipped) progress,
}) async {
  final sameSize = <int, int>{};
  final candidates = <String, List<DesktopFile>>{};
  final byCount = <int, List<DesktopFile>>{};
  final exact = <String, List<DesktopFile>>{};
  final groups = <Finding>[];
  final pages = <String, List<DesktopFile>>{};
  final byFile = <String, String>{};
  var checked = 0, skipped = 0;
  for (final f in files) {
    sameSize.update(f.size, (n) => n + 1, ifAbsent: () => 1);
  }
  bool stable(DesktopFile f) {
    final stat = File(f.path).statSync();
    return stat.type == FileSystemEntityType.file &&
        stat.size == f.size &&
        stat.modified.millisecondsSinceEpoch == f.modified;
  }

  for (final file in files) {
    if (cancelled()) return [];
    try {
      if (!stable(file)) throw const FileSystemException();
      final path = file.path;
      if (sameSize[file.size]! > 1) {
        final digest = (await sha256.bind(File(path).openRead()).first)
            .toString();
        if (!stable(file)) throw const FileSystemException();
        (exact[digest] ??= []).add(file);
        byFile[path] = digest;
        if (exact[digest]!.length > 1) continue;
      }
      if (['.cbz', '.zip'].contains(p.extension(path).toLowerCase())) {
        final key = await Isolate.run(() => pageFingerprint(path, false));
        if (visual) {
          final count = int.parse(key.split('/').first);
          if (count >= 3) (byCount[count] ??= []).add(file);
        }
        (candidates[key] ??= []).add(file);
      }
    } catch (error) {
      onSkip?.call(
        file,
        error is FileSystemException
            ? 'File changed or is inaccessible'
            : 'Unreadable or incomplete archive directory',
      );
      skipped++;
    } finally {
      progress(++checked, skipped);
    }
  }
  for (final list in exact.values.where((v) => v.length > 1)) {
    groups.add((
      title: 'Identical files',
      reason: 'Matching file contents · keep the copy in your preferred folder',
      files: list,
    ));
  }
  for (final list in candidates.values.where((v) => v.length > 1)) {
    for (final f in list) {
      if (cancelled()) return [];
      try {
        final path = f.path;
        final hash = await Isolate.run(() => pageFingerprint(path, true));
        if (!stable(f)) throw const FileSystemException();
        (pages[hash] ??= []).addAll(exact[byFile[path]] ?? [f]);
      } catch (_) {
        onSkip?.call(f, 'Couldn’t verify every page');
        progress(checked, ++skipped);
      }
    }
  }
  for (final list in pages.values.where((v) => v.length > 1)) {
    if (list.every(
      (f) =>
          byFile[f.path] != null && byFile[f.path] == byFile[list.first.path],
    )) {
      continue;
    }
    list.sort((a, b) => a.size.compareTo(b.size));
    groups.add((
      title: 'Identical pages',
      reason:
          'Same artwork in reading order · smallest first. Compare metadata before choosing.',
      files: list,
    ));
  }
  if (visual) {
    final redundant = {
      for (final g in groups)
        for (final f in g.files.skip(1)) f.path,
    };
    final sets = [
      for (final items in byCount.values.where((v) => v.length > 1))
        items.where((f) => !redundant.contains(f.path)).toList(),
    ]..removeWhere((items) => items.length < 2);
    final total = sets.fold<int>(0, (n, v) => n + v.length);
    var done = 0;
    if (total > 0) artworkProgress?.call(0, total);
    for (final candidates in sets) {
      final compared = <({List<Uint8List> samples, List<DesktopFile> books})>[];
      for (final f in candidates) {
        if (cancelled()) return [];
        try {
          final samples = await visualSamples(f.path, cancelled);
          if (!stable(f)) throw const FileSystemException();
          if (samples.isEmpty) continue;
          final match = compared
              .where((row) => sameArtwork(row.samples, samples))
              .firstOrNull;
          if (match == null) {
            compared.add((samples: samples, books: [f]));
          } else {
            match.books.add(f);
          }
        } catch (_) {
          onSkip?.call(f, 'Couldn’t compare the sample pages');
          progress(checked, ++skipped);
        } finally {
          artworkProgress?.call(++done, total);
        }
      }
      for (final row in compared.where((g) => g.books.length > 1)) {
        groups.add((
          title: 'Similar artwork',
          reason:
              'Same page count and three similar samples. Compare translations and editions before deciding.',
          files: row.books,
        ));
      }
    }
  }
  return groups;
}

String _size(int bytes) => bytes < 1024
    ? '$bytes B'
    : bytes < 1048576
    ? '${(bytes / 1024).toStringAsFixed(1)} KiB'
    : '${(bytes / 1048576).toStringAsFixed(1)} MiB';

class CollectionHealth extends StatefulWidget {
  const CollectionHealth(this.manager, {super.key});
  final Manager manager;
  @override
  State<CollectionHealth> createState() => _CollectionHealthState();
}

class _CollectionHealthState extends State<CollectionHealth> {
  late List<DesktopFile> entries = widget.manager.files.toList();
  late List<Finding> numbers = reviewNumbers(entries, widget.manager.label);
  late int seriesCount = seriesGroups(widget.manager).length;
  late int missingCount = countMissing();
  int countMissing() => {
    for (final f in entries)
      if (widget.manager.matches[f.stamp] == null)
        widget.manager.label(f).series,
  }.length;
  bool compareArtwork = false;
  int filter = 0;
  @override
  void initState() {
    super.initState();
    widget.manager.addListener(reload);
  }

  void reload() {
    if (!mounted) return;
    final current = widget.manager.files;
    final changed =
        current.length != entries.length ||
        current.indexed.any((e) => entries[e.$1].stamp != e.$2.stamp);
    setState(() {
      if (changed) {
        stop = true;
        matches = null;
        problems.clear();
        skipped = 0;
        entries = current.toList();
        filter = 0;
      }
      numbers = reviewNumbers(entries, widget.manager.label);
      seriesCount = seriesGroups(widget.manager).length;
      missingCount = countMissing();
    });
  }

  @override
  void dispose() {
    widget.manager.removeListener(reload);
    super.dispose();
  }

  List<Finding>? matches;
  final problems = <DesktopFile, String>{};
  bool running = false, stop = false;
  int checked = 0, skipped = 0, compared = 0, candidates = 0;
  Future<void> check() async {
    setState(() {
      stop = false;
      running = true;
      problems.clear();
      checked = skipped = compared = candidates = 0;
    });
    final found = await findDuplicates(
      entries,
      visual: compareArtwork,
      onSkip: (file, reason) {
        if (!stop && mounted) problems[file] = reason;
      },
      artworkProgress: (i, n) {
        if (mounted && !stop) {
          setState(() {
            compared = i;
            candidates = n;
          });
        }
      },
      cancelled: () => stop || !mounted,
      progress: (i, n) {
        if (mounted && !stop) {
          setState(() {
            checked = i;
            skipped = n;
          });
        }
      },
    );
    if (mounted) {
      setState(() {
        running = false;
        if (!stop) matches = found;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gaps = numbers
        .where((f) => f.reason.startsWith('Possible gap'))
        .toList();
    final editions = numbers
        .where((f) => !f.reason.startsWith('Possible gap'))
        .toList();
    final findings = switch (filter) {
      1 => gaps,
      2 => editions,
      3 => matches ?? <Finding>[],
      _ => [...?matches, ...numbers],
    };
    return Scaffold(
      appBar: shelfAppBar('Collection review'),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: ListView.builder(
              padding: const EdgeInsets.all(22),
              itemCount: 1 + findings.length,
              itemBuilder: (c, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${entries.length} books · $seriesCount series',
                        style: headline.copyWith(fontSize: 23),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final item in [
                            'All checks',
                            '${gaps.length} gaps',
                            '${editions.length} repeated numbers',
                            if (matches != null)
                              '${matches!.length} duplicate groups',
                          ].indexed)
                            ChoiceChip(
                              label: Text(item.$2),
                              selected: filter == item.$1,
                              onSelected: (_) =>
                                  setState(() => filter = item.$1),
                            ),
                        ],
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.auto_stories_outlined),
                        label: Text(
                          'Review series · $missingCount missing catalog details',
                        ),
                        onPressed: running
                            ? null
                            : () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => SeriesPage(widget.manager),
                                ),
                              ),
                      ),
                      if (matches != null)
                        Text(
                          '${_size(identicalBytes(matches!))} in extra identical copies',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      const SizedBox(height: 10),
                      const Text(
                        'Scan this PC for identical files and repacked CBZ or ZIP books. No files are changed.',
                      ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: compareArtwork,
                        title: const Text('Also look for recompressed artwork'),
                        subtitle: const Text(
                          'Slower. Compares three pages of comics with matching page counts. Visual matches are only suggestions.',
                        ),
                        onChanged: running
                            ? null
                            : (v) => setState(() => compareArtwork = v!),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.icon(
                            icon: Icon(
                              running
                                  ? Icons.stop_rounded
                                  : Icons.find_in_page_outlined,
                            ),
                            label: Text(
                              running
                                  ? (stop ? 'Stopping…' : 'Stop scan')
                                  : 'Find duplicates',
                            ),
                            onPressed: running
                                ? (stop
                                      ? null
                                      : () => setState(() => stop = true))
                                : entries.isEmpty
                                ? null
                                : check,
                          ),
                          if (running)
                            Text(
                              candidates > 0
                                  ? 'Artwork · $compared of $candidates'
                                  : checked == entries.length
                                  ? 'Comparing pages…'
                                  : '$checked of ${entries.length} checked',
                            ),
                          if (matches != null && !running)
                            Text('${matches!.length} duplicate groups'),
                          if (skipped > 0)
                            Text('$skipped unreadable or changed'),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (!running && problems.isNotEmpty)
                        ExpansionTile(
                          title: const Text('Files to check'),
                          subtitle: const Text(
                            'Check the source or try opening the book in Reader.',
                          ),
                          children: [
                            for (final e in problems.entries)
                              ListTile(
                                title: Text(e.key.filename),
                                subtitle: SelectableText(
                                  '${e.value}\n${e.key.path}',
                                ),
                              ),
                          ],
                        ),
                      if (running)
                        LinearProgressIndicator(
                          value: candidates > 0
                              ? compared / candidates
                              : checked < entries.length
                              ? checked / entries.length
                              : null,
                        ),
                    ],
                  );
                }
                final f = findings[i - 1];
                return Card(
                  child: ExpansionTile(
                    key: ValueKey((f.title, f.reason, f.files.first.stamp)),
                    title: Text(f.title),
                    subtitle: Text(f.reason),
                    children: [
                      for (final item in f.files)
                        ListTile(
                          title: Text(item.filename),
                          subtitle: SelectableText(item.path),
                          trailing: Text(_size(item.size)),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
