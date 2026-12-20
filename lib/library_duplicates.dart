import 'package:flutter/material.dart';
import 'brand.dart';
import 'catalog.dart';

typedef DuplicateGroup = ({List<Book> books, bool verified, String reason});

bool _personal(Book b) =>
    b.done ||
    b.touched > 0 ||
    b.index > 0 ||
    b.stars > 0 ||
    b.data['favorite'] == true ||
    b.data['customLabels'] == true ||
    b.data['catalogLink'] != null ||
    b.data['translations'] != null ||
    b.data['coverIndex'] != null ||
    b.data['customCover'] != null ||
    (b.data['bookmarks'] as List?)?.isNotEmpty == true ||
    b.data['wifiOwner'] != null ||
    b.data['textPosition'] != null ||
    b.data['stripPosition'] != null;

int _preference(Book a, Book b) {
  if (_personal(a) != _personal(b)) return _personal(a) ? -1 : 1;
  if (a.touched != b.touched) return b.touched.compareTo(a.touched);
  if (a.linked != b.linked) return a.linked ? 1 : -1;
  if (a.format != b.format) {
    if (a.format == 'CBZ') return -1;
    if (b.format == 'CBZ') return 1;
  }
  return a.path.length.compareTo(b.path.length);
}

Future<List<DuplicateGroup>> reviewLibrary(List<Book> books) async {
  final paths = {for (final b in books) b.path: b};
  final repeated = await DuplicateIndex().compare(books.map(locationOf));
  final confirmed = <String, List<Book>>{};
  final byIssue = <String, List<Book>>{};
  for (final b in books) {
    final match = repeated[b.path];
    if (match != null) {
      (confirmed[match.original] ??= [paths[match.original]!]).add(b);
    } else if (issueIdentity((series: b.series, issue: b.issue))
        case final key?) {
      (byIssue[key] ??= []).add(b);
    }
  }
  return [
    for (final group in confirmed.values)
      (
        books: group..sort(_preference),
        verified: true,
        reason: group.every((b) => repeated[b.path]?.sameFile != false)
            ? 'Identical files'
            : 'Same pages in the same order',
      ),
    for (final group in byIssue.values)
      if (group.length > 1)
        (
          books: group..sort(_preference),
          verified: false,
          reason: 'Same series and number · check the edition',
        ),
  ];
}

/// Run a fresh, uncached comparison after the removal prompt. If the user
/// moved, edited or disconnected the remaining file, do not remove the extra.
class DuplicateRemoval {
  DuplicateRemoval(this.books, this.groups);
  final List<Book> books;
  final List<DuplicateGroup> groups;
  Future<bool> stillSafe(Shelf shelf) async {
    final current = shelf.books.toSet();
    final targets = books.toSet();
    final toCheck = <Book>[];
    for (final group in groups.where((g) => g.books.any(targets.contains))) {
      if (!group.verified ||
          group.books.every(targets.contains) ||
          group.books.any((b) => !current.contains(b) || b.reading)) {
        return false;
      }
      toCheck.addAll(group.books);
    }
    if (toCheck.isEmpty || !toCheck.toSet().containsAll(targets)) return false;
    final match = await DuplicateIndex().compare(toCheck.map(locationOf));
    final kept = {
      for (final b in toCheck)
        if (!targets.contains(b)) match[b.path]?.original ?? b.path,
    };
    return toCheck.every((b) => shelf.books.contains(b) && !b.reading) &&
        targets.every((b) => kept.contains(match[b.path]?.original ?? b.path));
  }
}

class LibraryDuplicates extends StatefulWidget {
  const LibraryDuplicates(this.shelf, {super.key, this.visible});
  final Shelf shelf;
  final bool Function(Book)? visible;
  @override
  State<LibraryDuplicates> createState() => _LibraryDuplicatesState();
}

