import 'package:collection/collection.dart';
import 'package:flutter/material.dart';

import 'brand.dart';
import 'catalog.dart';
import 'categories.dart';
import 'genre_choices.dart';

extension LabelText on BookLabelKind {
  String get title => switch (this) {
    BookLabelKind.genre => 'Genres',
    BookLabelKind.subgenre => 'Subgenres',
    BookLabelKind.category => 'Categories',
  };
  String get missing => switch (this) {
    BookLabelKind.genre => 'No genre',
    BookLabelKind.subgenre => 'No subgenre',
    BookLabelKind.category => 'Uncategorized',
  };
  IconData get icon => switch (this) {
    BookLabelKind.genre => Icons.auto_stories_outlined,
    BookLabelKind.subgenre => Icons.account_tree_outlined,
    BookLabelKind.category => Icons.label_outline_rounded,
  };
  List<String> get suggestions => switch (this) {
    BookLabelKind.genre => suggestedGenres,
    BookLabelKind.subgenre => suggestedSubgenres,
    BookLabelKind.category => const [],
  };
}

/// A missing assignment has a null label. Even a custom label literally
/// named "Uncategorized" is a distinct, searchable selection.
class LibraryLabelFilter {
  LibraryLabelFilter(this.kind, this.label)
    : _key = label == null ? null : categoryKey(label);
  final BookLabelKind kind;
  final String? label, _key;
  String get title => label == null ? kind.missing : '${kind.title} · $label';
  bool matches(Book book) {
    final labels = book.labels(kind);
    return _key == null
        ? labels.isEmpty
        : labels.any((value) => categoryKey(value) == _key);
  }
}

Future<LibraryLabelFilter?> browseLabels(
  BuildContext context,
  List<Book> books,
  Map<BookLabelKind, LibraryLabelFilter> active, {
  BookLabelKind initialKind = BookLabelKind.genre,
  required ValueChanged<BookLabelKind> onAddLabels,
}) => showDialog<LibraryLabelFilter>(
  context: context,
  useRootNavigator: false,
  builder: (_) => _BrowseLabels(books, active, initialKind, onAddLabels),
);

class _BrowseLabels extends StatefulWidget {
  const _BrowseLabels(
    this.books,
    this.active,
    this.initialKind,
    this.onAddLabels,
  );
  final ValueChanged<BookLabelKind> onAddLabels;
  final List<Book> books;
  final Map<BookLabelKind, LibraryLabelFilter> active;
  final BookLabelKind initialKind;
  @override
  State<_BrowseLabels> createState() => _BrowseLabelsState();
}

typedef _Count = ({String label, int count});

class _BrowseLabelsState extends State<_BrowseLabels> {
  late BookLabelKind kind = widget.initialKind;
  String query = '';
  final counts =
      <BookLabelKind, ({List<_Count> labels, int missing, int total})>{};

  // Count volumes before series grouping, once for each tab the user opens.
  ({List<_Count> labels, int missing, int total}) countLabels() {
    final totals = <String, _Count>{};
    var missing = 0, total = 0;
    for (final book in widget.books) {
      if (widget.active.values.any(
        (other) => other.kind != kind && !other.matches(book),
      )) {
        continue;
      }
      total++;
      final labels = book.labels(kind);
      if (labels.isEmpty) missing++;
      for (final label in labels) {
        final key = categoryKey(label);
        final previous = totals[key];
        totals[key] = (
          label: previous?.label ?? label,
          count: (previous?.count ?? 0) + 1,
        );
      }
    }
    final keys = totals.keys.toList()..sort(compareNatural);
    return (
      labels: [for (final key in keys) totals[key]!],
      missing: missing,
      total: total,
    );
  }

