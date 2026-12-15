import 'dart:async';
import 'dart:io';
import 'package:collection/collection.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'brand.dart';
import 'catalog.dart';
import 'reader.dart';
import 'transfer.dart';
import 'manager.dart';
import 'desktop.dart';
import 'connections.dart';
import 'formats.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
import 'services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  final dir = await getApplicationSupportDirectory();
  runApp(ManaReader(Shelf(Directory('${dir.path}/shelf'))..load()));
}

class ManaReader extends StatelessWidget {
  const ManaReader(this.shelf, {super.key});
  final Shelf shelf;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Mana Reader',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: plum,
        primary: plum,
        surface: cream,
        onSurface: ink,
      ),
      scaffoldBackgroundColor: cream,
      appBarTheme: AppBarTheme(
        backgroundColor: cream,
        foregroundColor: ink,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: headline.copyWith(fontSize: 22),
      ),
      dialogTheme: DialogThemeData(
        titleTextStyle: headline.copyWith(fontSize: 22),
        backgroundColor: cream,
      ),
      dividerColor: rule,
      filledButtonTheme: const FilledButtonThemeData(style: actionStyle),
      outlinedButtonTheme: const OutlinedButtonThemeData(style: actionStyle),
    ),
    home: Library(shelf),
  );
}

class Library extends StatefulWidget {
  const Library(this.shelf, {super.key});
  final Shelf shelf;
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  Shelf get shelf => widget.shelf;
  late final Manager? manager;
  @override
  void initState() {
    super.initState();
    manager = Platform.isWindows ? Manager(shelf.root) : null;
  }

