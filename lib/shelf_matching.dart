import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'catalog.dart';
import 'categories.dart';
import 'connections.dart' show CatalogPicker;
import 'manager.dart';
import 'services.dart';
import 'shelf_approval.dart';

// A linked Reader book and its source in Files are one choice. Copied books
// have their own identity, even if two editions share a filename.
typedef _Edition = ({DesktopFile? file, Book? reader});

Future<void> chooseBookToMatch(
  BuildContext context,
  Shelf shelf,
  Manager manager,
) async {
  final result = await Navigator.push<(_Edition, MatchEntry)>(
    context,
    MaterialPageRoute(builder: (_) => _BookPicker(shelf, manager)),
  );
  if (!context.mounted || result == null) return;
  final (edition, hit) = result;
  final file = edition.file, reader = edition.reader;
  final match = (link: hit.link, genres: hit.genres);
  final proposal = file == null
      ? null
      : (series: hit.name, issue: manager.label(file).issue);
  var update = ShelfUpdate.both;
  if (file != null && proposal != null) {
    final decision = await confirmShelfUpdate(
      context,
      manager,
      file,
      reader,
      proposal,
      preserveIssue: true,
    );
    if (!context.mounted || decision == null) return;
    update = decision;
  }
  final target = update == ShelfUpdate.both ? reader : null;
  const kind = BookLabelKind.genre;
  List<String> genres() =>
      target?.labels(kind) ?? manager.matches[file!.stamp]?.genres ?? const [];
  final before = genres().length;
  var savedInShelf = false;
  try {
    if (file != null && proposal != null) {
      manager.resolve(file, proposal, match: match);
      savedInShelf = true;
    }
    if (target != null) await shelf.applyCatalogMatch(target, hit.name, match);
  } on FileSystemException {
    if (context.mounted) {
      _notice(
        context,
        savedInShelf
            ? 'Saved in Mana Server. Could not update the linked book in Mana Reader.'
            : 'Could not link this book. Check library access and try again.',
      );
    }
    return;
  } on FormatException {
    if (context.mounted) {
      _notice(context, 'This Reader book is no longer available.');
    }
    return;
  }
  if (!context.mounted) return;
  var feedback = 'Linked ${hit.name}';
  if (reader != null && target == null) feedback += ' in Mana Server only';
  if (hit.genres.isNotEmpty) {
    final labels = genres();
    final added = labels.length - before;
    if (!labels
        .map(categoryKey)
        .toSet()
        .containsAll(hit.genres.map(categoryKey))) {
      feedback += '. Genre limit reached ($maxCategoriesPerBook).';
    } else if (added > 0) {
      feedback += ' · $added ${added == 1 ? "genre" : "genres"} added';
    }
  }
  _notice(context, feedback);
}

void _notice(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

Uri? _entry(Object? raw) {
  final uri = raw is String ? Uri.tryParse(raw) : null;
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return null;
  }
  return switch (uri.host) {
    'anilist.co' || 'myanimelist.net' => uri,
    'mangadex.org' when !storeBuild => uri,
    _ => null,
  };
}

class _BookPicker extends StatefulWidget {
  const _BookPicker(this.shelf, this.manager);
  final Shelf shelf;
  final Manager manager;
  @override
  State<_BookPicker> createState() => _BookPickerState();
}

class _BookPickerState extends State<_BookPicker> {
  String query = '';
  late List<_Edition> choices = editions();

  @override
  void initState() {
    super.initState();
    widget.manager.addListener(refresh);
  }

  @override
  void dispose() {
    widget.manager.removeListener(refresh);
    super.dispose();
  }

  void refresh() => setState(() => choices = editions());

  String title(_Edition choice) {
    final file = choice.file;
    if (file == null) return choice.reader!.title;
    final label = widget.manager.label(file);
    return displayTitle(label.series, label.issue);
  }

  List<_Edition> editions() {
    final reader = widget.shelf.books;
    final links = {
      for (final book in reader)
        if (book.linked) p.canonicalize(book.path): book,
    };
    final choices = <_Edition>[];
    for (final file in widget.manager.files) {
      final book = links.isEmpty
          ? null
          : links.remove(p.canonicalize(file.path));
      choices.add((file: file, reader: book));
    }
    choices.addAll([
      for (final book in links.values) (file: null, reader: book),
      for (final book in reader)
        if (!book.linked) (file: null, reader: book),
    ]);
    return choices;
  }

  // Only construct a temporary search model for the file the user picks.
  // It is never saved or added to the Reader library.
  Book searchBook(_Edition choice) {
    final file = choice.file;
    if (file == null) return choice.reader!;
    final label = widget.manager.label(file);
    return Book(widget.shelf.linkDir(file.path), {
      'series': label.series,
      'issue': label.issue,
      'name': file.filename,
      'genres': [
        ...?choice.reader?.labels(BookLabelKind.genre),
        ...?widget.manager.matches[file.stamp]?.genres,
      ],
    });
  }

  Future<void> choose(_Edition choice) async {
    final book = searchBook(choice);
    final original = (series: book.series, issue: book.issue);
    final hit = await Navigator.push<MatchEntry>(
      context,
      MaterialPageRoute(
        builder: (_) => CatalogPicker(book, manager: widget.manager),
      ),
    );
    if (!mounted || hit == null) return;
    final file = choice.file;
    final current = file == null
        ? (series: book.series, issue: book.issue)
        : widget.manager.label(file);
    if (current != original) {
      _notice(
        context,
        'The book changed. Check the current title and try again.',
      );
      return;
    }
    Navigator.pop(context, (choice, hit));
  }

  Future<void> view(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The system may have no browser registered.
    }
    if (mounted) {
      _notice(context, 'Could not open the catalog in your browser.');
    }
  }

  Widget row(_Edition choice) {
    final file = choice.file, reader = choice.reader;
    final uri = _entry(
      widget.manager.matches[file?.stamp]?.link ?? reader?.data['catalogLink'],
    );
    final location = file == null
        ? 'Mana Reader'
        : reader == null
        ? 'Mana Server'
        : 'Mana Server + Mana Reader';
    return ListTile(
      title: Text(title(choice), maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '$location · ${file?.filename ?? reader!.name}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: uri == null
          ? const Icon(Icons.chevron_right_rounded)
          : IconButton(
              tooltip: 'View catalog entry',
              icon: const Icon(Icons.open_in_new, color: teal),
              onPressed: () => view(uri),
            ),
      onTap: () => choose(choice),
    );
  }

  Widget picker(List<_Edition> books) {
    if (books.isEmpty) {
      return ListView(
        children: [
          Text('No books to match yet', style: headline.copyWith(fontSize: 24)),
          const SizedBox(height: 8),
          const Text(
            'Add a folder to Mana Server or download a book from Connections, then choose a title here.',
          ),
        ],
      );
    }
    final results = query.isEmpty
        ? books
        : books
              .where(
                (choice) =>
                    title(choice).toLowerCase().contains(query) ||
                    (choice.reader?.title.toLowerCase().contains(query) ??
                        false) ||
                    (choice.file?.filename ?? choice.reader!.name)
                        .toLowerCase()
                        .contains(query),
              )
              .toList(growable: false);
    return Column(
      children: [
        TextField(
          decoration: const InputDecoration(
            labelText: 'Search by title or filename',
            prefixIcon: Icon(Icons.search_rounded),
          ),
          onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: results.isEmpty
              ? const Text('No books match your search.')
              : ListView.separated(
                  key: ValueKey(query),
                  itemCount: results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) => row(results[index]),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: shelfAppBar('Match a title'),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: picker(choices),
          ),
        ),
      ),
    ),
  );
}