  Widget tile(String? label, int count) {
    final active = widget.active[kind];
    final checked =
        active != null &&
        active.kind == kind &&
        (label == null
            ? active.label == null
            : categoryKey(label) == active._key);
    final name = label == null
        ? kind.missing
        : categoryKey(label) == categoryKey(kind.missing)
        ? '$label (${kind.name})'
        : label;
    return Material(
      color: checked ? ice : paper,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: checked ? teal : rule),
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.pop(context, LibraryLabelFilter(kind, label)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(
                checked
                    ? Icons.check_circle_rounded
                    : label == null
                    ? Icons.remove_circle_outline
                    : kind.icon,
                size: 20,
                color: label == null && !checked ? muted : teal,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: name,
                  child: Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text('$count', style: const TextStyle(color: muted)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = counts.putIfAbsent(kind, countLabels);
    final labels = query.isEmpty
        ? data.labels
        : data.labels
              .where((item) => categoryKey(item.label).contains(query))
              .toList();
    final showMissing =
        data.missing > 0 && kind.missing.toLowerCase().contains(query);
    final count = labels.length + (showMissing ? 1 : 0);
    final size = MediaQuery.sizeOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = size.width < 430 * scale;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 590, maxHeight: 550),
        child: Padding(
          padding: EdgeInsets.all(compact ? 14 : 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Browse',
                      style: headline.copyWith(fontSize: 24),
                    ),
                  ),
                  Text(
                    '${data.total} ${data.total == 1 ? "book" : "books"}',
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(width: 8),
                  const CloseButton(),
                ],
              ),
              DefaultTabController(
                length: BookLabelKind.values.length,
                initialIndex: kind.index,
                child: TabBar(
                  isScrollable: compact,
                  tabAlignment: compact
                      ? TabAlignment.start
                      : TabAlignment.fill,
                  labelPadding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 12,
                  ),
                  tabs: [
                    for (final group in BookLabelKind.values)
                      Tab(text: group.title),
                  ],
                  onTap: (index) => setState(() {
                    kind = BookLabelKind.values[index];
                    query = '';
                  }),
                ),
              ),
              const SizedBox(height: 14),
              if (data.labels.length > 8) ...[
                TextField(
                  key: ValueKey('search-${kind.key}'),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search ${kind.key}',
                    prefixIcon: const Icon(Icons.search_rounded),
                  ),
                  onChanged: (value) =>
                      setState(() => query = categoryKey(value)),
                ),
                const SizedBox(height: 12),
              ],
              Flexible(
                child: CustomScrollView(
                  key: ValueKey(kind),
                  shrinkWrap: true,
                  slivers: [
                    if (data.labels.isEmpty || count == 0)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 16),
                          child: data.total > 0 && data.labels.isEmpty
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'These books have no ${kind.key} yet.',
                                    ),
                                    const SizedBox(height: 8),
                                    FilledButton.tonalIcon(
                                      onPressed: () {
                                        Navigator.pop(context);
                                        widget.onAddLabels(kind);
                                      },
                                      icon: const Icon(Icons.checklist_rounded),
                                      label: Text(
                                        'Choose books to add ${kind.key}',
                                      ),
                                    ),
                                  ],
                                )
                              : Text(
                                  data.total == 0
                                      ? 'Clear a filter or search to see more books.'
                                      : 'No matching ${kind.key}.',
                                  style: const TextStyle(
                                    color: muted,
                                    height: 1.4,
                                  ),
                                ),
                        ),
                      ),
                    SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount:
                            size.width >= 550 && scale <= 1.2 && count > 1
                            ? 2
                            : 1,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        mainAxisExtent: 60 * scale.clamp(1, 3),
                      ),
                      itemCount: count,
                      itemBuilder: (_, i) => i < labels.length
                          ? tile(labels[i].label, labels[i].count)
                          : tile(null, data.missing),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class BookLabelRow extends StatelessWidget {
  const BookLabelRow(this.kind, this.labels, {required this.onTap, super.key});
  final BookLabelKind kind;
  final List<String> labels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              children: [
                Icon(kind.icon, color: teal, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Edit ${kind.key}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const Icon(Icons.chevron_right, color: muted, size: 20),
              ],
            ),
          ),
          if (labels.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final label in [
                    ...labels.take(4),
                    if (labels.length > 4) '+${labels.length - 4} more',
                  ])
                    DecoratedBox(
                      decoration: const ShapeDecoration(
                        color: ice,
                        shape: StadiumBorder(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: teal,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

Future<List<String>?> chooseBookLabels(
  BuildContext context, {
  required BookLabelKind kind,
  List<String> available = const [],
  List<String> initial = const [],
  int? bookCount,
  int hiddenCount = 0,
  String doneLabel = 'Done',
}) => showDialog<List<String>>(
  context: context,
  useRootNavigator: false,
  builder: (_) => _ChooseLabels(
    kind,
    available,
    initial,
    bookCount,
    hiddenCount,
    doneLabel,
  ),
);

class _ChooseLabels extends StatefulWidget {
  const _ChooseLabels(
    this.kind,
    this.available,
    this.initial,
    this.bookCount,
    this.hiddenCount,
    this.doneLabel,
  );
  final BookLabelKind kind;
  final List<String> available, initial;
  final int? bookCount;
  final int hiddenCount;
  final String doneLabel;
  @override
  State<_ChooseLabels> createState() => _ChooseLabelsState();
}

class _ChooseLabelsState extends State<_ChooseLabels> {
  final field = TextEditingController();
  final choices = <String, String>{};
  final picked = <String>{};
  String? error;
  @override
  void initState() {
    super.initState();
    for (final label in [
      ...widget.initial,
      ...widget.available,
      ...widget.kind.suggestions,
    ]) {
      choices.putIfAbsent(categoryKey(label), () => label);
    }
    picked.addAll(widget.initial.map(categoryKey));
  }

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  bool add(String label) {
    final value = normalizeCategories([label]).firstOrNull;
    if (value == null) {
      error = 'Enter a name up to $maxCategoryLength characters.';
      return false;
    }
    final key = categoryKey(value);
    if (picked.length >= maxCategoriesPerBook && !picked.contains(key)) {
      error = 'Choose up to $maxCategoriesPerBook ${widget.kind.key}.';
      return false;
    }
    choices.putIfAbsent(key, () => value);
    picked.add(key);
    error = null;
    field.clear();
    return true;
  }

  void submit() {
    if (field.text.trim().isNotEmpty && !add(field.text)) {
      setState(() {});
      return;
    }
    Navigator.pop(context, [for (final key in picked) choices[key]!]);
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind, count = widget.bookCount;
    final query = categoryKey(field.text);
    final matching = query.isEmpty
        ? choices.keys
        : choices.keys.where((key) => key.contains(query));
    final shown = matching.take(81).toList();
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      title: Text('${count == null ? "Edit" : "Add"} ${kind.key}'),
      content: SizedBox(
        width: 470,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (count != null) ...[
              Text(
                'Keep existing ${kind.key} on all $count selected ${count == 1 ? "book" : "books"}.'
                '${widget.hiddenCount == 0 ? "" : " ${widget.hiddenCount} hidden by filters."}',
              ),
              const SizedBox(height: 14),
            ],
            TextField(
              controller: field,
              decoration: InputDecoration(
                labelText: 'New ${kind.name}',
                hintText: kind == BookLabelKind.category
                    ? 'e.g. Weekend reads'
                    : 'Type a name',
                errorText: error,
                errorMaxLines: 2,
                suffixIcon: IconButton(
                  tooltip: 'Add ${kind.name}',
                  onPressed: query.isEmpty
                      ? null
                      : () => setState(() => add(field.text)),
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ),
              onSubmitted: (value) => setState(() => add(value)),
              onChanged: (_) => setState(() => error = null),
            ),
            const SizedBox(height: 12),
            Text(
              shown.isEmpty && choices.isEmpty
                  ? 'Create a category here to reuse it on other books.'
                  : '${picked.length} selected${shown.length > 80 ? " · Type to narrow choices" : ""}',
              style: const TextStyle(color: muted, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              children: [
                for (final key in shown.take(80))
                  FilterChip(
                    selected: picked.contains(key),
                    shape: const StadiumBorder(),
                    label: Text(choices[key]!, overflow: TextOverflow.ellipsis),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        add(choices[key]!);
                      } else {
                        picked.remove(key);
                        error = null;
                        field.clear();
                      }
                    }),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: count != null && picked.isEmpty && query.isEmpty
              ? null
              : submit,
          child: Text(
            count == null
                ? widget.doneLabel
                : 'Add to $count ${count == 1 ? "book" : "books"}',
          ),
        ),
      ],
    );
  }
}
