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
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
        ),
      ),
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

  Future<void> openManager() async {
    if (manager == null) {
      await companionGuide(context, wifi);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DesktopManager(manager!, shelf)),
    );
    if (mounted) {
      setState(reset);
    }
  }

  Future<void> connections([Book? book]) async {
    final hit = await Navigator.push<MatchEntry>(
      context,
      MaterialPageRoute(builder: (_) => Connections(shelf, book: book)),
    );
    if (!mounted) {
      return;
    }
    if (book != null && hit != null) {
      book.data.addAll({'series': hit.name, 'catalogLink': hit.link});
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
      b.data['series'] = name;
      b.save();
    }
    setState(() {
      selected.clear();
      reset();
      grouped = true;
      series = keyFor(name);
    });
  }

  @override
  void dispose() {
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
      final errors = <String>[];
      int added = 0, duplicates = 0, n = 0;
      for (final f in imports) {
        setState(
          () => progress =
              'Importing ${++n} of ${imports.length}   ·   ${f.name}',
        );
        try {
          final b = await shelf.add(f.name, File(f.path!).openRead());
          if (b == null) {
            duplicates++;
          } else {
            added++;
          }
        } catch (e) {
          errors.add(
            '${f.name} — ${e is FormatException ? e.message : "Could not read file"}',
          );
        }
      }
      if (!mounted) {
        return;
      }
      setState(reset);
      final msg =
          '$added added  ·  $duplicates duplicates  ·  ${errors.length} failed';
      if (errors.isEmpty) {
        snack(msg);
      } else {
        await showDialog(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(msg),
            content: SingleChildScrollView(child: Text(errors.join('\n\n'))),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      }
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

  Future<void> remove(Book b) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete library copy?'),
        content: Text(
          '${b.title} and its progress and rating will be removed. Your original file stays where it is.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes != true) {
      return;
    }
    try {
      await shelf.retrySharingViolation(() => b.dir.delete(recursive: true));
      setState(() {
        shelf.books.remove(b);
        if (!shelf.books.any((x) => keyFor(x.series) == series)) {
          series = null;
        }
      });
    } catch (_) {
      if (mounted) {
        snack('Unable to remove copy');
      }
    }
  }

  Future<void> read(Book b) async {
    final finished = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => Reader(b)),
    );
    if (!mounted) {
      return;
    }
    setState(() {});
    if (finished == true) {
      await edit(b, finished: true);
    }
  }

  Future<void> edit(Book b, {bool finished = false}) async {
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
          title: Text(finished ? 'Book finished' : 'Book details'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(b.name, style: Theme.of(c).textTheme.bodySmall),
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
                  TextFormField(
                    initialValue: issue,
                    decoration: const InputDecoration(
                      labelText: 'Volume or issue',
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
                  TextButton.icon(
                    onPressed: () => Navigator.pop(c, 'delete'),
                    label: const Text('Delete library copy'),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          ),
          actions: [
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
      await remove(b);
    }
    if (action == 'save') {
      b.data.addAll({'issue': issue, 'stars': stars, 'done': done, 'rtl': rtl});
      for (final x in all ? related : [b]) {
        x.data['series'] = name;
        x.save();
      }
      setState(() {
        if (series != null) {
          series = keyFor(name);
        }
      });
    }
  }

  Widget cover(Book b) => ClipRRect(
    borderRadius: BorderRadius.circular(9),
    child: Image.file(
      b.cover,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, _, _) => const Icon(Icons.menu_book),
    ),
  );
  Widget get add => FilledButton.icon(
    onPressed: pick,
    icon: const Icon(Icons.add),
    label: const Text('Add books'),
  );
  Widget get send => OutlinedButton.icon(
    onPressed: wifi,
    icon: const Icon(Icons.wifi),
    label: const Text('Wi-Fi transfer'),
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 17),
    ),
  );
  Widget get empty => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          const SizedBox.square(
            dimension: 132,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.all(Radius.circular(30)),
                image: DecorationImage(
                  image: AssetImage('assets/manareader.png'),
                ),
              ),
            ),
          ),
          const SizedBox(height: 24),
          const Text(
            'Start your library',
            style: headline,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          const Text(
            'Add comics, manga and books from your device\nor send them from a computer over Wi-Fi.',
            textAlign: TextAlign.center,
            style: TextStyle(height: 1.55, fontSize: 16),
          ),
          const SizedBox(height: 26),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [add, send],
          ),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: Card(
              color: peach,
              child: ListTile(
                leading: const BrandMark('manashelf', 40),
                title: Text(
                  manager == null
                      ? 'Get Mana Reader for Windows'
                      : 'Open ManaShelf',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  manager == null
                      ? 'Organize on your PC and send just the books you want here.'
                      : 'Watch folders, review titles and send books to your tablet.',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: openManager,
              ),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'PDF   ·   EPUB   ·   CBZ   ·   CBR   ·   CB7   ·   CBT   ·   TXT',
            textAlign: TextAlign.center,
            style: TextStyle(color: plum, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    ),
  );
  int compare(Book a, Book b) => switch (sort) {
    'Recent' => ((b.data['added'] as int).compareTo(a.data['added'])),
    'Rating' => b.stars.compareTo(a.stars),
    _ => compareNatural(a.title.toLowerCase(), b.title.toLowerCase()),
  };
  @override
  Widget build(BuildContext context) {
    final books = shelf.books;
    final narrow =
        MediaQuery.sizeOf(context).width < (manager == null ? 560 : 650);
    final current = books
        .where((b) => b.status == 'Reading')
        .sorted((a, b) => b.touched.compareTo(a.touched))
        .firstOrNull;
    final visible = books
        .where(
          (b) =>
              (filter == 'All' || filter == b.status) &&
              (series == null || keyFor(b.series) == series) &&
              '${b.title} ${b.name} ${b.format}'.toLowerCase().contains(query),
        )
        .sorted(
          series == null ? compare : (a, b) => compareNatural(a.issue, b.issue),
        );
    final groups = groupBy(
      visible,
      (b) => grouped && series == null ? keyFor(b.series) : b.path,
    ).values.toList();
    final heading = series == null
        ? 'My library'
        : books.firstWhereOrNull((b) => keyFor(b.series) == series)?.series ??
              'Series';
    return PopScope(
      canPop: series == null && selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          setState(selected.isEmpty ? reset : selected.clear);
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: progress.isNotEmpty,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 32),
              child: Column(
                children: [
                  const SizedBox(height: 18),
                  if (selected.isNotEmpty)
                    Row(
                      children: [
                        IconButton(
                          onPressed: () => setState(selected.clear),
                          icon: const Icon(Icons.close),
                        ),
                        Expanded(child: Text('${selected.length} selected')),
                        FilledButton(
                          onPressed: organize,
                          child: const Text('Group into series'),
                        ),
                      ],
                    )
                  else
                    Row(
                      children: [
                        const BrandMark('manareader', 32),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Mana Reader',
                            style: headline.copyWith(fontSize: 22),
                          ),
                        ),
                        if (narrow)
                          PopupMenuButton<String>(
                            tooltip: 'More tools',
                            onSelected: (v) {
                              if (v == 'ai') {
                                configureCleanup(context, manager!);
                              } else if (v == 'desktop') {
                                openManager();
                              } else if (v == 'folder') {
                                imageFolder();
                              } else {
                                connections();
                              }
                            },
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'desktop',
                                child: Text(
                                  manager == null
                                      ? 'Get the Windows app'
                                      : 'ManaShelf',
                                ),
                              ),
                              if (manager != null)
                                const PopupMenuItem(
                                  value: 'ai',
                                  child: Text('AI cleanup preferences'),
                                ),
                              const PopupMenuItem(
                                value: 'folder',
                                child: Text('Import image folder'),
                              ),
                              const PopupMenuItem(
                                value: 'connect',
                                child: Text('Connections'),
                              ),
                            ],
                          )
                        else ...[
                          if (books.isNotEmpty)
                            IconButton(
                              tooltip: manager == null
                                  ? 'Get the Windows app'
                                  : 'ManaShelf',
                              onPressed: openManager,
                              icon: const BrandMark('manashelf', 26),
                            ),
                          if (manager != null)
                            Tooltip(
                              message: 'AI cleanup preferences',
                              child: TextButton.icon(
                                onPressed: () =>
                                    configureCleanup(context, manager!),
                                icon: const Icon(
                                  Icons.auto_awesome_outlined,
                                  size: 20,
                                ),
                                label: const Text('AI'),
                              ),
                            ),
                          IconButton(
                            tooltip: 'Import image folder',
                            onPressed: imageFolder,
                            icon: const Icon(Icons.folder_open),
                          ),
                          IconButton(
                            tooltip: 'Connections',
                            onPressed: () => connections(),
                            icon: const Icon(Icons.cloud_outlined),
                          ),
                        ],
                        if (books.isNotEmpty) ...[
                          IconButton(
                            onPressed: wifi,
                            tooltip: 'Wi-Fi transfer',
                            icon: const Icon(Icons.wifi),
                          ),
                          const SizedBox(width: 8),
                          if (narrow)
                            IconButton.filled(
                              onPressed: pick,
                              tooltip: 'Add books',
                              icon: const Icon(Icons.add),
                            )
                          else
                            add,
                        ],
                      ],
                    ),
                  const SizedBox(height: 16),
                  if (shelf.failed > 0)
                    Text('${shelf.failed} saved entries could not be opened.'),
                  if (progress.isNotEmpty) ...[
                    const LinearProgressIndicator(),
                    Text(progress, maxLines: 1),
                  ],
                  Expanded(
                    child: books.isEmpty
                        ? empty
                        : CustomScrollView(
                            slivers: [
                              if (selected.isEmpty &&
                                  current != null &&
                                  series == null &&
                                  query.isEmpty &&
                                  filter == 'All')
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 24),
                                    child: Material(
                                      color: peach,
                                      borderRadius: BorderRadius.circular(22),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () => read(current),
                                        child: Padding(
                                          padding: const EdgeInsets.all(16),
                                          child: Row(
                                            children: [
                                              SizedBox(
                                                width: 72,
                                                height: 102,
                                                child: cover(current),
                                              ),
                                              const SizedBox(width: 16),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    const Text(
                                                      'CONTINUE READING',
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        letterSpacing: 1.4,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: plum,
                                                      ),
                                                    ),
                                                    Text(
                                                      current.title,
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: headline.copyWith(
                                                        fontSize: 21,
                                                      ),
                                                    ),
                                                    Text(
                                                      'Page ${current.index + 1} of ${current.count}',
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const Icon(
                                                Icons
                                                    .play_circle_filled_rounded,
                                                color: plum,
                                                size: 40,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              SliverToBoxAdapter(
                                child: Column(
                                  children: [
                                    Row(
                                      children: [
                                        if (series != null)
                                          BackButton(
                                            onPressed: () => setState(reset),
                                          ),
                                        Expanded(
                                          child: Text(
                                            heading,
                                            style: headline,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (series == null) ...[
                                          IconButton(
                                            tooltip: grouped
                                                ? 'Show individual books'
                                                : 'Group by series',
                                            onPressed: () => setState(
                                              () => grouped = !grouped,
                                            ),
                                            icon: Icon(
                                              grouped
                                                  ? Icons.library_books
                                                  : Icons.grid_view,
                                            ),
                                          ),
                                          PopupMenuButton<String>(
                                            tooltip: 'Sort books',
                                            initialValue: sort,
                                            onSelected: (s) =>
                                                setState(() => sort = s),
                                            itemBuilder: (_) => [
                                              for (final s in [
                                                'Recent',
                                                'Title',
                                                'Rating',
                                              ])
                                                PopupMenuItem(
                                                  value: s,
                                                  child: Text(s),
                                                ),
                                            ],
                                            icon: const Icon(Icons.sort),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    SearchBar(
                                      controller: search,
                                      hintText: 'Search titles and filenames',
                                      leading: const Icon(Icons.search),
                                      padding: const WidgetStatePropertyAll(
                                        EdgeInsets.symmetric(horizontal: 16),
                                      ),
                                      elevation: const WidgetStatePropertyAll(
                                        0,
                                      ),
                                      backgroundColor:
                                          const WidgetStatePropertyAll(
                                            Color(0xfff2ede7),
                                          ),
                                      onChanged: (s) => setState(
                                        () => query = s.toLowerCase().trim(),
                                      ),
                                      trailing: [
                                        if (query.isNotEmpty)
                                          IconButton(
                                            icon: const Icon(Icons.close),
                                            onPressed: () => setState(() {
                                              search.clear();
                                              query = '';
                                            }),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: Row(
                                        children: [
                                          for (final f in [
                                            'All',
                                            'Unread',
                                            'Reading',
                                            'Finished',
                                          ])
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 8,
                                              ),
                                              child: ChoiceChip(
                                                showCheckmark: false,
                                                label: Text(f),
                                                selected: filter == f,
                                                onSelected: (_) =>
                                                    setState(() => filter = f),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    if (groups.isNotEmpty && selected.isEmpty)
                                      const Padding(
                                        padding: EdgeInsets.only(bottom: 12),
                                        child: Text(
                                          'Hold a cover to select books and group them into a series.',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: plum,
                                          ),
                                        ),
                                      ),
                                    if (groups.isEmpty)
                                      const Text(
                                        'No books match this search or filter.',
                                      ),
                                  ],
                                ),
                              ),
                              SliverGrid.builder(
                                gridDelegate:
                                    const SliverGridDelegateWithMaxCrossAxisExtent(
                                      maxCrossAxisExtent: 205,
                                      mainAxisSpacing: 20,
                                      crossAxisSpacing: 16,
                                      childAspectRatio: .51,
                                    ),
                                itemCount: groups.length,
                                itemBuilder: (_, i) {
                                  final group = groups[i], b = group.first;
                                  final stack = group.length > 1;
                                  return InkWell(
                                    onTap: () => selected.isNotEmpty
                                        ? toggle(group)
                                        : stack
                                        ? setState(() {
                                            reset();
                                            series = keyFor(b.series);
                                          })
                                        : read(b),
                                    onLongPress: () => toggle(group),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              cover(b),
                                              if (selected.containsAll(group))
                                                const ColoredBox(
                                                  color: Color(0x885531ad),
                                                  child: Center(
                                                    child: Icon(
                                                      Icons.check_circle,
                                                      color: Colors.white,
                                                      size: 42,
                                                    ),
                                                  ),
                                                ),
                                              Positioned(
                                                top: 7,
                                                right: 7,
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    color: ink,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                  ),
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 7,
                                                          vertical: 4,
                                                        ),
                                                    child: Text(
                                                      stack
                                                          ? '${group.length} books'
                                                          : b.format,
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 11,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              if (!stack && b.touched > 0)
                                                Align(
                                                  alignment:
                                                      Alignment.bottomCenter,
                                                  child:
                                                      LinearProgressIndicator(
                                                        value: b.done
                                                            ? 1
                                                            : (b.index + 1) /
                                                                  b.count,
                                                      ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        SizedBox(
                                          height: 78,
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      stack
                                                          ? b.series
                                                          : b.title,
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        height: 1.2,
                                                      ),
                                                    ),
                                                    Text(
                                                      stack
                                                          ? 'Series'
                                                          : '${b.status}${b.stars > 0 ? "   ★ ${b.stars}" : ""}',
                                                      style: const TextStyle(
                                                        fontSize: 12,
                                                        color: plum,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              if (!stack && selected.isEmpty)
                                                SizedBox(
                                                  width: 34,
                                                  child: IconButton(
                                                    padding: EdgeInsets.zero,
                                                    tooltip: 'Book details',
                                                    onPressed: () => edit(b),
                                                    icon: const Icon(
                                                      Icons.more_vert,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