  Future<void> openManager({bool startOnSources = false}) async {
    if (manager == null) {
      await companionGuide(context, wifi);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            DesktopManager(manager!, shelf, startOnSources: startOnSources),
      ),
    );
    if (mounted) {
      setState(reset);
    }
  }

  Future<void> connections([Book? book]) async {
    final hit = await Navigator.push<MatchEntry>(
      context,
      MaterialPageRoute(
        builder: (_) => Connections(
          shelf,
          book: book,
          onReceive: wifi,
          onSources: () => openManager(startOnSources: true),
        ),
      ),
    );
    if (!mounted) {
      return;
    }
    if (book != null && hit != null) {
      book.data.addAll({
        'series': hit.name,
        'catalogLink': hit.link,
        'customLabels': true,
      });
      book.save();
      snack('Linked ${hit.name}');
    }
    setState(reset);
  }

  Future<void> imageFolder() async {
    setState(() => progress = 'Choosing an image folder…');
    Directory? stage;
    try {
      final path = await FilePicker.platform.getDirectoryPath();
      if (path == null) {
        return;
      }
      setState(() => progress = 'Collecting images…');
      stage = await Directory.systemTemp.createTemp('mana-folder-');
      final file = await packFolder(Directory(path), stage);
      final book = await shelf.add('${p.basename(path)}.cbz', file.openRead());
      if (mounted) {
        setState(reset);
        snack(
          book == null ? 'Already in library' : 'Added ${book.count} images',
        );
      }
    } catch (e) {
      if (mounted) {
        snack(
          e is FormatException
              ? e.message
              : 'Could not read the selected folder. Try a local image folder.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => progress = '');
      }
      if (stage != null) {
        await stage.delete(recursive: true);
      }
    }
  }

  String query = '', filter = 'All', sort = 'Recent', progress = '';
  String? series;
  bool grouped = true;
  final search = TextEditingController();
  final selected = <Book>{};
  void toggle(List<Book> group) => setState(() {
    selecting = true;
    if (selected.containsAll(group)) {
      selected.removeAll(group);
    } else {
      selected.addAll(group);
    }
  });
  Future<void> organize() async {
    var name = selected.first.series;
    final save = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: Text('Group ${selected.length} books'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  initialValue: name,
                  decoration: const InputDecoration(labelText: 'Series name'),
                  onChanged: (value) => update(() => name = value.trim()),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Issue numbers and original files will stay the same.',
                ),
                const SizedBox(height: 12),
                for (final b in selected.take(8))
                  Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (selected.length > 8)
                  Text('and ${selected.length - 8} more'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: name.isEmpty ? null : () => Navigator.pop(c, true),
              child: const Text('Save series'),
            ),
          ],
        ),
      ),
    );
    if (save != true || !mounted) {
      return;
    }
    for (final b in selected) {
      b.data['customLabels'] = true;
      b.data['series'] = name;
      b.save();
    }
    setState(() {
      endSelection();
      reset();
      grouped = true;
      series = keyFor(name);
    });
  }

  @override
  void dispose() {
    _refreshLabels?.cancel();
    manager?.dispose();
    search.dispose();
    super.dispose();
  }

  void snack(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  void reset() {
    series = null;
    query = '';
    search.clear();
    filter = 'All';
  }

  Future<void> pick() async {
    final choice = await chooseSource(context);
    if (!mounted) return;
    switch (choice) {
      case AddSource.folder:
        await bookFolder();
      case AddSource.images:
        await imageFolder();
      case AddSource.files:
        await pickFiles();
      case AddSource.remote:
        await connections();
      case null:
        return;
    }
  }

  Future<void> bookFolder() async {
    try {
      final folder = await pickBookFolder();
      if (folder == null || !mounted) return;
      final added = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            FolderDialog(shelf, folder, manager?.approved ?? const {}),
      );
      if (mounted) {
        setState(() {
          if ((added ?? 0) > 0) reset();
        });
      }
    } catch (_) {
      if (mounted) {
        snack('Could not open the folder picker. Try Choose files instead.');
      }
    }
  }

  Future<void> pickFiles() async {
    setState(() => progress = 'Choosing files…');
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (result == null) {
        return;
      }
      final images = result.files
          .where((f) => isImage(f.name))
          .sorted((a, b) => compareNatural(a.name, b.name));
      final imports = result.files.where((f) => !isImage(f.name)).toList();
      if (images.isNotEmpty) {
        setState(() => progress = 'Collecting ${images.length} images…');
        final stage = await Directory.systemTemp.createTemp('mana-images-');
        try {
          final zip = await packImages(
            images.map((f) => File(f.path!)).toList(),
            stage,
          );
          final title = p.basenameWithoutExtension(images.first.name);
          final b = await shelf.add('$title.cbz', zip.openRead());
          if (!mounted) {
            return;
          }
          setState(reset);
          snack(
            b == null
                ? 'Already in library'
                : 'Added ${images.length} images as one book',
          );
        } finally {
          await stage.delete(recursive: true);
        }
      }
      if (imports.isEmpty) {
        return;
      }
      final picked = <FolderFile>[];
      final unavailable = <String>[];
      for (final f in imports) {
        if (f.path == null || !supported(f.name) || f.size == 0) {
          unavailable.add(f.name);
          continue;
        }
        picked.add((
          path: f.path!,
          relative: f.name,
          name: f.name,
          size: f.size,
          labels: null,
        ));
      }
      if (!mounted) return;
      setState(() => progress = '');
      await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) => FolderDialog(
          shelf,
          null,
          manager?.approved ?? const {},
          selection: FolderScan(picked, unavailable),
        ),
      );
      if (mounted) setState(reset);
    } catch (_) {
      if (mounted) {
        snack('Could not open files');
      }
    } finally {
      if (mounted) {
        setState(() => progress = '');
      }
    }
  }

  Future<void> wifi() async {
    await showDialog(context: context, builder: (_) => Transfer(shelf));
    if (mounted) {
      setState(reset);
    }
  }

  bool _removing = false;

  String removalLabel(Iterable<Book> books) {
    if (books.isEmpty) return 'Remove selected';
    final action = books.any((book) => book.linked) ? 'Remove' : 'Delete';
    return '$action ${books.length} ${books.length == 1 ? "book" : "books"}';
  }

  bool matchesView(Book book) =>
      (filter == 'All' || filter == book.status) &&
      (series == null || keyFor(book.series) == series) &&
      (query.isEmpty ||
          '${book.title} ${book.name} ${formatLabel(book.name)}'
              .toLowerCase()
              .contains(query));

  Future<void> librarySettings() async {
    final count = shelf.books.length;
    final clear = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: const Text('Library settings'),
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                count == 0
                    ? 'Your library is empty.'
                    : '$count ${count == 1 ? "book" : "books"} on this device',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(
                'Clear all books, progress and ratings from Mana Reader on this device. Files in your own folders stay where they are.'
                '${manager == null ? "" : " ManaShelf sources stay connected."}',
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(c).colorScheme.error,
                ),
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Clear library'),
                onPressed: count == 0 ? null : () => Navigator.pop(c, true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (clear == true && mounted) {
      await remove(shelf.books, clearLibrary: true);
    }
  }

  Future<bool?> confirmRemoval(List<Book> books, {required bool clearLibrary}) {
    final count = books.length;
    final links = books.where((b) => b.linked).length;
    final copies = count - links;
    final hidden = clearLibrary
        ? 0
        : books.where((b) => !matchesView(b)).length;
    final effects = [
      if (copies > 0)
        'delete $copies library ${copies == 1 ? "copy" : "copies"}',
      if (links > 0) 'remove $links ${links == 1 ? "link" : "links"}',
    ].join(' and ');
    final scope = clearLibrary
        ? 'This includes every series and all books hidden by searches or filters. This cannot be undone.'
        : hidden > 0
        ? 'Includes $hidden selected ${hidden == 1 ? "book" : "books"} hidden by the current view.'
        : '';
    return showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Text(
          clearLibrary
              ? (count == 1 ? 'Clear the library?' : 'Clear all $count books?')
              : count > 1
              ? '${removalLabel(books)}?'
              : links == 1
              ? 'Remove from library?'
              : 'Delete library copy?',
        ),
        content: SizedBox(
          width: 440,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: clearLibrary ? 1 : count + 1,
            itemBuilder: (_, i) {
              if (i == 0) {
                return Padding(
                  padding: EdgeInsets.only(bottom: clearLibrary ? 0 : 12),
                  child: Text(
                    'This will $effects and clear reading progress and ratings. Files in your own folders stay where they are.'
                    '${scope.isEmpty ? "" : "\n\n$scope"}',
                  ),
                );
              }
              final book = books[i - 1];
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  book.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${book.linked ? "Linked file" : "Library copy"} · ${book.name}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Keep'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(c).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              clearLibrary
                  ? 'Clear library'
                  : links > 0
                  ? 'Remove'
                  : 'Delete',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> remove(
    Iterable<Book> targets, {
    bool clearLibrary = false,
  }) async {
    if (_removing || progress.isNotEmpty) return;
    final existing = shelf.books.toSet();
    // Only remove the books in this confirmation, even if a transfer finishes later.
    final books = targets.where(existing.contains).toList(growable: false);
    if (books.isEmpty) return;
    _removing = true;
    try {
      if (await confirmRemoval(books, clearLibrary: clearLibrary) != true ||
          !mounted) {
        return;
      }
      setState(
        () => progress =
            'Removing ${books.length} ${books.length == 1 ? "book" : "books"}…',
      );
      List<Book> failed;
      try {
        failed = await shelf.removeBooks(books);
      } catch (_) {
        final remaining = shelf.books.toSet();
        failed = books.where(remaining.contains).toList();
      }
      if (!mounted) return;
      setState(() {
        progress = '';
        endSelection();
        if (failed.isNotEmpty) {
          selecting = true;
          selected.addAll(failed);
        }
        if (clearLibrary ||
            shelf.books.isEmpty ||
            (series != null &&
                !shelf.books.any((x) => keyFor(x.series) == series))) {
          reset();
        }
      });
      if (failed.isEmpty) {
        snack(
          '${books.length} ${books.length == 1 ? "book" : "books"} removed from the library.',
        );
      } else {
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: const Text('Could not update the library'),
            content: Text(
              'Removed ${books.length - failed.length} of ${books.length}. The remaining books are still selected. Close other Mana Reader windows, check folder access and try again.\n\n'
              '${failed.take(6).map((b) => b.name).join("\n")}'
              '${failed.length > 6 ? "\nand ${failed.length - 6} more" : ""}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      }
    } finally {
      _removing = false;
    }
  }

  Future<void> read(Book b) async {
    if (b.linked) {
      setState(() => progress = 'Opening book…');
      try {
        if (!await File(b.path).exists()) {
          if (mounted) {
            snack(
              'File unavailable. Reconnect the drive or restore the original file.',
            );
          }
          return;
        }
        await b.openLink();
      } on FormatException catch (e) {
        if (mounted) {
          snack(
            e.message == 'No image pages found'
                ? 'No pages found. A ZIP or CBZ comic needs images inside the archive.'
                : 'Could not open this book. ${e.message}',
          );
        }
        return;
      } catch (_) {
        if (mounted) {
          snack('Could not open this book. Check the file and its location.');
        }
        return;
      } finally {
        if (mounted) setState(() => progress = '');
      }
      if (!mounted) return;
    }
    final finished = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => Reader(b)),
    );
    b.releaseText();
    if (!mounted) {
      return;
    }
    setState(() {});
    if (finished == true) {
      await edit(b, finished: true);
    }
  }

  Future<void> edit(Book b, {bool finished = false}) async {
    final originalName = b.series, originalIssue = b.issue;
    final format = b.isMana ? 'Mana book' : b.format;
    var name = b.series,
        issue = b.issue,
        stars = b.stars,
        done = b.done,
        all = false,
        rtl = b.rtl;
    final related = shelf.books
        .where((x) => keyFor(x.series) == keyFor(name))
        .toList();
    final action = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          title: Text(finished ? 'Book finished' : 'Book details'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 62,
                        height: 86,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: cover(b),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.name,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              b.indexed
                                  ? '$format  ·  Page ${b.index + 1} of ${b.count}'
                                  : format,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (b.linked)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SelectableText(
                        b.path,
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  const SizedBox(height: 6),
                  TextButton.icon(
                    onPressed: () => Navigator.pop(c, 'link'),
                    icon: const Icon(Icons.manage_search),
                    label: const Text('Match a title'),
                  ),
                  if (b.data['catalogLink'] != null)
                    TextButton.icon(
                      onPressed: () => launchUrl(
                        Uri.parse(b.data['catalogLink']),
                        mode: LaunchMode.externalApplication,
                      ),
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('View catalog entry'),
                    ),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: name,
                    decoration: const InputDecoration(
                      labelText: 'Series or book title',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => update(() => name = v.trim()),
                  ),
                  if (related.length > 1)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: all,
                      title: Text('Rename all ${related.length} in series'),
                      onChanged: (v) => update(() => all = v!),
                    ),
                  const SizedBox(height: 14),
                  TextFormField(
                    initialValue: issue,
                    decoration: const InputDecoration(
                      labelText: 'Volume or issue',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => issue = v.trim(),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Read right to left'),
                    value: rtl,
                    onChanged: (v) => update(() => rtl = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Finished'),
                    value: done,
                    onChanged: (v) => update(() => done = v),
                  ),
                  const Text(
                    'Your rating',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Wrap(
                    children: [
                      for (int i = 1; i <= 5; i++)
                        IconButton(
                          tooltip: '$i stars',
                          onPressed: () =>
                              update(() => stars = stars == i ? 0 : i),
                          icon: Icon(
                            stars >= i
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            color: const Color(0xffbb6524),
                            size: 30,
                          ),
                        ),
                    ],
                  ),
                  const Text(
                    'To change the cover, open a page and tap the photo icon.',
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          actions: [
            if (MediaQuery.sizeOf(c).width < 500 ||
                MediaQuery.textScalerOf(c).scale(14) > 17)
              IconButton(
                tooltip: b.linked
                    ? 'Remove from library'
                    : 'Delete library copy',
                color: Theme.of(c).colorScheme.error,
                onPressed: () => Navigator.pop(c, 'delete'),
                icon: const Icon(Icons.delete_outline),
              )
            else
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(c).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(c, 'delete'),
                label: Text(
                  b.linked ? 'Remove from library' : 'Delete library copy',
                ),
                icon: const Icon(Icons.delete_outline),
              ),
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: name.isEmpty ? null : () => Navigator.pop(c, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (action == 'link') {
      await connections(b);
    }
    if (action == 'delete') {
      if (mounted) await remove([b]);
    }
    if (action == 'save') {
      if (originalIssue != issue) {
        b.data['customLabels'] = true;
        b.data['issue'] = issue;
      }
      b.data.addAll({'stars': stars, 'done': done, 'rtl': rtl});
      for (final x in all ? related : [b]) {
        if (name != originalName || all) {
          x.data['customLabels'] = true;
          x.data['series'] = name;
        }
        x.save();
      }
      setState(() {
        if (series != null) {
          series = keyFor(b.series);
        }
      });
    }
  }

  bool selecting = false;

  void endSelection() {
    selected.clear();
    selecting = false;
  }

  Timer? _refreshLabels;
  final _loading = <Book, Future<void>>{};

  // Cover decoding can discover better titles. Batch the resulting changes
  // so large libraries aren't sorted once for each cover in the viewport.
  Future<void> _loadCover(Book b) async {
    final before = b.title;
    try {
      await b.prepare();
      if (!mounted || before == b.title) return;
      _refreshLabels?.cancel();
      _refreshLabels = Timer(const Duration(milliseconds: 250), () {
        if (!mounted) return;
        setState(() {
          if (series != null &&
              !shelf.books.any((book) => keyFor(book.series) == series)) {
            series = null;
          }
        });
      });
    } finally {
      _loading.remove(b);
    }
  }

  Widget cover(Book b) {
    if (b.linked && !b.indexed) {
      return FutureBuilder<void>(
        future: _loading.putIfAbsent(b, () => _loadCover(b)),
        builder: (_, snapshot) {
          if (snapshot.connectionState == ConnectionState.done &&
              !snapshot.hasError) {
            return cachedCover(b);
          }
          return ColoredBox(
            color: peach,
            child: Center(
              child: Icon(
                snapshot.hasError
                    ? Icons.broken_image_outlined
                    : Icons.menu_book_rounded,
                size: 38,
                color: plum,
              ),
            ),
          );
        },
      );
    }
    return cachedCover(b);
  }

  Widget cachedCover(Book b) => ColoredBox(
    color: peach,
    child: Image.file(
      b.cover,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, _, _) => const Center(
        child: Icon(Icons.menu_book_rounded, size: 38, color: plum),
      ),
    ),
  );

  Widget get add => FilledButton.icon(
    onPressed: pick,
    icon: const Icon(Icons.add_rounded),
    label: const Text('Add books'),
  );

  Widget get send => OutlinedButton.icon(
    onPressed: wifi,
    icon: const Icon(Icons.wifi_rounded),
    label: const Text('Wi-Fi transfer'),
  );

  Widget get companion => Material(
    color: const Color(0xfff1ebfc),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Color(0xffe3d9f6)),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: openManager,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            const BrandMark('manashelf', 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    manager == null
                        ? 'Get Mana Reader for Windows'
                        : 'Open ManaShelf',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    manager == null
                        ? 'Organize your collection on a PC and send books to this device.'
                        : 'Organize folders, review titles and send books to your tablet.',
                    style: const TextStyle(height: 1.4, color: muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right_rounded, color: plum),
          ],
        ),
      ),
    ),
  );

  Widget get empty => LayoutBuilder(
    builder: (context, size) {
      final split = size.maxWidth >= 880 && size.maxHeight > 365;
      final compact = size.maxHeight < 610;
      final art = SizedBox(
        width: split
            ? 468
            : compact
            ? 174
            : 260,
        child: const AspectRatio(
          aspectRatio: 540 / 480,
          child: DecoratedBox(
            decoration: BoxDecoration(
              image: DecorationImage(image: AssetImage('assets/storybook.png')),
            ),
          ),
        ),
      );
      final intro = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 450),
        child: Column(
          crossAxisAlignment: split
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Text(
              'Start your library',
              style: headline.copyWith(fontSize: split ? 40 : 30),
              textAlign: split ? TextAlign.start : TextAlign.center,
            ),
            const SizedBox(height: 10),
            Text(
              'Add manga, comics and books from this device or send them over Wi-Fi.',
              textAlign: split ? TextAlign.start : TextAlign.center,
              style: const TextStyle(fontSize: 17, height: 1.45, color: muted),
            ),
            SizedBox(height: compact ? 18 : 26),
            Wrap(
              alignment: split ? WrapAlignment.start : WrapAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [add, send],
            ),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final format in [
                  'PDF',
                  'EPUB',
                  'CBZ / ZIP',
                  'CBR',
                  'CB7',
                  'CBT',
                  'TXT',
                ])
                  Text(
                    format,
                    style: TextStyle(
                      fontSize: 12,
                      letterSpacing: .55,
                      fontWeight: FontWeight.w600,
                      color: muted,
                    ),
                  ),
              ],
            ),
            SizedBox(height: compact ? 22 : 32),
            companion,
          ],
        ),
      );
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1020),
            child: split
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(child: art),
                      const SizedBox(width: 64),
                      intro,
                    ],
                  )
                : Column(children: [art, const SizedBox(height: 8), intro]),
          ),
        ),
      );
    },
  );

  Widget selectionToolbar(bool narrow) {
    final canAct = selected.isNotEmpty && progress.isEmpty;
    final action = FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
      onPressed: canAct ? () => remove(selected) : null,
      icon: const Icon(Icons.delete_outline),
      label: Text(removalLabel(selected), textAlign: TextAlign.center),
    );
    final selection = Row(
      children: [
        IconButton(
          tooltip: 'Cancel selection',
          onPressed: progress.isEmpty ? () => setState(endSelection) : null,
          icon: const Icon(Icons.close),
        ),
        Expanded(
          child: Text(
            selected.isEmpty ? 'Choose books' : '${selected.length} selected',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        if (narrow)
          IconButton(
            tooltip: 'Group into series',
            onPressed: canAct ? organize : null,
            icon: const Icon(Icons.library_add_outlined),
          ),
      ],
    );
    if (MediaQuery.sizeOf(context).width < 460 ||
        MediaQuery.textScalerOf(context).scale(14) > 18) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [selection, action],
      );
    }
    return Row(
      children: [
        Expanded(child: selection),
        Expanded(
          flex: narrow ? 1 : 2,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (!narrow) ...[
                Flexible(
                  child: OutlinedButton.icon(
                    onPressed: canAct ? organize : null,
                    icon: const Icon(Icons.library_add_outlined),
                    label: const Text('Group into series'),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              Flexible(child: action),
            ],
          ),
        ),
      ],
    );
  }

  Widget toolbar(bool narrow, bool hasBooks) {
    if (selecting) return selectionToolbar(narrow);
    final shelfLabel = manager == null ? 'Get the Windows app' : 'ManaShelf';
    final labels =
        MediaQuery.sizeOf(context).width >= (hasBooks ? 1040 : 700) &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
    return Row(
      children: [
        const BrandMark('manareader', 36),
        const SizedBox(width: 10),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'Mana Reader',
                style: headline.copyWith(fontSize: 23),
              ),
            ),
          ),
        ),
        if (narrow)
          PopupMenuButton<String>(
            tooltip: 'More tools',
            onSelected: (v) {
              if (v == 'desktop') {
                openManager();
              } else if (v == 'folder') {
                bookFolder();
              } else if (v == 'settings') {
                librarySettings();
              } else {
                connections();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'desktop', child: Text(shelfLabel)),
              const PopupMenuItem(
                value: 'folder',
                child: Text('Add book folder'),
              ),
              const PopupMenuItem(value: 'connect', child: Text('Connections')),
              const PopupMenuItem(
                value: 'settings',
                child: Text('Library settings'),
              ),
            ],
          )
        else ...[
          if (hasBooks)
            if (labels)
              TextButton.icon(
                onPressed: openManager,
                icon: const BrandMark('manashelf', 24),
                label: Text(shelfLabel),
              )
            else
              IconButton(
                tooltip: shelfLabel,
                onPressed: openManager,
                icon: const BrandMark('manashelf', 26),
              ),
          if (labels) ...[
            Tooltip(
              message: 'Add book folder',
              child: TextButton.icon(
                onPressed: bookFolder,
                icon: const Icon(Icons.folder_open_rounded),
                label: const Text('Add book folder'),
              ),
            ),
            Tooltip(
              message: 'Connections',
              child: TextButton.icon(
                onPressed: () => connections(),
                icon: const Icon(Icons.cloud_outlined),
                label: const Text('Connections'),
              ),
            ),
          ] else ...[
            IconButton(
              tooltip: 'Add book folder',
              onPressed: bookFolder,
              icon: const Icon(Icons.folder_open_rounded),
            ),
            IconButton(
              tooltip: 'Connections',
              onPressed: () => connections(),
              icon: const Icon(Icons.cloud_outlined),
            ),
          ],
          IconButton(
            tooltip: 'Library settings',
            onPressed: librarySettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
        if (hasBooks) ...[
          IconButton(
            onPressed: wifi,
            tooltip: 'Wi-Fi transfer',
            icon: const Icon(Icons.wifi_rounded),
          ),
          const SizedBox(width: 6),
          if (narrow)
            IconButton.filled(
              onPressed: pick,
              tooltip: 'Add books',
              icon: const Icon(Icons.add_rounded),
            )
          else
            add,
        ],
      ],
    );
  }

  int compare(Book a, Book b) => switch (sort) {
    'Recent' => ((b.data['added'] as int).compareTo(a.data['added'])),
    'Rating' => b.stars.compareTo(a.stars),
    _ => compareNatural(a.title.toLowerCase(), b.title.toLowerCase()),
  };

  Widget resume(Book book) => Material(
    color: const Color(0xffeee7fb),
    borderRadius: BorderRadius.circular(18),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => read(book),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            SizedBox(
              width: 64,
              height: 92,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: cover(book),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    book.title,
                    style: headline.copyWith(fontSize: 17),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Page ${book.index + 1} of ${book.count}',
                    style: const TextStyle(color: muted, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: (book.index + 1) / book.count,
                    backgroundColor: const Color(0xffd9cfee),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            const Icon(Icons.play_circle_fill_rounded, color: plum, size: 32),
          ],
        ),
      ),
    ),
  );

  Widget resumeRow(List<Book> reading) => Padding(
    padding: const EdgeInsets.only(bottom: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'CONTINUE READING',
          style: TextStyle(
            letterSpacing: 1.5,
            fontWeight: FontWeight.bold,
            color: plum,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            for (final (i, b) in reading.indexed) ...[
              if (i > 0) const SizedBox(width: 14),
              Expanded(child: resume(b)),
            ],
          ],
        ),
      ],
    ),
  );

  Widget searchBox() => SearchBar(
    controller: search,
    hintText: MediaQuery.sizeOf(context).width < 520
        ? 'Search'
        : 'Search titles and filenames',
    leading: const Icon(Icons.search_rounded, color: muted),
    constraints: const BoxConstraints(minHeight: 48),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    elevation: const WidgetStatePropertyAll(0),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: rule),
      ),
    ),
    backgroundColor: const WidgetStatePropertyAll(Colors.white),
    onChanged: (s) => setState(() => query = s.toLowerCase().trim()),
    trailing: [
      if (search.text.isNotEmpty)
        IconButton(
          tooltip: 'Clear search',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => setState(() {
            search.clear();
            query = '';
          }),
        ),
    ],
  );
  Widget selectBooksButton() => Tooltip(
    message: 'Select books',
    child: FilledButton.tonalIcon(
      onPressed: () => setState(() => selecting = true),
      icon: const Icon(Icons.checklist_rounded),
      label: const Text('Select'),
    ),
  );

  Widget libraryTools(bool wide) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!selecting && wide) selectBooksButton(),
      if (series == null) ...[
        if (!selecting)
          IconButton(
            tooltip: grouped ? 'Show individual books' : 'Group by series',
            onPressed: () => setState(() => grouped = !grouped),
            isSelected: grouped,
            selectedIcon: const Icon(Icons.library_books_rounded, color: plum),
            icon: const Icon(Icons.library_books_outlined),
          ),
        PopupMenuButton<String>(
          tooltip: 'Sort books',
          initialValue: sort,
          onSelected: (s) => setState(() => sort = s),
          itemBuilder: (_) => [
            for (final s in ['Recent', 'Title', 'Rating'])
              CheckedPopupMenuItem(
                value: s,
                checked: s == sort,
                child: Text(s),
              ),
          ],
          icon: const Icon(Icons.sort_rounded),
        ),
      ],
    ],
  );

  Widget libraryHeader(String heading, int count, bool wide) {
    final controls = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final f in ['All', 'Unread', 'Reading', 'Finished'])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                showCheckmark: false,
                label: Text(f),
                selected: filter == f,
                backgroundColor: Colors.transparent,
                selectedColor: peach,
                shape: const StadiumBorder(),
                labelStyle: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: filter == f ? plum : muted,
                ),
                side: BorderSide(color: filter == f ? peach : rule),
                onSelected: (_) => setState(() => filter = f),
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (series != null) BackButton(onPressed: () => setState(reset)),
              Flexible(
                fit: wide ? FlexFit.tight : FlexFit.loose,
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        heading,
                        style: headline.copyWith(fontSize: wide ? 30 : 25),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '$count ${count == 1 ? "book" : "books"}',
                      style: const TextStyle(
                        color: muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (wide) ...[
                const SizedBox(width: 22),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 410),
                      child: searchBox(),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (!wide) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: searchBox()),
                libraryTools(false),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: controls),
              if (wide)
                libraryTools(true)
              else if (!selecting) ...[
                const SizedBox(width: 8),
                selectBooksButton(),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget bookTile(List<Book> group) {
    final b = group.first, stack = group.length > 1;
    final marked = selected.containsAll(group);
    final partial = !marked && group.any(selected.contains);
    final completed = stack ? group.where((x) => x.done).length : 0;
    final status = stack
        ? completed == 0
              ? 'Series'
              : '$completed of ${group.length} finished'
        : b.status;
    void open() {
      if (selecting) {
        toggle(group);
      } else if (stack) {
        setState(() {
          reset();
          series = keyFor(b.series);
        });
      } else {
        read(b);
      }
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: open,
        onLongPress: stack
            ? () => setState(() {
                series = keyFor(b.series);
                selecting = true;
              })
            : () => toggle(group),
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    if (stack) ...const [
                      BoxShadow(
                        color: Color(0xffc9bedf),
                        offset: Offset(0, -10),
                        spreadRadius: -4,
                      ),
                      BoxShadow(
                        color: Color(0xff877aa7),
                        offset: Offset(0, -5),
                        spreadRadius: -2,
                      ),
                    ],
                    const BoxShadow(
                      color: Color(0x24322646),
                      blurRadius: 10,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      cover(b),
                      if (marked) const ColoredBox(color: Color(0x665531ad)),
                      if (!stack && (b.touched > 0 || b.done))
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: LinearProgressIndicator(
                            minHeight: 5,
                            backgroundColor: Colors.black45,
                            color: b.done
                                ? const Color(0xff51dbb1)
                                : const Color(0xffc6a4ff),
                            value: b.done ? 1 : (b.index + 1) / b.count,
                          ),
                        ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xeb292039),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 4,
                            ),
                            child: Text(
                              stack
                                  ? '${group.length} books'
                                  : formatLabel(b.name),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (selecting)
                        Positioned(
                          top: 7,
                          left: 7,
                          child: Icon(
                            marked
                                ? Icons.check_circle
                                : partial
                                ? Icons.remove_circle
                                : Icons.circle_outlined,
                            color: Colors.white,
                            size: 28,
                            shadows: const [
                              Shadow(color: Colors.black, blurRadius: 5),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(15) * 4.4,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          stack ? b.series : b.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: !stack && b.done
                                      ? const Color(0xff22705f)
                                      : b.status == 'Reading'
                                      ? plum
                                      : muted,
                                ),
                              ),
                            ),
                            if (!stack && b.stars > 0) ...[
                              const SizedBox(width: 6),
                              const Icon(
                                Icons.star_rounded,
                                size: 15,
                                color: Color(0xffb86914),
                              ),
                              Text(
                                '${b.stars}',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!selecting)
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: stack
                          ? PopupMenuButton<String>(
                              tooltip: 'Series options',
                              padding: EdgeInsets.zero,
                              icon: const Icon(Icons.more_horiz_rounded),
                              onSelected: (action) {
                                if (action == 'select') toggle(group);
                                if (action == 'remove') remove(group);
                              },
                              itemBuilder: (c) => [
                                PopupMenuItem(
                                  value: 'select',
                                  child: Text(
                                    'Select all ${group.length} books',
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'remove',
                                  child: Text(
                                    '${removalLabel(group)}…',
                                    style: TextStyle(
                                      color: Theme.of(c).colorScheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : IconButton(
                              tooltip: 'Book details',
                              padding: EdgeInsets.zero,
                              icon: const Icon(Icons.more_horiz_rounded),
                              onPressed: () => edit(b),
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

  @override
  Widget build(BuildContext context) {
    final books = shelf.books;
    final screen = MediaQuery.sizeOf(context);
    final scaling = MediaQuery.textScalerOf(context).scale(14) / 14;
    final narrow = screen.width < 620 || scaling > 1.25;
    final wide = screen.width >= 800 && scaling <= 1.2;
    final padding = narrow ? 16.0 : 32.0;
    final reading =
        !selecting && series == null && query.isEmpty && filter == 'All'
        ? books
              .where((b) => b.status == 'Reading')
              .sorted((a, b) => b.touched.compareTo(a.touched))
              .take(
                screen.width >= 1140
                    ? 3
                    : wide
                    ? 2
                    : 1,
              )
              .toList()
        : <Book>[];
    final visible = books
        .where(matchesView)
        .sorted(
          series == null ? compare : (a, b) => compareNatural(a.issue, b.issue),
        );
    // Selection shows individual books even if the library normally stacks a series.
    final groups = grouped && series == null && !selecting
        ? groupBy(visible, (book) => keyFor(book.series)).values.toList()
        : [
            for (final book in visible) [book],
          ];
    final heading = series == null
        ? 'My library'
        : books.firstWhereOrNull((b) => keyFor(b.series) == series)?.series ??
              'Series';
    return PopScope(
      canPop:
          series == null && !selecting && !(_removing && progress.isNotEmpty),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !(_removing && progress.isNotEmpty)) {
          setState(selecting ? endSelection : reset);
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: progress.isNotEmpty,
            child: Column(
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1480),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: padding,
                        vertical: narrow ? 8 : 14,
                      ),
                      child: toolbar(narrow, books.isNotEmpty),
                    ),
                  ),
                ),
                const Divider(color: rule, height: 1),
                if (shelf.failed > 0)
                  Text('${shelf.failed} saved entries could not be opened.'),
                if (progress.isNotEmpty) ...[
                  const LinearProgressIndicator(),
                  Text(progress, maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1480),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: padding),
                        child: books.isEmpty
                            ? empty
                            : CustomScrollView(
                                key: ValueKey(series),
                                slivers: [
                                  SliverToBoxAdapter(
                                    child: SizedBox(height: narrow ? 14 : 22),
                                  ),
                                  SliverToBoxAdapter(
                                    child: reading.isEmpty
                                        ? null
                                        : resumeRow(reading),
                                  ),
                                  SliverToBoxAdapter(
                                    child: libraryHeader(
                                      heading,
                                      visible.length,
                                      wide,
                                    ),
                                  ),
                                  if (groups.isEmpty)
                                    SliverFillRemaining(
                                      hasScrollBody: false,
                                      child: Center(
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.search_off_rounded,
                                              color: muted,
                                              size: 42,
                                            ),
                                            const SizedBox(height: 10),
                                            const Text(
                                              'No books match this search or filter.',
                                              textAlign: TextAlign.center,
                                            ),
                                            TextButton(
                                              onPressed: () => setState(() {
                                                filter = 'All';
                                                query = '';
                                                search.clear();
                                              }),
                                              child: const Text(
                                                'Clear search and filters',
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    )
                                  else
                                    SliverLayoutBuilder(
                                      builder: (context, bounds) {
                                        final gap = narrow ? 14.0 : 22.0;
                                        final columns =
                                            ((bounds.crossAxisExtent + gap) /
                                                    (narrow ? 162 : 192))
                                                .round()
                                                .clamp(1, 9);
                                        final width =
                                            (bounds.crossAxisExtent -
                                                (columns - 1) * gap) /
                                            columns;
                                        return SliverGrid.builder(
                                          gridDelegate:
                                              SliverGridDelegateWithFixedCrossAxisCount(
                                                crossAxisCount: columns,
                                                crossAxisSpacing: gap,
                                                mainAxisSpacing: 12,
                                                mainAxisExtent:
                                                    width * 1.43 +
                                                    8 +
                                                    MediaQuery.textScalerOf(
                                                          context,
                                                        ).scale(15) *
                                                        4.4,
                                              ),
                                          itemCount: groups.length,
                                          itemBuilder: (_, i) =>
                                              bookTile(groups[i]),
                                        );
                                      },
                                    ),
                                ],
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
