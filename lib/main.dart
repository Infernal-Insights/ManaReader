import 'dart:async';
import 'dart:io';
import 'package:collection/collection.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:path_provider/path_provider.dart';
import 'brand.dart';
import 'desktop_access.dart';
import 'library_welcome.dart';
import 'catalog.dart';
import 'library_duplicates.dart';
import 'device_budget.dart';
import 'backup_dialog.dart';
import 'categories.dart';
import 'category_dialogs.dart';
import 'reader.dart';
import 'transfer.dart';
import 'book_translation.dart';
import 'local_librarian.dart' show TranslationHardware;
import 'translation_workspace.dart';
import 'wifi_sync.dart';
import 'wifi_page.dart';
import 'manager.dart';
import 'desktop.dart';
import 'formats.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
import 'private_access.dart';
import 'private_library.dart';
import 'windows_open.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

const _shelfRoute = '/manaserver';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Unseal and third-party components',
    ], await rootBundle.loadString('assets/licenses/unseal-notices.txt'));
    for (final family in const {
      'dm-sans': 'DM Sans',
      'fraunces': 'Fraunces',
    }.entries) {
      final text = await rootBundle.loadString(
        'site/assets/fonts/${family.key}-LICENSE.txt',
      );
      yield LicenseEntryWithLineBreaks([family.value], text);
    }
  });
  final dir = await getApplicationSupportDirectory();
  final root = Directory('${dir.path}/shelf');
  (await DeviceBudget.read(root)).activate();
  final accessReady = await macAccess.restore();
  final shelf = await Shelf.open(root);
  final hardware = Platform.isWindows ? TranslationHardware(root) : null;
  final book = Platform.isWindows ? windowsBookArgument(arguments) : null;
  runApp(
    ManaReader(
      shelf,
      accessReady: accessReady,
      initialBook: book,
      startInManaServer: book == null && arguments.any(isServerLaunch),
      hardware: hardware,
    ),
  );
  // Both desktop entry points share this first-run calibration.
  if (hardware != null) unawaited(hardware.start());
}

class ManaReader extends StatefulWidget {
  const ManaReader(
    this.shelf, {
    super.key,
    this.startInManaServer = false,
    this.initialBook,
    this.accessReady = true,
    this.hardware,
  });
  final TranslationHardware? hardware;
  final Shelf shelf;
  final bool startInManaServer;
  final String? initialBook;
  final bool accessReady;

  @override
  State<ManaReader> createState() => _ManaReaderState();
}

class _ManaReaderState extends State<ManaReader> with WidgetsBindingObserver {
  final _desktopKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(wireless.start());
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
  }

  late final TranslationQueue? translations = manager == null
      ? null
      : TranslationQueue(widget.shelf, manager!);

  late final WifiNode wireless = manager == null
      ? ReaderLink(widget.shelf)
      : ShelfHost(widget.shelf, manager!);

  late final Manager? manager = hasManaServer
      ? Manager(
          widget.shelf.root,
          reader: widget.shelf,
          hardware: widget.hardware,
        )
      : null;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    wireless.dispose();
    translations?.dispose();
    manager?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WifiScope(
    node: wireless,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Mana Reader',
      theme: readerTheme,
      builder: (context, child) => translations == null
          ? child!
          : TranslationWorkspace(queue: translations!, child: child!),
      home: Library(
        widget.shelf,
        initialBook: widget.initialBook,
        desktopKey: _desktopKey,
        manager: manager,
        accessReady: widget.accessReady,
      ),
      initialRoute: manager != null && widget.startInManaServer
          ? _shelfRoute
          : '/',
      routes: {
        if (manager != null)
          _shelfRoute: (_) =>
              DesktopManager(manager!, widget.shelf, key: _desktopKey),
      },
    ),
  );
}

/// Avoid opening archive files that only flash by during a fling.
class _VisibleCover extends StatefulWidget {
  const _VisibleCover({
    required super.key,
    required this.defer,
    required this.load,
    required this.builder,
  });
  final bool defer;
  final Future<void> Function() load;
  final AsyncWidgetBuilder<void> builder;
  @override
  State<_VisibleCover> createState() => _VisibleCoverState();
}