class _LibraryDuplicatesState extends State<LibraryDuplicates> {
  final checked = <Book>{};
  late Future<List<DuplicateGroup>> scan;
  bool possible = false;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  void refresh() {
    checked.clear();
    scan = reviewLibrary(
      widget.shelf.books.where((b) => widget.visible?.call(b) ?? true).toList(),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Find duplicates')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 790),
          child: FutureBuilder<List<DuplicateGroup>>(
            future: scan,
            builder: (context, state) {
              if (state.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: () => setState(refresh),
                    child: const Text('Check file access and retry'),
                  ),
                );
              }
              if (state.connectionState != ConnectionState.done) {
                return const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('Comparing files and comic pages…'),
                    ],
                  ),
                );
              }
              final groups = state.data!;
              final verified = groups.where((g) => g.verified).toList();
              final others = groups.where((g) => !g.verified).toList();
              final canSelect = [
                for (final g in verified)
                  for (final b in g.books.skip(1))
                    if (b.linked &&
                        !_personal(b) &&
                        !b.reading &&
                        !b.dir.existsSync())
                      b,
              ];
              final list = possible || verified.isEmpty ? others : verified;
              return Column(
                children: [
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                      itemCount: list.length + 1,
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                groups.isEmpty
                                    ? 'No duplicates found'
                                    : '${verified.length} verified groups',
                                style: headline.copyWith(fontSize: 24),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Checks available files in this library, including subfolders. ZIP and CBZ comics are compared page by page.',
                              ),
                              const SizedBox(height: 10),
                              if (groups.isNotEmpty)
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (verified.isNotEmpty)
                                      ChoiceChip(
                                        label: Text(
                                          'Verified · ${verified.length}',
                                        ),
                                        selected: !possible,
                                        onSelected: (_) =>
                                            setState(() => possible = false),
                                      ),
                                    if (others.isNotEmpty)
                                      ChoiceChip(
                                        label: Text(
                                          'Same issue · ${others.length}',
                                        ),
                                        selected: possible || verified.isEmpty,
                                        onSelected: (_) =>
                                            setState(() => possible = true),
                                      ),
                                  ],
                                ),
                              const SizedBox(height: 8),
                              if (possible ||
                                  verified.isEmpty && others.isNotEmpty)
                                const Text(
                                  'These may be different translations or editions. Open them in your library to compare. They are excluded from cleanup.',
                                )
                              else if (verified.isNotEmpty) ...[
                                const Text(
                                  'Check the extras to remove. Keep the entry with your progress and bookmarks. Removing a link leaves the original file on disk.',
                                ),
                                if (canSelect.isNotEmpty)
                                  TextButton.icon(
                                    onPressed: () => setState(() {
                                      checked
                                        ..clear()
                                        ..addAll(canSelect);
                                    }),
                                    icon: const Icon(Icons.checklist_rounded),
                                    label: Text(
                                      'Select unused extra links (${canSelect.length})',
                                    ),
                                  ),
                              ],
                            ],
                          );
                        }
                        final group = list[i - 1];
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  child: Text(
                                    group.reason,
                                    style: const TextStyle(
                                      color: teal,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                for (final b in group.books)
                                  Builder(
                                    builder: (_) {
                                      final keep =
                                          group.books
                                                  .where(
                                                    (other) => !checked
                                                        .contains(other),
                                                  )
                                                  .length ==
                                              1 &&
                                          !checked.contains(b);
                                      final marks =
                                          (b.data['bookmarks'] as List?)
                                              ?.length ??
                                          0;
                                      final facts = [
                                        '${b.linked ? "Linked file" : "Library copy"} · ${b.format}',
                                        b.done
                                            ? 'Finished'
                                            : b.touched > 0
                                            ? 'Page ${b.index + 1}'
                                            : 'Unread',
                                        if (b.stars > 0) '${b.stars}★',
                                        if (marks > 0) '$marks bookmarks',
                                        if (b.data['favorite'] == true)
                                          'Favorite',
                                        if (b.data['translations'] != null)
                                          'Translations',
                                        if (b.reading) 'Open',
                                        if (group.verified && keep) 'Keeping',
                                      ].join(' · ');
                                      final details = Text(
                                        '$facts\n${b.linked ? b.path : b.name}',
                                      );
                                      return !group.verified
                                          ? ListTile(
                                              title: Text(b.title),
                                              subtitle: details,
                                            )
                                          : CheckboxListTile(
                                              controlAffinity:
                                                  ListTileControlAffinity
                                                      .leading,
                                              title: Text(b.title),
                                              subtitle: details,
                                              value: checked.contains(b),
                                              onChanged: keep || b.reading
                                                  ? null
                                                  : (v) => setState(() {
                                                      if (v!) {
                                                        checked.add(b);
                                                      } else {
                                                        checked.remove(b);
                                                      }
                                                    }),
                                            );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (checked.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Wrap(
                        spacing: 10,
                        children: [
                          TextButton(
                            onPressed: () => setState(checked.clear),
                            child: const Text('Clear selection'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(
                              context,
                              DuplicateRemoval(checked.toList(), verified),
                            ),
                            child: Text('Review removal (${checked.length})'),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
