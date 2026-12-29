import 'package:flutter/material.dart';
import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'services.dart';
import 'local_librarian.dart';

void _note(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

void undoBatch(BuildContext context, Manager m) {
  try {
    final count = m.curation.undo();
    _note(
      context,
      count == 0
          ? 'No unchanged books available to restore.'
          : 'Restored $count books. Later edits were left alone.',
    );
  } on FormatException catch (e) {
    _note(context, e.message);
  } catch (_) {
    _note(context, 'Couldn’t save. Check access to your library.');
  }
}

Future<bool> previewBatch(
  BuildContext context,
  Manager m,
  List<ShelfChange> changes,
) async {
  if (changes.isEmpty) {
    _note(context, 'No eligible changes for this selection.');
    return false;
  }
  final checked = changes.toSet();
  var error = '';
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: Text('Review ${changes.length} books'),
            content: SizedBox(
              width: 600,
              height: 480,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Updates Mana Server labels and future imports. Your files and existing Reader entries stay as they are. You can undo the latest batch.',
                  ),
                  if (error.isNotEmpty)
                    Text(
                      error,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  CheckboxListTile(
                    value: checked.length == changes.length,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text('Select all · ${checked.length} selected'),
                    onChanged: (v) => update(() {
                      if (v!) {
                        checked.addAll(changes);
                      } else {
                        checked.clear();
                      }
                    }),
                  ),
                  const Divider(),
                  Expanded(
                    child: ListView.builder(
                      itemCount: changes.length,
                      itemBuilder: (_, i) {
                        final c = changes[i], old = m.label(c.file);
                        return CheckboxListTile(
                          controlAffinity: ListTileControlAffinity.leading,
                          value: checked.contains(c),
                          onChanged: (v) => update(() {
                            if (v!) {
                              checked.add(c);
                            } else {
                              checked.remove(c);
                            }
                          }),
                          title: Text(
                            displayTitle(c.labels.series, c.labels.issue),
                          ),
                          subtitle: Text(
                            'Was ${displayTitle(old.series, old.issue)}\n${c.file.filename}',
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: checked.isEmpty
                    ? null
                    : () {
                        try {
                          m.curation.apply(checked.toList());
                          Navigator.pop(ctx, true);
                        } on FormatException catch (e) {
                          update(() => error = e.message);
                        } catch (_) {
                          update(
                            () => error =
                                'Couldn’t save. Check access to your library.',
                          );
                        }
                      },
                child: Text('Apply ${checked.length}'),
              ),
            ],
          ),
        ),
      ) ??
      false;
}

class AutomationPage extends StatelessWidget {
  const AutomationPage(this.manager, {super.key});
  final Manager manager;
  @override
  Widget build(BuildContext context) {
    final c = manager.curation;
    void setup({bool? details, bool? link}) {
      try {
        c.configure(details: details, link: link);
      } catch (_) {
        _note(context, 'Couldn’t save these settings.');
      }
    }

    return Scaffold(
      appBar: shelfAppBar('Automatic imports'),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 670),
          child: ListenableBuilder(
            listenable: manager,
            builder: (context, _) => ListView(
              padding: const EdgeInsets.all(22),
              children: [
                Text(
                  'When a download finishes',
                  style: headline.copyWith(fontSize: 24),
                ),
                const SizedBox(height: 12),
                const Text(
                  'These rules run during scans while Mana Server is open. Enable downloads in RSS feeds or connect qBittorrent on this PC. The first qBittorrent check skips earlier downloads. Private paths are excluded.',
                ),
                const SizedBox(height: 18),
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text('Add new downloads to Mana Reader'),
                        subtitle: const Text(
                          'Link finished files on this PC and skip duplicates. Keep the download folder available for reading.',
                        ),
                        value: c.linkDownloads,
                        onChanged: manager.busy || manager.reader == null
                            ? null
                            : (v) => setup(link: v),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text('Suggest metadata from AniList'),
                        subtitle: const Text(
                          'Send new public download series titles to AniList, up to three series per scan. Review suggested names, genres and covers in Series matches before applying any changes.',
                        ),
                        value: c.suggestDetails,
                        onChanged: manager.busy
                            ? null
                            : (v) => setup(details: v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  manager.interval == 0
                      ? 'Scans are manual. Choose a schedule in Watched folders.'
                      : 'Scanning every ${manager.interval} minutes.',
                ),
                if (c.searching || manager.busy)
                  const LinearProgressIndicator(),
                if (c.notice.isNotEmpty) Text(c.notice),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('Scan now'),
                      onPressed: manager.busy || c.searching
                          ? null
                          : manager.scan,
                    ),
                    OutlinedButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => SeriesPage(manager)),
                      ),
                      child: const Text('Series matches'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Map<String, List<DesktopFile>> seriesGroups(Manager m) {
  final groups = <String, List<DesktopFile>>{};
  for (final f in m.files) {
    final name = m.label(f).series.trim();
    if (name.isNotEmpty) (groups[name] ??= []).add(f);
  }
  return groups;
}

/// Index exact keys and single character omissions. Preserve numbers so a
/// sequel or season cannot become a spelling suggestion for its predecessor.
Map<String, Set<String>> spellingPairs(Iterable<String> names) {
  final index = <String, List<String>>{};
  final pairs = <String, Set<String>>{};
  for (final name in names) {
    final key = seriesKey(name);
    if (key.isEmpty) continue;
    final digits = key.replaceAll(RegExp(r'\D'), '');
    final variants = {
      key,
      if (key.length >= 8 && key.length <= 96)
        for (int i = 0; i < key.length; i++) key.replaceRange(i, i + 1, ''),
    };
    for (final tag in variants) {
      final bucket = index['$digits/$tag'] ??= [];
      for (final other in bucket.take(12)) {
        if (other == name) continue;
        final k = seriesKey(other);
        if (k.length == key.length && key != k) {
          var diff = 0;
          for (int i = 0; i < k.length; i++) {
            if (k[i] != key[i]) diff++;
          }
          if (diff > 1) continue;
        }
        (pairs[name] ??= {}).add(other);
        (pairs[other] ??= {}).add(name);
      }
      bucket.add(name);
    }
  }
  return pairs;
}

class SeriesPage extends StatefulWidget {
  const SeriesPage(this.manager, {super.key, this.initial = ''});
  final Manager manager;
  final String initial;
  @override
  State<SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<SeriesPage> {
  Manager get m => widget.manager;
  late final query = TextEditingController(text: widget.initial);
  final selected = <String>{};
  bool unmatched = false, variants = false;
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> review(
    Map<String, List<DesktopFile>> groups,
    Set<String> names, {
    SeriesHit? hit,
  }) async {
    if (names.isEmpty) return;
    if (names.any((n) => !groups.containsKey(n))) {
      _note(
        context,
        'The list changed. Clear the selection and choose the series again.',
      );
      return;
    }
    final title = hit?.entry.name ?? names.first;
    final aliases = hit?.aliases.map(seriesKey).toSet() ?? {};
    final all = {
      ...names,
      for (final n in groups.keys)
        if (aliases.contains(seriesKey(n))) n,
    };
    final files = [for (final n in all) ...?groups[n]];
    final changes = <ShelfChange>[];
    for (final f in files) {
      final match = m.matches[f.stamp];
      if (hit != null && match != null && match.link != hit.entry.link) {
        continue;
      }
      if (hit == null && match != null && m.label(f).series != title) continue;
      if (m.label(f).series == title && hit == null) continue;
      changes.add(
        m.curation.change(
          f,
          (series: title, issue: m.label(f).issue),
          match: hit == null
              ? null
              : (link: hit.entry.link, genres: hit.entry.genres),
        ),
      );
    }
    if (await previewBatch(context, m, changes) && mounted) {
      setState(selected.clear);
      _note(context, 'Mana Server updated. Undo is available in Review.');
    }
  }

  Future<void> find(String name, Map<String, List<DesktopFile>> groups) async {
    final hit = await Navigator.push<SeriesHit>(
      context,
      MaterialPageRoute(builder: (_) => _SeriesSearch(m, name)),
    );
    if (!mounted || hit == null) return;
    if (m.curation.cachedCover(hit.entry.link) == null) {
      await m.curation.preview(hit);
    }
    if (mounted) await review(groups, {name}, hit: hit);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: shelfAppBar('Series matches'),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 850),
        child: ListenableBuilder(
          listenable: m,
          builder: (context, _) {
            final groups = seriesGroups(m);
            final pairs = spellingPairs(groups.keys);
            selected.removeWhere((name) => !groups.containsKey(name));
            final names =
                groups.keys
                    .where(
                      (name) =>
                          (!unmatched ||
                              groups[name]!.any(
                                (f) => !m.matches.containsKey(f.stamp),
                              )) &&
                          (!variants || pairs.containsKey(name)) &&
                          name.toLowerCase().contains(
                            query.text.trim().toLowerCase(),
                          ),
                    )
                    .toList()
                  ..sort();
            final suggestions = m.curation.suggestions;
            names.sort((a, b) {
              int priority(String name) =>
                  suggestions.containsKey(seriesKey(name))
                  ? 0
                  : pairs.containsKey(name)
                  ? 1
                  : 2;
              return priority(a) == priority(b)
                  ? a.compareTo(b)
                  : priority(a) - priority(b);
            });
            return ListView.builder(
              padding: const EdgeInsets.all(20),
              itemCount: names.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${groups.length} series',
                        style: headline.copyWith(fontSize: 24),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Select the name to keep first, then tick any alternate titles. Search a catalog to find translated names and genres. Review every volume before combining titles.',
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: query,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Find a series',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilterChip(
                            label: const Text('Missing matches'),
                            selected: unmatched,
                            onSelected: (v) => setState(() => unmatched = v),
                          ),
                          FilterChip(
                            label: const Text('Similar names'),
                            selected: variants,
                            onSelected: (v) => setState(() => variants = v),
                          ),
                          if (selected.isNotEmpty) ...[
                            TextButton(
                              onPressed: () => setState(selected.clear),
                              child: const Text('Clear selection'),
                            ),
                            FilledButton(
                              onPressed: selected.length < 2
                                  ? null
                                  : () => review(groups, selected),
                              child: Text('Group ${selected.length} series'),
                            ),
                          ],
                          if (m.curation.canUndo)
                            TextButton.icon(
                              icon: const Icon(Icons.undo),
                              label: const Text('Undo batch'),
                              onPressed: () => undoBatch(context, m),
                            ),
                        ],
                      ),
                      if (selected.isNotEmpty)
                        Text('Keeping “${selected.first}”'),
                      if (names.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Text('No series match these filters.'),
                        ),
                    ],
                  );
                }
                final name = names[i - 1], files = groups[name]!;
                final suggested = suggestions[seriesKey(name)];
                final matched = files
                    .where((f) => m.matches.containsKey(f.stamp))
                    .length;
                return Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Checkbox(
                          semanticLabel: 'Group $name',
                          value: selected.contains(name),
                          onChanged: (v) => setState(() {
                            if (v!) {
                              selected.add(name);
                            } else {
                              selected.remove(name);
                            }
                          }),
                        ),
                        title: Text(name),
                        subtitle: Text(
                          '${files.length} books · $matched matched',
                        ),
                        onTap: () => find(name, groups),
                        trailing: IconButton(
                          tooltip: 'Find details',
                          icon: const Icon(Icons.search),
                          onPressed: () => find(name, groups),
                        ),
                      ),
                      if (pairs[name] case final others?)
                        for (final other in others.take(2))
                          ListTile(
                            dense: true,
                            title: Text('Similar to $other'),
                            trailing: TextButton(
                              onPressed: () => review(groups, {name, other}),
                              child: const Text('Review grouping'),
                            ),
                          ),
                      if (suggested != null && matched < files.length)
                        ListTile(
                          leading: coverPreview(m, suggested),
                          title: Text(suggested.entry.name),
                          subtitle: Text(suggested.entry.genres.join(' · ')),
                          trailing: TextButton(
                            onPressed: () =>
                                review(groups, {name}, hit: suggested),
                            child: const Text('Review match'),
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    ),
  );
}

Widget coverPreview(Manager m, SeriesHit hit) {
  final bytes = m.curation.thumbnails[hit.entry.link];
  final cached = m.curation.cachedCover(hit.entry.link);
  const icon = Icon(Icons.auto_stories_outlined);
  return SizedBox(
    width: 40,
    height: 54,
    child: cached != null
        ? Image.file(
            cached,
            cacheWidth: 100,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => icon,
          )
        : bytes == null
        ? icon
        : Image.memory(
            bytes,
            fit: BoxFit.cover,
            cacheWidth: 100,
            errorBuilder: (_, _, _) => icon,
          ),
  );
}

class _SeriesSearch extends StatefulWidget {
  const _SeriesSearch(this.manager, this.name);
  final Manager manager;
  final String name;
  @override
  State<_SeriesSearch> createState() => _SeriesSearchState();
}

class _SeriesSearchState extends State<_SeriesSearch> {
  late final input = TextEditingController(text: widget.name);
  Catalog service = Catalog.aniList;
  bool busy = false;
  String note = '';
  int? pick;
  List<SeriesHit> results = [];
  final model = LocalLibrarian();
  @override
  void dispose() {
    model.close();
    input.dispose();
    super.dispose();
  }

  Future<void> run(bool rank) async {
    if (busy || input.text.trim().isEmpty) return;
    final m = widget.manager;
    setState(() {
      busy = true;
      pick = null;
      note = '';
      if (!rank) results = [];
    });
    try {
      if (rank) {
        pick = await model.rankSeries(widget.name, [
          for (final hit in results.take(6)) hit.aliases.take(3).join(' / '),
        ]);
        note = pick == null
            ? 'No confident pick. Review the options below.'
            : 'Ollama highlighted a possible match. Check the edition before applying.';
      } else {
        results = await m.curation.search(service, input.text.trim());
        if (!mounted) return;
        if (results.isEmpty) {
          note = 'No results. Try a different spelling or another service.';
        }
        setState(() {});
        for (final hit in results.take(4)) {
          if (!mounted) break;
          await m.curation.preview(hit);
          if (mounted) setState(() {});
        }
      }
    } catch (_) {
      note = rank
          ? 'Check that Ollama and the local title model are ready.'
          : 'Couldn’t search. Check your connection and account.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: shelfAppBar('Find details'),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(widget.name, style: headline.copyWith(fontSize: 22)),
            const Text(
              'Search sends the title to the selected catalog. Matching also checks alternate names in your main library.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final s in Catalog.values)
                  if (!storeBuild || s == Catalog.aniList)
                    ChoiceChip(
                      label: Text(s.label),
                      selected: s == service,
                      onSelected: busy
                          ? null
                          : (_) => setState(() {
                              service = s;
                              results = [];
                              note = '';
                              pick = null;
                            }),
                    ),
              ],
            ),
            TextField(
              controller: input,
              enabled: !busy,
              onSubmitted: (_) => run(false),
              decoration: const InputDecoration(labelText: 'Series title'),
            ),
            const SizedBox(height: 14),
            if (service == Catalog.mal &&
                widget.manager.accounts[service]?.connected != true)
              const Text(
                'Sign in through Connections → MyAnimeList account first.',
              ),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed:
                      busy ||
                          service == Catalog.mal &&
                              widget.manager.accounts[service]?.connected !=
                                  true
                      ? null
                      : () => run(false),
                  child: Text('Search ${service.label}'),
                ),
                if (results.isNotEmpty)
                  OutlinedButton(
                    onPressed: busy ? null : () => run(true),
                    child: const Text('Ask Ollama to compare'),
                  ),
              ],
            ),
            if (busy) const LinearProgressIndicator(),
            if (note.isNotEmpty) Text(note),
            for (final e in results.indexed)
              Card(
                child: ListTile(
                  selected: pick == e.$1,
                  leading: coverPreview(widget.manager, e.$2),
                  title: Text(
                    '${pick == e.$1 ? "Ollama pick · " : ""}${e.$2.entry.name}',
                  ),
                  subtitle: Text(
                    [
                      e.$2.entry.info,
                      ...e.$2.entry.genres,
                      ...e.$2.aliases
                          .where((n) => n != e.$2.entry.name)
                          .take(2),
                    ].join(' · '),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(context, e.$2),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