class _VisibleCoverState extends State<_VisibleCover> {
  Future<void>? future;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    if (widget.defer) {
      timer = Timer(const Duration(milliseconds: 120), loadVisible);
    } else {
      future = widget.load();
    }
  }

  void loadVisible() {
    if (!mounted) return;
    if (Scrollable.recommendDeferredLoadingForContext(context)) {
      timer = Timer(const Duration(milliseconds: 120), loadVisible);
      return;
    }
    final pending = widget.load();
    setState(() {
      future = pending;
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<void>(future: future, builder: widget.builder);
}

class Library extends StatefulWidget {
  const Library(
    this.shelf, {
    super.key,
    this.manager,
    this.mainShelf,
    this.initialBook,
    this.desktopKey,
    this.accessReady = true,
    this.lock,
  });
  final Shelf shelf;
  final Manager? manager;
  final Shelf? mainShelf;
  final GlobalKey? desktopKey;
  final String? initialBook;
  final bool accessReady;
  final VoidCallback? lock;
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  Shelf get shelf => widget.shelf;
  Manager? get manager => widget.manager;
  bool get private => widget.mainShelf != null;
  late final access = PrivateAccess(shelf.libraryRoot);
  String get moveLabel =>
      private ? 'Move to main library' : 'Move to private library';

  void pruneAccess() {
    if (Platform.isMacOS && manager != null && !private) {
      unawaited(
        macAccess.prune(
          shelf,
          manager!.roots,
          downloads: manager!.downloadPath,
        ),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    pruneAccess();
    if (!private && (Platform.isWindows || widget.initialBook != null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.initialBook case final path?) unawaited(openDocument(path));
        if (Platform.isWindows) {
          windowsLaunchChannel.setMessageHandler((value) async {
            if (!mounted || value is! String) return null;
            if (value == '--reader' || isServerLaunch(value)) {
              final desktop = widget.desktopKey?.currentContext;
              final navigator = Navigator.of(context);
              if (value == '--reader') {
                if (desktop != null &&
                    ModalRoute.of(desktop)?.isCurrent == true) {
                  await navigator.maybePop();
                }
              } else if (desktop == null &&
                  (ModalRoute.of(context)?.isCurrent == true ||
                      _reader?.isCurrent == true)) {
                unawaited(openManager());
              } else if (desktop != null && _reader?.isCurrent == true) {
                await navigator.maybePop();
              }
            } else if (windowsBookArgument([value]) case final path?) {
              await openDocument(path);
            }
            return null;
          });
        }
      });
    }
    if (!widget.accessReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          snack(
            'Some books are unavailable. Reconnect the drive or choose the original folder or files again.',
          );
        }
      });
    }
  }

  WifiNode? wireless;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (private) return;
    wireless = WifiScope.of(context);
    wireless?.refreshLibrary = () {
      if (mounted) setState(() {});
    };
    final link = wireless;
    if (link is ReaderLink) {
      final route = ModalRoute.of(context);
      link.libraryReady = () =>
          mounted &&
          route?.isCurrent == true &&
          progress.isEmpty &&
          !_removing &&
          selected.isEmpty;
    }
  }

  Future<void> openPrivate() async {
    if (private || !mounted) return;
    await protectPrivateWindow(true);
    try {
      if (!mounted ||
          !await requestPrivateAccess(context, access) ||
          !mounted) {
        return;
      }
      final hidden = shelf.loadPrivateLibrary();
      final route = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        allowSnapshotting: false,
        pageBuilder: (_, _, _) => PrivateSession(
          access: access,
          builder: (close) => Library(hidden, mainShelf: shelf, lock: close),
        ),
      );
      await Navigator.of(context).push(route);
      await route.completed;
      pruneAccess();
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) {
        snack('Couldn’t open the private library. Check device storage.');
      }
    } finally {
      await protectPrivateWindow(false);
    }
  }

  Future<void> moveBooks(Iterable<Book> targets) async {
    final batch = targets.toList(growable: false);
    if (batch.isEmpty || progress.isNotEmpty) return;
    if (private) {
      final confirm = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (c) => AlertDialog(
          title: const Text('Move to main library?'),
          content: Text(
            '${batch.length} ${batch.length == 1 ? "book will" : "books will"} be visible without a PIN, including covers and reading progress.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Move'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    } else {
      await protectPrivateWindow(true);
      try {
        if (!mounted ||
            !await requestPrivateAccess(
              context,
              access,
              moving: batch.length,
            ) ||
            !mounted) {
          return;
        }
      } finally {
        await protectPrivateWindow(false);
      }
    }
    if (!mounted) return;
    setState(() => progress = 'Moving books…');
    try {
      final target = widget.mainShelf ?? shelf.loadPrivateLibrary();
      final failed = await shelf.moveBooksTo(target, batch);
      if (!mounted) return;
      setState(() {
        endSelection();
        reset();
        _loading.removeWhere((b, _) => !shelf.books.contains(b));
        if (failed.isNotEmpty) {
          selected.addAll(failed.where(shelf.books.contains));
          selecting = selected.isNotEmpty;
        }
      });
      final count = batch.length - failed.length;
      if (failed.isNotEmpty) {
        snack(
          'Moved $count of ${batch.length}. Check for duplicates or unavailable files.',
        );
      } else {
        snack(
          private
              ? 'Moved to main library.'
              : 'Moved to private library. Open it from Library settings.',
        );
      }
    } catch (_) {
      if (mounted) {
        snack('Couldn’t move books. Check library storage and try again.');
      }
    } finally {
      if (mounted) setState(() => progress = '');
    }
  }

  Future<void> openManager() async {
    if (manager == null) {
      await companionGuide(context, wifi);
      return;
    }
    final before = shelf.books.toSet();
    await Navigator.pushNamed(context, _shelfRoute);
    if (!mounted) return;
    setState(() {
      if (shelf.books.length != before.length ||
          !before.containsAll(shelf.books) ||
          series != null && !shelf.books.any((b) => b.seriesKey == series)) {
        reset();
      }
    });
  }

  Future<void> imageFolder() async {
    setState(() => progress = 'Choosing an image folder…');
    Directory? stage;
    String? path;
    try {
      path = Platform.isIOS
          ? await pickBookFolder()
          : await FilePicker.platform.getDirectoryPath();
      if (path == null || !mounted) {
        return;
      }
      if (manager?.isPrivatePath(path) == true) {
        snack('Open Private library to add images from this folder.');
        return;
      }
      setState(() => progress = 'Collecting images…');
      stage = await Directory.systemTemp.createTemp('mana-folder-');
      final file = await packFolder(Directory(path), stage);
      final book = await shelf.add('${p.basename(path)}.cbz', file.openRead());
      if (mounted) {
        if (book != null) setState(reset);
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
      try {
        if (path != null && Platform.isIOS) await releaseBookFolder();
        if (stage != null) {
          await stage.delete(recursive: true);
        }
      } finally {
        if (mounted) setState(() => progress = '');
      }
    }
  }

  String query = '', filter = 'All', sort = 'Recent', progress = '';
  String? series;
  final labelFilters = <BookLabelKind, LibraryLabelFilter>{};
  bool grouped = true;
  String collection = 'All collections';
  String coverSize = 'Standard covers';
  Set<String> _completed = {};
  Set<String> _unreadSeries = {};
  Set<String> _nextSeries = {};
  bool inCollection(Book b) => switch (collection) {
    'Favorites' => b.data['favorite'] == true,
    'Bookmarked' => (b.data['bookmarks'] as List?)?.isNotEmpty == true,
    'Recently added' =>
      (b.data['added'] as int? ?? 0) >=
          DateTime.now()
              .subtract(const Duration(days: 30))
              .millisecondsSinceEpoch,
    'Four stars & up' => b.stars >= 4,
    'Unread series' => _unreadSeries.contains(b.seriesKey),
    'Completed series' => _completed.contains(b.seriesKey),
    'New volumes to read' =>
      _nextSeries.contains(b.seriesKey) && b.status == 'Unread',
    _ => true,
  };
  final search = TextEditingController();
  Timer? _searchTimer;
  void searchChanged(String text) {
    _searchTimer?.cancel();
    final next = text.toLowerCase().trim();
    if (next.isEmpty || shelf.books.length < 1000) {
      setState(() => query = next);
      return;
    }
    _searchTimer = Timer(const Duration(milliseconds: 160), () {
      if (mounted && search.text == text) setState(() => query = next);
    });
  }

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
      useRootNavigator: false,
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
    if (!private && Platform.isWindows) {
      windowsLaunchChannel.setMessageHandler(null);
    }
    wireless?.refreshLibrary = null;
    final link = wireless;
    if (link is ReaderLink) link.libraryReady = null;
    _searchTimer?.cancel();
    _refreshLabels?.cancel();
    search.dispose();
    super.dispose();
  }

  void snack(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  void reset() {
    collection = 'All collections';
    series = null;
    labelFilters.clear();
    query = '';
    search.clear();
    filter = 'All';
  }

  Future<void> pick() async {
    final choice = await chooseSource(context, private: private);
    if (!mounted) return;
    switch (choice) {
      case AddSource.folder:
        await bookFolder();
      case AddSource.images:
        await imageFolder();
      case AddSource.files:
        await pickFiles();
      case AddSource.transfer:
        await wifi();
      case null:
        return;
    }
  }

  Future<void> bookFolder() async {
    String? folder;
    try {
      folder = await pickBookFolder();
      if (folder == null || !mounted) return;
      final before = shelf.books.length;
      await showDialog<int>(
        context: context,
        useRootNavigator: false,
        barrierDismissible: false,
        builder: (_) => FolderDialog(
          shelf,
          folder,
          manager?.approved ?? const {},
          matches: manager?.matches ?? const {},
          isPrivateSource: manager?.isPrivatePath,
        ),
      );
      pruneAccess();
      if (mounted && shelf.books.length > before) setState(reset);
    } catch (_) {
      if (mounted) {
        snack('Could not open the folder picker. Try Choose files instead.');
      }
    } finally {
      if (folder != null && Platform.isIOS) await releaseBookFolder();
    }
  }

  Future<void> pickFiles() async {
    setState(() => progress = 'Choosing files…');
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (result == null || !mounted) {
        return;
      }
      final allowed = result.files
          .where(
            (file) =>
                file.path == null || manager?.isPrivatePath(file.path!) != true,
          )
          .toList();
      if (allowed.length != result.files.length) {
        snack('Skipped private files. Open Private library to add them.');
      }
      final images = allowed
          .where((f) => isImage(f.name))
          .sorted((a, b) => compareNatural(a.name, b.name));
      final imports = allowed.where((f) => !isImage(f.name)).toList();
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
          if (b != null) setState(reset);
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
      final before = shelf.books.length;
      await showDialog<int>(
        context: context,
        useRootNavigator: false,
        barrierDismissible: false,
        builder: (_) => FolderDialog(
          shelf,
          null,
          manager?.approved ?? const {},
          matches: manager?.matches ?? const {},
          selection: FolderScan(picked, unavailable),
        ),
      );
      pruneAccess();
      if (mounted && shelf.books.length > before) setState(reset);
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

  bool get hasPairedPc =>
      !private && wireless is ReaderLink && (wireless as ReaderLink).pc != null;

  Future<void> wifi({bool settings = false}) async {
    Book? open;
    final before = shelf.books.toSet();
    final link = wireless;
    if (!private && link is ReaderLink) {
      open = await openWifi(context, link, settings: settings);
    } else {
      await receiveBooks(context, shelf);
    }
    if (mounted) {
      setState(() {
        if (shelf.books.length != before.length ||
            !before.containsAll(shelf.books)) {
          reset();
        }
      });
      if (open != null && shelf.books.contains(open)) await read(open);
    }
  }

  bool _removing = false;

  String removalLabel(Iterable<Book> books) {
    if (books.isEmpty) return 'Remove selected';
    final action = books.any((book) => book.linked) ? 'Remove' : 'Delete';
    return '$action ${books.length} ${books.length == 1 ? "book" : "books"}';
  }

  bool matchesFields(Book book) =>
      inCollection(book) &&
      (filter == 'All' || filter == book.status) &&
      (series == null || book.seriesKey == series) &&
      (query.isEmpty ||
          '${book.title} ${book.name} ${formatLabel(book.name)}'
              .toLowerCase()
              .contains(query) ||
          BookLabelKind.values.any(
            (kind) => book
                .labels(kind)
                .any((value) => value.toLowerCase().contains(query)),
          ));

  bool matchesView(Book book) =>
      matchesFields(book) &&
      labelFilters.values.every((label) => label.matches(book));

  Future<void> browse([BookLabelKind initial = BookLabelKind.genre]) async {
    final choice = await browseLabels(
      context,
      shelf.books.where(matchesFields).toList(),
      labelFilters,
      initialKind: initial,
      onAddLabels: (kind) {
        if (!mounted) return;
        setState(() {
          selecting = true;
          labelTask = kind;
        });
      },
    );
    if (mounted && choice != null) {
      setState(() => labelFilters[choice.kind] = choice);
    }
  }

  bool hasLabels(Book book, BookLabelKind kind, List<String> values) => book
      .labels(kind)
      .map(categoryKey)
      .toSet()
      .containsAll(values.map(categoryKey));

  Future<void> addLabels(BookLabelKind kind) async {
    final targets = selected.toList(growable: false);
    if (targets.isEmpty || progress.isNotEmpty) return;
    final picked = await chooseBookLabels(
      context,
      kind: kind,
      available: shelf.labels(kind),
      bookCount: targets.length,
      hiddenCount: targets.where((b) => !matchesView(b)).length,
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    setState(() => progress = 'Adding ${kind.key}…');
    final failed = await shelf.updateLabels(kind, targets, picked);
    if (!mounted) return;
    final incomplete = targets.where((b) => !hasLabels(b, kind, picked)).toSet()
      ..addAll(failed);
    setState(() {
      progress = '';
      if (labelTask == kind &&
          incomplete.isEmpty &&
          labelFilters[kind]?.label == null) {
        labelFilters.remove(kind);
      }
      endSelection();
      if (incomplete.isNotEmpty) {
        selecting = true;
        selected.addAll(incomplete);
      }
    });
    if (incomplete.isEmpty) {
      snack(
        '${kind.title} saved for ${targets.length} ${targets.length == 1 ? "book" : "books"}.',
      );
    } else {
      snack(
        'Some ${kind.key} could not be saved. ${incomplete.length} still selected. '
        '${failed.isEmpty ? "Each book supports $maxCategoriesPerBook ${kind.key}." : "Check library access and try again."}',
      );
    }
  }

  Future<void> openSupportPage(String page) async {
    final url = Uri.https('www.manareader.com', '/$page/');
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } on PlatformException {
      // A browser may be unavailable on this device.
    }
    if (mounted) snack('Could not open the page. Visit $url in a browser.');
  }

  Future<void> librarySettings() async {
    final count = shelf.books.length;
    final clear = await showDialog<String>(
      context: context,
      useRootNavigator: false,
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
              const SizedBox(height: 12),
              if (Platform.isWindows && !private)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.open_in_new, color: teal),
                  title: const Text('Default apps in Windows'),
                  subtitle: const Text(
                    'Choose Mana Reader for comics and ebooks.',
                  ),
                  onTap: () async {
                    final url = Uri.parse(
                      'ms-settings:defaultapps?registeredAppUser=Mana%20Reader',
                    );
                    try {
                      if (await launchUrl(
                        url,
                        mode: LaunchMode.externalApplication,
                      )) {
                        return;
                      }
                    } on PlatformException {
                      // Fall back to directions on older installations.
                    }
                    if (mounted) {
                      snack('Open Windows Settings → Apps → Default apps.');
                    }
                  },
                ),
              if (count > 1)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.file_copy_outlined, color: teal),
                  title: const Text('Find duplicates'),
                  subtitle: const Text(
                    'Compare files, ZIP and CBZ pages, and issue numbers.',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, 'duplicates'),
                ),
              if (!private && wireless is ReaderLink)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.sync_rounded, color: teal),
                  title: const Text('Wi-Fi sync'),
                  subtitle: Text(
                    (wireless as ReaderLink).pc == null
                        ? 'Pair once with Mana Server'
                        : 'Manage downloads and reading progress',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, 'sync'),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.lock_outline_rounded, color: teal),
                title: Text(private ? 'Change private PIN' : 'Private library'),
                subtitle: private ? null : const Text('Hide books with a PIN.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(c, 'private'),
              ),
              if (!private)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.speed_outlined, color: teal),
                  title: const Text('Potato Phone mode'),
                  subtitle: Text(
                    '${DeviceBudget.current.label} · Use less memory and storage',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, 'performance'),
                ),
              if (!private)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.save_alt_outlined, color: teal),
                  title: const Text('Back up & restore'),
                  subtitle: const Text('Save main-library books and progress.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, 'backup'),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.privacy_tip_outlined),
                title: const Text('Privacy policy'),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => openSupportPage('privacy'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.help_outline),
                title: const Text('Help & support'),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => openSupportPage('support'),
              ),
              if (manager == null && !private)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const BrandMark('manaserver', 26),
                  title: const Text('Mana Server for Windows'),
                  subtitle: const Text(
                    'Optional tools for organizing books on your PC.',
                  ),
                  onTap: () {
                    Navigator.pop(c);
                    openManager();
                  },
                ),
              const Divider(height: 24),
              Text(
                private
                    ? 'Clear books, progress and ratings from the private library only. The PIN stays in place.'
                    : 'Clear books, progress and ratings from your main library. Private books and original files stay in place.'
                          '${manager == null ? "" : " Mana Server sources stay connected."}',
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(c).colorScheme.error,
            ),
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('Clear library'),
            onPressed: count == 0 ? null : () => Navigator.pop(c, 'clear'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (clear == 'duplicates' && mounted) {
      bool visible(Book b) =>
          private || !b.linked || manager?.isPrivatePath(b.path) != true;
      final review = await Navigator.of(context).push<DuplicateRemoval>(
        MaterialPageRoute(
          builder: (_) => LibraryDuplicates(shelf, visible: visible),
        ),
      );
      if (review == null || !mounted) return;
      await remove(
        review.books,
        validate: () async =>
            review.books.every(visible) && await review.stillSafe(shelf),
      );
    } else if (clear == 'sync' && !private && mounted) {
      await wifi(settings: true);
    } else if (clear == 'backup' && !private && mounted) {
      final before = shelf.books.length;
      await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        barrierDismissible: false,
        builder: (_) =>
            BackupDialog(shelf, isPrivateSource: manager?.isPrivatePath),
      );
      if (mounted && before != shelf.books.length) setState(reset);
    } else if (clear == 'performance' && !private && mounted) {
      final device = await DeviceBudget.read(shelf.root);
      if (!mounted) return;
      final mode = await choosePotatoMode(context, device);
      if (mode == null || !mounted) return;
      try {
        await device.withMode(mode).save(shelf.root);
        if (mounted) setState(() {});
      } on FileSystemException {
        if (mounted) snack('Could not save this preference. Check free space.');
      }
    } else if (clear == 'private' && mounted) {
      if (private) {
        if (await requestPrivateAccess(context, access, change: true) &&
            mounted) {
          snack('Private PIN updated.');
        }
      } else {
        await openPrivate();
      }
    } else if (clear == 'clear' && mounted) {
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
      useRootNavigator: false,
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
                  '${book.linked ? "Linked file" : "Library copy"} · ${book.linked ? book.path : book.name}',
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
    Future<bool> Function()? validate,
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
      if (validate != null) {
        setState(() => progress = 'Verifying remaining copies…');
        var safe = false;
        try {
          safe = await validate();
        } catch (_) {
          safe = false;
        }
        if (!mounted) return;
        if (!safe) {
          setState(() => progress = '');
          snack(
            'A book changed, is open or is no longer available. Check duplicates again.',
          );
          return;
        }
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
      pruneAccess();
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
          useRootNavigator: false,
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

  late bool _startingDocument = widget.initialBook != null;
  int _launch = 0;
  PageRoute<bool>? _reader;

  Future<void> openDocument(String path) async {
    final request = ++_launch;
    try {
      final book = await windowsBook(shelf, manager, path);
      if (!mounted || request != _launch || book.reading) return;
      if (book.linked) await book.openLink();
      if (!mounted || request != _launch || book.reading) return;
      unawaited(showReader(book, external: true));
    } on FormatException catch (e) {
      if (mounted && request == _launch) {
        snack('Could not open this book. ${e.message}');
      }
    } catch (_) {
      if (mounted && request == _launch) {
        snack('Could not open this book. Check the file and its location.');
      }
    } finally {
      if (mounted && request == _launch) {
        setState(() => _startingDocument = false);
      }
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
    await showReader(b);
  }

  Future<void> showReader(Book b, {bool external = false}) async {
    final reader = Reader(
      b,
      showDirectionTip: takeDirectionTip(b),
      firstOpen: takeTouchGuide(),
    );
    final navigator = Navigator.of(context);
    final previous = _reader;
    final PageRoute<bool> route = external
        ? PageRouteBuilder<bool>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => reader,
          )
        : MaterialPageRoute<bool>(builder: (_) => reader);
    _reader = route;
    final finished = external && previous?.isCurrent == true
        ? await navigator.pushReplacement<bool, bool>(route)
        : await navigator.push<bool>(route);
    if (_reader == route) _reader = null;
    b.releaseText();
    if (!mounted) {
      return;
    }
    setState(() {});
    if (finished == true) await completedBook(b);
    final link = wireless;
    if (mounted && link is ReaderLink) link.schedule();
  }

  bool takeTouchGuide() {
    final marker = File(p.join(shelf.libraryRoot.path, '.touch-guide-seen'));
    if (marker.existsSync()) return false;
    try {
      marker.createSync(exclusive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  // The tip belongs to the library, even if its first book is later removed.
  // Leave ongoing reads, single pages and vertical strips uninterrupted.
  bool takeDirectionTip(Book book) {
    if (book.scrolled || book.count < 2 || book.touched > 0) return false;
    final seen = File(p.join(shelf.root.path, '.direction-tip-seen'));
    if (seen.existsSync()) return false;
    try {
      seen.createSync(exclusive: true);
      return true;
    } on FileSystemException {
      // A missing preference must never prevent reading a book.
      return false;
    }
  }

  Widget rating(int stars, ValueChanged<int> onChange) => Wrap(
    children: [
      for (int i = 1; i <= 5; i++)
        IconButton(
          tooltip: i == 1 ? '1 star' : '$i stars',
          onPressed: () => onChange(stars == i ? 0 : i),
          icon: Icon(
            stars >= i ? Icons.star_rounded : Icons.star_border_rounded,
            color: const Color(0xffbb6524),
            size: 28,
          ),
        ),
    ],
  );

  Widget removeAction(BuildContext c, Book book) {
    final label = book.linked ? 'Remove from library' : 'Delete library copy';
    void choose() => Navigator.pop(c, 'delete');
    final color = Theme.of(c).colorScheme.error;
    if (MediaQuery.sizeOf(c).width < 500 ||
        MediaQuery.textScalerOf(c).scale(14) > 17) {
      return IconButton(
        tooltip: label,
        color: color,
        onPressed: choose,
        icon: const Icon(Icons.delete_outline),
      );
    }
    return TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: color),
      onPressed: choose,
      label: Text(label),
      icon: const Icon(Icons.delete_outline),
    );
  }

  Future<void> completedBook(Book b) async {
    final next = nextInSeries(b, shelf.books);
    final action = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: const Text('Book finished'),
          content: SizedBox(
            width: 390,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  b.series,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (b.issue.isNotEmpty && b.issue != b.series)
                  Text(b.issue, style: const TextStyle(color: teal)),
                const SizedBox(height: 16),
                const Text(
                  'Your rating',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                rating(b.stars, (stars) {
                  final original = b.stars;
                  b.data['stars'] = stars;
                  try {
                    b.save();
                    setState(() {});
                    update(() {});
                  } on FileSystemException {
                    b.data['stars'] = original;
                    snack('Could not save your rating. Check library access.');
                  }
                }),
                if (next != null) ...[
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(c, 'next'),
                    icon: const Icon(Icons.menu_book_rounded),
                    label: Text('Read next · ${next.issue}'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            removeAction(c, b),
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'delete') await remove([b]);
    if (action == 'next' && next != null && shelf.books.contains(next)) {
      await read(next);
    }
  }

  bool get windowsTools =>
      Platform.isWindows && manager != null && !private && !shelf.isPrivate;

  Future<void> sendSelected(Iterable<Book> selection) async {
    final host = wireless;
    if (!windowsTools || host is! ShelfHost || selection.isEmpty) return;
    final batch = selection.toList();
    while (mounted) {
      final target = await choosePairedReader(context, host, batch.length);
      if (!mounted || target == null) return;
      if (target == 'settings') {
        await openWifi(context, host);
        if (!mounted || host.devices.isEmpty) return;
        continue;
      }
      try {
        await host.queueLibraryBooks(target, batch);
        if (!mounted) return;
        if (selecting) setState(endSelection);
        final next = host.enabled && host.active
            ? 'Ready for the next Wi-Fi sync.'
            : 'Turn on sharing in Mana Server to deliver.';
        snack(
          'Queued ${batch.length} for Mana Reader ${shortId(target)}. $next',
        );
      } on FormatException catch (e) {
        if (mounted) snack(e.message);
      } on IOException {
        if (mounted) {
          snack(
            'Could not queue these books. Check file access and disk space.',
          );
        }
      }
      return;
    }
  }

  void translateBook(Book b) {
    if (!windowsTools || !canTranslateBook(shelf, manager!, b)) return;
    final queue = TranslationScope.of(context);
    if (queue == null) {
      snack('Open Mana Reader on Windows to translate a book.');
      return;
    }
    queue.enqueue(b);
    if (selecting) setState(endSelection);
  }

  Widget windowsActions(List<Book> books, {ValueChanged<String>? choose}) {
    final single = books.singleOrNull;
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      children: [
        FilledButton.icon(
          onPressed: choose == null
              ? () => sendSelected(books)
              : () => choose('send'),
          icon: const Icon(Icons.send_rounded, size: 18),
          label: const Text('Send to device'),
        ),
        if (single != null && canTranslateBook(shelf, manager!, single))
          OutlinedButton.icon(
            onPressed: choose == null
                ? () => translateBook(single)
                : () => choose('translate'),
            icon: const Icon(Icons.translate_rounded, size: 18),
            label: const Text('Translate this book'),
          ),
      ],
    );
  }

  Future<void> edit(Book b) async {
    final originalName = b.series, originalIssue = b.issue;
    final format = b.isMana ? 'Mana book' : b.format;
    String? labelError;
    Future<void> editLabels(
      BuildContext c,
      StateSetter update,
      BookLabelKind kind,
    ) async {
      final picked = await chooseBookLabels(
        c,
        kind: kind,
        initial: b.labels(kind),
        available: shelf.labels(kind),
        doneLabel: 'Save ${kind.key}',
      );
      if (picked == null || !mounted) return;
      final failed = await shelf.updateLabels(kind, [b], picked, replace: true);
      if (!mounted) return;
      setState(() {});
      if (c.mounted) {
        update(
          () => labelError = failed.isEmpty
              ? null
              : 'Could not save ${kind.key}. Check library access and try again.',
        );
      }
    }

    var name = b.series,
        issue = b.issue,
        favorite = b.data['favorite'] == true,
        stars = b.stars,
        done = b.done,
        all = false,
        rtl = b.rtl;
    final related = shelf.books
        .where((x) => keyFor(x.series) == keyFor(name))
        .toList();
    final action = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          title: const Text('Book details'),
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
                              b.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (b.title != b.name)
                              Text(
                                b.name,
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 13,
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
                  if (windowsTools) ...[
                    const SizedBox(height: 14),
                    windowsActions(
                      [b],
                      choose: (action) {
                        if (name != originalName ||
                            issue != originalIssue ||
                            stars != b.stars ||
                            done != b.done ||
                            favorite != (b.data['favorite'] == true) ||
                            rtl != b.rtl) {
                          update(
                            () => labelError =
                                'Save your edits before using book actions.',
                          );
                          return;
                        }
                        Navigator.pop(c, action);
                      },
                    ),
                  ],
                  if (b.linked)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: SelectableText(
                        b.path,
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      private
                          ? Icons.lock_open_rounded
                          : Icons.lock_outline_rounded,
                      color: teal,
                    ),
                    title: Text(moveLabel),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(c, 'move'),
                  ),
                  const SizedBox(height: 6),
                  Material(
                    color: Colors.white,
                    shape: RoundedRectangleBorder(
                      side: const BorderSide(color: rule),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (final kind in BookLabelKind.values) ...[
                          if (kind.index != 0)
                            const Divider(height: 1, color: rule),
                          BookLabelRow(
                            kind,
                            b.labels(kind),
                            onTap: () => editLabels(c, update, kind),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (labelError != null)
                    Text(
                      labelError!,
                      style: TextStyle(color: Theme.of(c).colorScheme.error),
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'Genres and categories save as you edit them.',
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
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
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Favorite'),
                    value: favorite,
                    onChanged: (v) => update(() => favorite = v),
                  ),
                  const Text(
                    'Your rating',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  rating(stars, (value) => update(() => stars = value)),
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
            removeAction(c, b),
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
    if (mounted && action == 'send') await sendSelected([b]);
    if (mounted && action == 'translate') translateBook(b);
    if (action == 'move' && mounted) await moveBooks([b]);
    if (action == 'delete') {
      if (mounted) await remove([b]);
    }
    if (action == 'save') {
      if (originalIssue != issue) {
        b.data['customLabels'] = true;
        b.data['issue'] = issue;
      }
      if (rtl != b.rtl) b.data['directionOverride'] = true;
      b.data.addAll({
        'stars': stars,
        'done': done,
        'rtl': rtl,
        'favorite': favorite,
      });
      for (final x in all ? related : [b]) {
        if (name != originalName || all) {
          x.data['customLabels'] = true;
          x.data['series'] = name;
        }
        x.save();
      }
      setState(() {
        if (series != null) {
          series = b.seriesKey;
        }
      });
    }
  }

  bool selecting = false;
  BookLabelKind? labelTask;

  void endSelection() {
    selected.clear();
    labelTask = null;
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
              !shelf.books.any((book) => book.seriesKey == series)) {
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
      return _VisibleCover(
        key: ObjectKey(b),
        defer: DeviceBudget.potato || shelf.books.length >= 1000,
        load: () => _loading.putIfAbsent(b, () => _loadCover(b)),
        builder: (_, snapshot) {
          if (snapshot.connectionState == ConnectionState.done &&
              !snapshot.hasError) {
            return cachedCover(b);
          }
          return ColoredBox(
            color: ice,
            child: Center(
              child: Icon(
                snapshot.hasError
                    ? Icons.broken_image_outlined
                    : Icons.menu_book_rounded,
                size: 38,
                color: teal,
              ),
            ),
          );
        },
      );
    }
    return cachedCover(b);
  }

  Widget cachedCover(Book b) => ColoredBox(
    color: ice,
    child: Image(
      image: DeviceBudget.current.cover(b.cover),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, _, _) => const Center(
        child: Icon(Icons.menu_book_rounded, size: 38, color: teal),
      ),
    ),
  );

  Widget get empty => private
      ? PrivateWelcome(add: pick, receive: wifi)
      : LibraryWelcome(
          addBooks: pick,
          addFolder: bookFolder,
          transfer: wifi,
          openShelf: openManager,
          hasManaServer: manager != null,
          paired: hasPairedPc,
        );

  Widget selectionToolbar(bool narrow) {
    final canAct = selected.isNotEmpty && progress.isEmpty;
    if (labelTask case final kind?) {
      return Row(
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
          Flexible(
            child: FilledButton(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              onPressed: canAct ? () => addLabels(kind) : null,
              child: Text('Add ${kind.key}', textAlign: TextAlign.center),
            ),
          ),
        ],
      );
    }
    final showLabel = MediaQuery.sizeOf(context).width >= 1000 && !narrow;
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
        IconButton(
          tooltip: moveLabel,
          icon: Icon(
            private ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
          ),
          onPressed: canAct ? () => moveBooks(selected) : null,
        ),
        PopupMenuButton<BookLabelKind>(
          tooltip: 'Add labels',
          enabled: canAct,
          onSelected: addLabels,
          icon: showLabel ? null : const Icon(Icons.new_label_outlined),
          itemBuilder: (_) => [
            for (final kind in BookLabelKind.values)
              PopupMenuItem(
                value: kind,
                child: Row(
                  children: [
                    Icon(kind.icon, color: teal, size: 20),
                    const SizedBox(width: 10),
                    Flexible(child: Text('Add ${kind.key}')),
                  ],
                ),
              ),
          ],
          child: showLabel
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.new_label_outlined,
                        color: canAct ? teal : muted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Add labels',
                        style: TextStyle(
                          color: canAct ? teal : muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(Icons.arrow_drop_down, color: canAct ? teal : muted),
                    ],
                  ),
                )
              : null,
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
    final width = MediaQuery.sizeOf(context).width;
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    final showServer = hasPairedPc || (!private && wireless is ReaderLink);
    final compact = narrow || (showServer && width < 760);
    final labels = width >= 1040 && scaled <= 17;
    final showShelf = hasBooks && manager != null;
    final labelShelf =
        labels || manager != null && width >= 480 && scaled <= 17;
    // Keep the full server name visible on small phones and at large text sizes.
    final stacked =
        hasBooks && showServer && (width < 500 || (scaled > 17 && width < 760));
    final serverButton = Tooltip(
      message: manaServerName,
      excludeFromSemantics: true,
      child: TextButton.icon(
        onPressed: wifi,
        style: TextButton.styleFrom(
          backgroundColor: ocean,
          foregroundColor: mint,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        ),
        icon: const BrandMark('manaserver', 26),
        label: const Text(manaServerName, textAlign: TextAlign.center),
      ),
    );
    final addButton = FilledButton.icon(
      style: stacked
          ? mintAction.copyWith(
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              ),
            )
          : mintAction,
      onPressed: pick,
      icon: const Icon(Icons.add_rounded),
      label: const Text('Add books'),
    );
    final tools = Row(
      children: [
        if (private)
          IconButton(
            tooltip: 'Lock and return to main library',
            onPressed: widget.lock,
            icon: const Icon(Icons.lock_outline_rounded),
          )
        else
          const BrandMark('manareader', 36),
        const SizedBox(width: 10),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                private ? 'Private library' : 'Mana Reader',
                style: headline.copyWith(fontSize: 23, color: paper),
              ),
            ),
          ),
        ),
        if (showShelf)
          if (labelShelf)
            TextButton.icon(
              style: TextButton.styleFrom(
                backgroundColor: ocean,
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: openManager,
              icon: const BrandMark('manaserver', 24),
              label: Text(manaServerName),
            )
          else
            IconButton(
              tooltip: 'Open Mana Server',
              onPressed: openManager,
              icon: const BrandMark('manaserver', 28),
            ),
        if (compact)
          PopupMenuButton<String>(
            tooltip: 'More tools',
            iconColor: paper,
            onSelected: (v) {
              if (v == 'desktop') {
                openManager();
              } else if (v == 'folder') {
                bookFolder();
              } else if (v == 'settings') {
                librarySettings();
              }
            },
            itemBuilder: (_) => [
              if (manager != null && !showShelf)
                const PopupMenuItem(
                  value: 'desktop',
                  child: Text(manaServerName),
                ),
              const PopupMenuItem(
                value: 'folder',
                child: Text('Add book folder'),
              ),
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
                onPressed: bookFolder,
                icon: const Icon(Icons.folder_open_rounded),
                label: const Text('Add book folder'),
              )
            else
              IconButton(
                tooltip: 'Add book folder',
                onPressed: bookFolder,
                icon: const Icon(Icons.folder_open_rounded),
              ),
          IconButton(
            tooltip: 'Library settings',
            onPressed: librarySettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
        if (hasBooks && !stacked) ...[
          if (showServer)
            serverButton
          else if (manager == null && !private)
            IconButton(
              onPressed: wifi,
              tooltip: 'Receive over Wi-Fi',
              icon: const Icon(Icons.wifi_rounded),
            ),
          const SizedBox(width: 6),
          if (compact)
            IconButton.filled(
              style: mintAction,
              onPressed: pick,
              tooltip: 'Add books',
              icon: const Icon(Icons.add_rounded),
            )
          else
            addButton,
        ],
      ],
    );
    if (!stacked) return tools;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        tools,
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: serverButton),
            const SizedBox(width: 10),
            Expanded(child: addButton),
          ],
        ),
      ],
    );
  }

  int compare(Book a, Book b) => switch (sort) {
    'Recent' => ((b.data['added'] as int).compareTo(a.data['added'])),
    'Rating' => b.stars.compareTo(a.stars),
    _ => compareNatural(a.title.toLowerCase(), b.title.toLowerCase()),
  };

  // Reserve a separate line for the volume if the full title would truncate.
  Widget bookTitle(Book book) {
    const style = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.bold,
      height: 1.25,
    );
    Widget title(String value, int lines) => Text(
      value,
      style: style,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
    );
    if (book.title == book.series) return title(book.series, 3);
    return LayoutBuilder(
      builder: (context, bounds) {
        final measure = TextPainter(
          text: TextSpan(
            text: book.title,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          maxLines: 3,
          ellipsis: '…',
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: bounds.maxWidth);
        final needsIssueLine = measure.didExceedMaxLines;
        measure.dispose();
        if (!needsIssueLine) return title(book.title, 3);
        return Semantics(
          label: book.title,
          excludeSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title(book.series, 2),
              Text(
                book.issue,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: teal,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget resume(Book book) => Material(
    color: night,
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
                  Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (book.title != book.series)
                        Text(
                          book.issue,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: mint,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      Text(
                        book.onLastPage
                            ? (book.count == 1 ? 'Single page' : 'Last page')
                            : 'Page ${book.index + 1} of ${book.count}',
                        style: const TextStyle(
                          color: ice,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Tooltip(
                    message: book.title,
                    excludeFromSemantics: true,
                    child: Text(
                      book.series,
                      style: headline.copyWith(fontSize: 18, color: paper),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Spacer(),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: book.onLastPage
                            ? const Text(
                                'Resume',
                                style: TextStyle(
                                  color: mint,
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            : LinearProgressIndicator(
                                color: mint,
                                value: (book.index + 1) / book.count,
                                backgroundColor: ocean,
                                borderRadius: BorderRadius.circular(3),
                              ),
                      ),
                      const SizedBox(width: 12),
                      const Icon(
                        Icons.play_circle_fill_rounded,
                        color: mint,
                        size: 34,
                      ),
                    ],
                  ),
                ],
              ),
            ),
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
            color: teal,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, b) in reading.indexed) ...[
                if (i > 0) const SizedBox(width: 14),
                Expanded(child: resume(b)),
              ],
            ],
          ),
        ),
      ],
    ),
  );

  Widget searchBox() => SearchBar(
    controller: search,
    hintText: MediaQuery.sizeOf(context).width < 520
        ? 'Search'
        : 'Search titles, files, genres or categories',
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
    onChanged: searchChanged,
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
            selectedIcon: const Icon(Icons.library_books_rounded, color: teal),
            icon: const Icon(Icons.library_books_outlined),
          ),
        PopupMenuButton<String>(
          tooltip: 'Sort books',
          initialValue: sort,
          onSelected: (s) => setState(() {
            if (s.endsWith(' covers')) {
              coverSize = s;
            } else if (['Recent', 'Title', 'Rating'].contains(s)) {
              sort = s;
            } else {
              collection = s;
            }
          }),
          itemBuilder: (_) => [
            for (final s in ['Recent', 'Title', 'Rating'])
              CheckedPopupMenuItem(
                value: s,
                checked: s == sort,
                child: Text(s),
              ),
            const PopupMenuDivider(),
            for (final s in ['Small covers', 'Standard covers', 'Large covers'])
              CheckedPopupMenuItem(
                value: s,
                checked: coverSize == s,
                child: Text(s),
              ),
            const PopupMenuDivider(),
            for (final s in [
              'All collections',
              'Favorites',
              'Bookmarked',
              'Recently added',
              'Four stars & up',
              'Unread series',
              'Completed series',
              'New volumes to read',
            ])
              CheckedPopupMenuItem(
                value: s,
                checked: collection == s,
                child: Text(s),
              ),
          ],
          icon: const Icon(Icons.sort_rounded),
        ),
      ],
    ],
  );

  Widget libraryHeader(String heading, int count, bool wide) {
    final browseButton = TextButton.icon(
      onPressed: browse,
      icon: const Icon(Icons.grid_view_rounded, size: 19),
      label: const Text('Genres & categories'),
    );
    final controls = Wrap(
      spacing: 6,
      children: [
        for (final f in ['All', 'Unread', 'Reading', 'Finished'])
          ChoiceChip(
            labelPadding: EdgeInsets.symmetric(horizontal: wide ? 8 : 3),
            showCheckmark: false,
            label: Text(f),
            selected: filter == f,
            backgroundColor: Colors.transparent,
            selectedColor: night,
            shape: const StadiumBorder(),
            labelStyle: TextStyle(
              fontWeight: FontWeight.w600,
              color: filter == f ? paper : muted,
            ),
            side: BorderSide(color: filter == f ? night : rule),
            onSelected: (_) => setState(() => filter = f),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (series != null)
                BackButton(onPressed: () => setState(() => series = null)),
              Expanded(
                child: Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      heading,
                      style: headline.copyWith(fontSize: wide ? 30 : 25),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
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
          if (wide)
            Row(
              children: [
                Expanded(child: controls),
                browseButton,
                const SizedBox(width: 8),
                libraryTools(true),
              ],
            )
          else ...[
            controls,
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [browseButton, if (!selecting) selectBooksButton()],
            ),
          ],
          if (collection != 'All collections')
            InputChip(
              label: Text(collection),
              onDeleted: () => setState(() => collection = 'All collections'),
            ),
          if (labelFilters.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final label in labelFilters.values)
                  InputChip(
                    backgroundColor: ice,
                    side: BorderSide.none,
                    shape: const StadiumBorder(),
                    label: Text(label.title, overflow: TextOverflow.ellipsis),
                    onPressed: () => browse(label.kind),
                    deleteButtonTooltipMessage:
                        'Clear ${label.kind.name} filter',
                    onDeleted: () =>
                        setState(() => labelFilters.remove(label.kind)),
                  ),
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
        : b.status == 'Reading' && b.onLastPage && b.count > 1
        ? 'Last page'
        : b.status;
    void open() {
      if (selecting) {
        toggle(group);
      } else if (stack) {
        setState(() {
          series = b.seriesKey;
        });
      } else {
        read(b);
      }
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: open,
        onSecondaryTap: windowsTools && !stack && !selecting
            ? () => edit(b)
            : null,
        onLongPress: stack
            ? () => setState(() {
                series = b.seriesKey;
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
                        color: Color(0xffc4d9df),
                        offset: Offset(0, -10),
                        spreadRadius: -4,
                      ),
                      BoxShadow(
                        color: Color(0xff648899),
                        offset: Offset(0, -5),
                        spreadRadius: -2,
                      ),
                    ],
                    const BoxShadow(
                      color: Color(0x2404192f),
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
                      if (!selecting && !stack && b.data['favorite'] == true)
                        const Positioned(
                          left: 7,
                          top: 7,
                          child: CircleAvatar(
                            radius: 14,
                            backgroundColor: night,
                            child: Icon(
                              Icons.favorite_rounded,
                              color: mint,
                              size: 17,
                            ),
                          ),
                        ),
                      if (marked) const ColoredBox(color: Color(0x80006d62)),
                      if (!stack && (b.done || b.touched > 0 && !b.onLastPage))
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: LinearProgressIndicator(
                            minHeight: 5,
                            backgroundColor: Colors.black45,
                            color: b.done ? mint : const Color(0xff76c8ff),
                            value: b.done ? 1 : (b.index + 1) / b.count,
                          ),
                        ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xeb04192f),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 4,
                            ),
                            child: Text(
                              stack ? '${group.length} books' : b.format,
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
              height: tileCaptionHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!stack)
                    bookTitle(b)
                  else
                    Text(
                      b.series,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        height: 1.25,
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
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
                                ? teal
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
                          style: const TextStyle(fontSize: 12.5, color: muted),
                        ),
                      ],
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
                                    if (action == 'send') sendSelected(group);
                                    if (action == 'select') toggle(group);
                                    if (action == 'move') moveBooks(group);
                                    if (action == 'remove') remove(group);
                                  },
                                  itemBuilder: (c) => [
                                    if (windowsTools)
                                      const PopupMenuItem(
                                        value: 'send',
                                        child: Text('Send to device'),
                                      ),
                                    PopupMenuItem(
                                      value: 'select',
                                      child: Text(
                                        'Select all ${group.length} books',
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'move',
                                      child: Text(moveLabel),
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  double get tileCaptionHeight =>
      MediaQuery.textScalerOf(context).scale(15) * 4 + 42;

  @override
  Widget build(BuildContext context) {
    // A direct Mana Server launch can import books before Reader first appears.
    // Refresh this view when its route becomes current, including that first pop.
    if (manager != null) ModalRoute.isCurrentOf(context);
    if (_startingDocument) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(semanticsLabel: 'Opening book'),
        ),
      );
    }
    final books = shelf.books;
    final screen = MediaQuery.sizeOf(context);
    final scaling = MediaQuery.textScalerOf(context).scale(14) / 14;
    final narrow = screen.width < 620 || scaling > 1.25;
    final wide = screen.width >= 800 && scaling <= 1.2;
    final padding = narrow ? 16.0 : 32.0;
    final split =
        series != null && !selecting && screen.width >= 1180 && scaling <= 1.2;
    final groupedBooks =
        split ||
            collection.endsWith('series') ||
            collection == 'New volumes to read'
        ? groupBy(books, (b) => b.seriesKey)
        : <String, List<Book>>{};
    _completed = {
      for (final e in groupedBooks.entries)
        if (e.value.every((b) => b.done)) e.key,
    };
    _unreadSeries = {
      for (final e in groupedBooks.entries)
        if (e.value.every((b) => b.status == 'Unread')) e.key,
    };
    _nextSeries = {
      for (final e in groupedBooks.entries)
        if (e.value.any((b) => b.done)) e.key,
    };
    final rail = split
        ? groupedBooks.entries
              .where((e) => e.value.any(inCollection))
              .sorted(
                (a, b) =>
                    compareNatural(a.value.first.series, b.value.first.series),
              )
        : const <MapEntry<String, List<Book>>>[];
    final reading =
        !selecting &&
            series == null &&
            collection == 'All collections' &&
            query.isEmpty &&
            filter == 'All' &&
            labelFilters.isEmpty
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
        ? groupBy(visible, (book) => book.seriesKey).values.toList()
        : [
            for (final book in visible) [book],
          ];
    final heading = series == null
        ? (private ? 'Private books' : 'My library')
        : books.firstWhereOrNull((b) => b.seriesKey == series)?.series ??
              'Series';
    return PopScope(
      canPop:
          series == null && !selecting && !(_removing && progress.isNotEmpty),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !(_removing && progress.isNotEmpty)) {
          setState(selecting ? endSelection : () => series = null);
        }
      },
      child: Scaffold(
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value: selecting
              ? SystemUiOverlayStyle.dark
              : SystemUiOverlayStyle.light,
          child: AbsorbPointer(
            absorbing: progress.isNotEmpty,
            child: Column(
              children: [
                Material(
                  color: selecting ? ice : night,
                  child: SafeArea(
                    bottom: false,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1480),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: padding,
                            vertical: narrow ? 8 : 14,
                          ),
                          child: selecting
                              ? Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    selectionToolbar(narrow),
                                    if (windowsTools &&
                                        labelTask == null &&
                                        selected.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      windowsActions(selected.toList()),
                                    ],
                                  ],
                                )
                              : IconButtonTheme(
                                  data: const IconButtonThemeData(
                                    style: ButtonStyle(
                                      foregroundColor: WidgetStatePropertyAll(
                                        paper,
                                      ),
                                    ),
                                  ),
                                  child: TextButtonTheme(
                                    data: TextButtonThemeData(
                                      style: TextButton.styleFrom(
                                        foregroundColor: paper,
                                        textStyle: const TextStyle(
                                          fontFamily: 'DM Sans',
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    child: toolbar(narrow, books.isNotEmpty),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (shelf.failed > 0)
                  Text('${shelf.failed} saved entries could not be opened.'),
                if (progress.isNotEmpty) ...[
                  const LinearProgressIndicator(),
                  Text(progress, maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
                Expanded(
                  child: SafeArea(
                    top: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: books.isEmpty ? double.infinity : 1480,
                        ),
                        child: books.isEmpty
                            ? empty
                            : Row(
                                children: [
                                  if (split) ...[
                                    SizedBox(
                                      width: 244,
                                      child: ListView.builder(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 20,
                                          horizontal: 8,
                                        ),
                                        itemCount: rail.length,
                                        itemBuilder: (_, i) {
                                          final item = rail[i];
                                          final done = item.value
                                              .where((b) => b.done)
                                              .length;
                                          return ListTile(
                                            selected: series == item.key,
                                            selectedTileColor: ice,
                                            selectedColor: teal,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            title: Text(
                                              item.value.first.series,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            subtitle: Text(
                                              '$done of ${item.value.length} finished',
                                            ),
                                            onTap: () => setState(
                                              () => series = item.key,
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                    const VerticalDivider(width: 1),
                                  ],
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: padding,
                                      ),
                                      child: CustomScrollView(
                                        scrollCacheExtent: DeviceBudget.potato
                                            ? const ScrollCacheExtent.pixels(32)
                                            : null,
                                        key: ValueKey(series),
                                        slivers: [
                                          SliverToBoxAdapter(
                                            child: SizedBox(
                                              height: narrow ? 14 : 22,
                                            ),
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
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    const Icon(
                                                      Icons.search_off_rounded,
                                                      color: muted,
                                                      size: 42,
                                                    ),
                                                    const SizedBox(height: 10),
                                                    const Text(
                                                      'No books match this search or filter.',
                                                      textAlign:
                                                          TextAlign.center,
                                                    ),
                                                    TextButton(
                                                      onPressed: () => setState(
                                                        () {
                                                          filter = 'All';
                                                          labelFilters.clear();
                                                          query = '';
                                                          search.clear();
                                                        },
                                                      ),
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
                                                final gap = narrow
                                                    ? 14.0
                                                    : 22.0;
                                                final columns =
                                                    ((bounds.crossAxisExtent +
                                                                gap) /
                                                            ((coverSize ==
                                                                        'Small covers'
                                                                    ? 136
                                                                    : coverSize ==
                                                                          'Large covers'
                                                                    ? 248
                                                                    : narrow
                                                                    ? 162
                                                                    : 192) *
                                                                scaling.clamp(
                                                                  1.0,
                                                                  1.6,
                                                                )))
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
                                                            tileCaptionHeight,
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
