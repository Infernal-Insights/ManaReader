import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'desktop_access.dart';
import 'connections.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
import 'formats.dart';
import 'format_help.dart';
import 'catalog.dart';
import 'book_translation.dart';
import 'translation_page.dart';
import 'manager.dart';
import 'private_shelf.dart';
import 'collection_health.dart';
import 'curation_page.dart';
import 'organizer.dart';
import 'shelf_approval.dart';
import 'shelf_matching.dart';
import 'send_dialog.dart';
import 'wifi_sync.dart';
import 'wifi_page.dart';
import 'tablet_optimization_dialog.dart';
import 'title_assistant.dart';

const downloadPage = String.fromEnvironment('DESKTOP_URL');
const _secondary = TextStyle(color: muted, height: 1.45);

Future<void> companionGuide(BuildContext context, VoidCallback receive) async {
  final url = Uri.tryParse(downloadPage);
  final available = url != null && url.scheme == 'https' && url.host.isNotEmpty;
  final start = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Use Mana Server on Windows'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Mana Reader works on its own. The optional Windows app includes Mana Server for organizing a large collection and sending books to this device.',
            ),
            const SizedBox(height: 18),
            const Text(
              '1   Get Mana Reader for Windows',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            if (available) ...[
              SelectableText(downloadPage),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => Clipboard.setData(
                      const ClipboardData(text: downloadPage),
                    ),
                    child: const Text('Copy PC link'),
                  ),
                  TextButton(
                    onPressed: () =>
                        launchUrl(url, mode: LaunchMode.externalApplication),
                    child: const Text('View download page'),
                  ),
                ],
              ),
            ] else
              const Text(
                'On your PC, extract the Windows preview ZIP and open mana_reader.exe.',
              ),
            const SizedBox(height: 18),
            const Text(
              '2   Add your collection',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Open Mana Server on the PC. Watch a folder or use Connections to find books. Select the books you want in Files.',
            ),
            const SizedBox(height: 18),
            const Text(
              '3   Send over home Wi-Fi',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Connect both devices to the same home Wi-Fi. Tap Receive here and leave the screen open. In Mana Server, choose Send to device and enter the address and code shown here.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Receive here'),
        ),
      ],
    ),
  );
  if (start == true && context.mounted) {
    receive();
  }
}

Widget input(
  TextEditingController c,
  String label, {
  bool secret = false,
  int lines = 1,
  String? hint,
  FormFieldValidator<String>? validate,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 7),
  child: TextFormField(
    controller: c,
    validator: validate,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    maxLines: lines,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      errorMaxLines: 3,
    ),
  ),
);

class DesktopManager extends StatefulWidget {
  const DesktopManager(this.manager, this.shelf, {super.key});
  final Manager manager;
  final Shelf shelf;
  @override
  State<DesktopManager> createState() => _DesktopState();
}

class _DesktopState extends State<DesktopManager> {
  Manager get m => widget.manager;
  int tab = 0;
  bool editingFolders = false;
  final selected = <String>{};
  final removedFromSelection = <String>{};
  final fileQuery = TextEditingController();
  final reviewQuery = TextEditingController();
  final filesScroll = ScrollController();
  final reviewScroll = ScrollController();
  final selectedScroll = ScrollController();
  TextEditingController get query => tab == 1 ? reviewQuery : fileQuery;
  bool showSelected = false;
  bool showDuplicates = false;
  bool get titlesLocked => locked || m.reviewing;
  bool get locked => m.busy;
  bool get showPaused => m.autoPaused && !m.automatic;
  bool get aiFailed =>
      m.status.startsWith('AI request failed') ||
      m.status.startsWith('Local suggestions paused');

  @override
  void initState() {
    super.initState();
    m.addListener(_checkSelection);
  }

  void _checkSelection() {
    removedFromSelection.removeWhere(m.isPrivatePath);
    if (selected.isEmpty || m.busy) return;
    // Keep only a notice about the previous paths. Even if the same file
    // returns later, it must be selected again before it can be sent.
    final available = m.files.map((f) => f.stamp).toSet();
    final stampPrefix = RegExp(r'^-?\d+/\d+/');
    selected.removeWhere((stamp) {
      if (available.contains(stamp)) return false;
      final path = stamp.replaceFirst(stampPrefix, '');
      if (!m.isPrivatePath(path)) removedFromSelection.add(path);
      return true;
    });
    if (selected.isEmpty) showSelected = false;
  }

  @override
  void didUpdateWidget(DesktopManager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.manager != m) {
      oldWidget.manager.removeListener(_checkSelection);
      m.addListener(_checkSelection);
      clearSelection();
      removedFromSelection.clear();
    }
  }

  @override
  void dispose() {
    m.removeListener(_checkSelection);
    fileQuery.dispose();
    reviewQuery.dispose();
    filesScroll.dispose();
    reviewScroll.dispose();
    selectedScroll.dispose();
    super.dispose();
  }

  void note(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> addFolder() async {
    final folder = await FilePicker.platform.getDirectoryPath();
    if (!mounted || folder == null || locked) return;
    if (Platform.isMacOS) {
      final saved = await macAccess.remember(folder);
      if (!mounted || locked) return;
      if (!saved) {
        note('Could not save access to this folder. Please choose it again.');
        return;
      }
    }
    if (m.roots.contains(folder)) {
      note(
        'Already watching this folder. Choose Scan now to check for new books.',
      );
      return;
    }
    m.pauseAutomatic();
    m.roots.add(folder);
    m.save();
    await m.scan();
    if (mounted && (m.status.isEmpty || m.files.isNotEmpty)) switchTab(0);
  }

  Future<void> markPrivate({List<DesktopFile>? books, String? folder}) async {
    if (locked) return;
    final changed = await markPrivateSources(
      context,
      m,
      widget.shelf,
      books: books,
      folder: folder,
    );
    if (!mounted || !changed) return;
    setState(() {
      clearSelection();
      fileQuery.clear();
      reviewQuery.clear();
      m.reviewResult = null;
    });
    note('Marked private. Open Private library to send these books.');
  }

  Future<void> addPrivateFolder() async {
    final folder = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a private folder',
    );
    if (mounted && folder != null) await markPrivate(folder: folder);
  }

  Future<void> openPrivate() async {
    final before = m.files.map((f) => f.path).toList();
    await openPrivateShelf(context, m, widget.shelf);
    if (!mounted) return;
    setState(() {
      if (before.any(m.isPrivatePath)) {
        fileQuery.clear();
        reviewQuery.clear();
        m.reviewResult = null;
      }
    });
  }

  Future<void> torrent() async {
    final active = m.downloads;
    if (active != null) {
      final disconnect = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('qBittorrent'),
          content: SingleChildScrollView(
            child: Text(
              'Set up for this session on port ${active.port} of this PC. '
              '${active.category.isEmpty ? "All categories" : "Category · ${active.category}"}\n\n'
              'Disconnecting removes this source from Files. Books on disk and in watched folders are unaffected.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Close'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Disconnect'),
            ),
          ],
        ),
      );
      if (disconnect == true && mounted && !locked && m.downloads == active) {
        m.pauseAutomatic();
        m.disconnect();
        m.save();
        await m.scan();
      }
      return;
    }
    final port = TextEditingController(text: '8080'),
        user = TextEditingController(),
        password = TextEditingController(),
        category = TextEditingController();
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          'Connect qBittorrent',
          style: headline.copyWith(fontSize: 22),
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Find completed books in qBittorrent on this computer. Mana Server reads the download list without changing your torrents.',
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Enable the Web UI in qBittorrent settings. Enter its port and sign-in details for this computer (127.0.0.1).',
                    style: _secondary,
                  ),
                  const SizedBox(height: 8),
                  input(
                    port,
                    'Local Web UI port',
                    validate: (value) {
                      final number = int.tryParse(value!.trim());
                      return number == null || number < 1 || number > 65535
                          ? 'Use a port from 1 to 65535.'
                          : null;
                    },
                  ),
                  if (Platform.isMacOS)
                    const Text(
                      'Choose your downloads folder in Mana Server to grant macOS access to completed files.',
                      style: _secondary,
                    ),
                  input(user, 'Web UI username'),
                  input(password, 'Web UI password', secret: true),
                  input(
                    category,
                    'Category (optional)',
                    hint: 'All categories',
                  ),
                  const Text(
                    'Credentials last until you disconnect or quit. You can also watch a completed-downloads folder without signing in.',
                    style: _secondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(c, true);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || locked) return;
    m.pauseAutomatic();
    m.save();
    m.downloads = CompletedDownloads(
      int.parse(port.text.trim()),
      user.text,
      password.text,
      category.text.trim(),
    );
    await m.scan();
    if (mounted && m.downloads != null) {
      note(
        'qBittorrent is set up for this session. Completed books appear in Files.',
      );
    }
  }

  Future<void> adjust(DesktopFile file) async {
    final suggestion = tab == 1 ? m.pending[file.stamp] : null;
    final initial = suggestion ?? m.label(file);
    final series = TextEditingController(text: initial.series),
        issue = TextEditingController(text: initial.issue);
    final result = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(suggestion == null ? 'Edit title' : 'Review title'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText(file.path),
                const SizedBox(height: 10),
                input(series, 'Series or title'),
                input(issue, 'Issue or volume'),
                const Text(
                  'This title is used when you add or send the book. If it’s already linked in Mana Reader, you can update that title too. The original filename stays the same.',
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
            onPressed: () => Navigator.pop(c, true),
            child: Text(suggestion == null ? 'Save title' : 'Approve'),
          ),
        ],
      ),
    );
    if (result == true && mounted && series.text.trim().isNotEmpty) {
      final value = (series: series.text.trim(), issue: issue.text.trim());
      if (suggestion != null || value != m.label(file)) {
        await approveShelfTitle(context, m, widget.shelf, file, value);
      }
    }
  }

  Future<void> translateFile(DesktopFile file) async {
    final shelf = widget.shelf;
    bool unavailable() =>
        !mounted ||
        shelf.isPrivate ||
        m.isPrivatePath(file.path) ||
        !m.files.any((f) => f.stamp == file.stamp);
    Book? findLinked() => shelf.books
        .where((b) => b.linked && p.equals(b.path, file.path))
        .firstOrNull;
    if (unavailable()) return;
    if (findLinked() == null) {
      final link = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Link this book to Mana Reader?'),
          content: const Text(
            'Mana Server saves English alongside the linked book so you can read it on this PC and sync it to your tablet. Linking leaves the original untouched and uses no extra copy.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Link and open'),
            ),
          ],
        ),
      );
      if (link != true || unavailable()) return;
      try {
        final report = await importFolder(
          shelf,
          FolderScan([
            (
              path: file.path,
              relative: file.filename,
              name: file.filename,
              size: file.size,
              labels: file.guess,
            ),
          ], []),
          link: true,
          cancelled: unavailable,
          progress: (_, _) {},
          approved: m.approved,
          matches: m.matches,
        );
        if (unavailable()) return;
        if (report.errors.isNotEmpty) {
          note(report.errors.first);
          return;
        }
      } catch (_) {
        note('Could not link this book. Check the file and try again.');
        return;
      }
    }
    if (!mounted || unavailable()) return;
    final book = findLinked();
    if (book == null) {
      note(
        'This book may already be in Mana Reader. Choose the existing copy in Translation studio.',
      );
    } else if (!canTranslateBook(shelf, m, book)) {
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TranslationPage(shelf, m, initialBook: book),
      ),
    );
  }

  Future<void> optimize(DesktopFile source) async {
    final approved = m.approved[source.stamp];
    final copy = await showDialog<DesktopFile>(
      context: context,
      barrierDismissible: false,
      builder: (_) => TabletOptimizationDialog(source, approved: approved),
    );
    if (mounted && copy != null) {
      await deliver([copy], true, original: source);
    }
  }

  Future<void> deliver(
    List<DesktopFile> books,
    bool send, {
    DesktopFile? original,
  }) async {
    if (!send) {
      final files = FolderScan([
        for (final f in books)
          (
            path: f.path,
            relative: f.filename,
            name: f.filename,
            size: f.size,
            labels: f.guess,
          ),
      ], []);
      final added = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) => FolderDialog(
          widget.shelf,
          null,
          m.approved,
          selection: files,
          fromManager: true,
          matches: m.matches,
        ),
      );
      if (!mounted || added == null || added == 0) return;
      if (added == books.length) setState(clearSelection);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '$added ${added == 1 ? "book" : "books"} added to Mana Reader',
            ),
            action: SnackBarAction(
              label: 'Open Mana Reader',
              onPressed: () {
                if (mounted && ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context);
                }
              },
            ),
          ),
        );
      return;
    }
    final host = WifiScope.of(context);
    if (original == null && host is ShelfHost && host.devices.isNotEmpty) {
      final destination = await choosePairedReader(
        context,
        host,
        books.length,
        oneTime: true,
      );
      if (!mounted || destination == null) return;
      if (destination == 'settings') {
        await openWifi(context, host);
        return;
      }
      if (destination != 'code') {
        try {
          host.queueBooks(destination, books);
          setState(() {
            selected.removeAll(books.map((b) => b.stamp));
            if (selected.isEmpty) clearSelection();
          });
          note(
            'Queued ${books.length} for Mana Reader ${shortId(destination)}. Open Mana Server → Sync now on the tablet.',
          );
        } on FormatException catch (e) {
          note(e.message);
        } on FileSystemException {
          note('Couldn’t save the queue. Check available space on this PC.');
        }
        return;
      }
    }
    final sent = await sendToDevice(
      context,
      m,
      books,
      original: original,
      library: widget.shelf,
    );
    if (!mounted || sent.isEmpty) return;
    setState(() {
      selected.removeAll(sent);
      if (selected.isEmpty) clearSelection();
    });
  }

  Future<void> assistant(List<DesktopFile> batch) async {
    if (titlesLocked) return;
    if (m.localTitles && batch.isNotEmpty) {
      await m.reviewLocal(selection: batch);
      if (mounted && tab != 1 && m.reviewResult != null) {
        note(m.reviewResult!);
      }
      return;
    }
    final done = await titleAssistant(context, m, batch);
    if (!mounted) return;
    if (!done || batch.isEmpty) {
      setState(() {});
      return;
    }
    final count = batch.where((f) => m.pending.containsKey(f.stamp)).length;
    final summary =
        'Checked ${batch.length} · ${count == 0 ? "No changes suggested" : "$count ${count == 1 ? "suggestion" : "suggestions"}"}';
    setState(() => m.reviewResult = summary);
    if (count != 0) {
      switchTab(1);
      if (reviewQuery.text.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: const Text(
                'Your Review filter may hide new suggestions.',
              ),
              action: SnackBarAction(
                label: 'Clear filter',
                onPressed: () {
                  if (mounted) setState(reviewQuery.clear);
                },
              ),
            ),
          );
      }
    } else if (tab != 1) {
      note(summary);
    }
  }

  void configure() => assistant(const []);

  Widget reviewProgress() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                m.checkingWithOllama
                    ? 'Checking with Ollama · ${m.titlesChecked} of ${m.titlesTotal}'
                    : 'Checking titles on this Server · ${m.titlesChecked} of ${m.titlesTotal}',
                style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: m.titlesChecked / m.titlesTotal,
                semanticsLabel: 'Title check progress',
                color: teal,
                backgroundColor: rule,
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Tooltip(
          message: 'Pause title check',
          child: TextButton.icon(
            onPressed: m.pauseTitleCheck,
            icon: const Icon(Icons.pause_rounded),
            label: const Text('Pause'),
          ),
        ),
      ],
    ),
  );

  Widget reviewTools(bool compact, List<DesktopFile> visible) {
    final candidates = m.unreviewed;
    final unchecked = m.uncheckedCount;
    final pending = m.pendingAvailable;
    final checked = m.files.length - unchecked;
    final awaiting = pending == 0
        ? ''
        : ' (including $pending awaiting a decision)';
    final summary = Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$checked checked$awaiting  ·  $unchecked unchecked',
            style: const TextStyle(color: ink, fontWeight: FontWeight.w700),
          ),
          if (m.pendingUnavailable > 0)
            Text(
              '${m.pendingUnavailable} pending offline · Reconnect the source and scan again.',
              style: _secondary,
            ),
          if (!compact)
            Text(
              m.automatic
                  ? 'This Server · Check titles on each scan'
                  : 'Manual checks · ${m.method.label}',
              style: _secondary,
            ),
          if (m.reviewResult case final message?)
            Text(
              'Last check  ·  $message',
              style: const TextStyle(color: teal),
            ),
        ],
      ),
    );
    final actions = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.end,
      spacing: 6,
      children: [
        if (m.curation.canUndo)
          IconButton(
            tooltip: 'Undo batch',
            icon: const Icon(Icons.undo_rounded),
            onPressed: titlesLocked ? null : () => undoBatch(context, m),
          ),
        if (visible.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.checklist_rounded),
            label: const Text('Review in bulk'),
            onPressed: titlesLocked
                ? null
                : () => previewBatch(context, m, [
                    for (final f in visible)
                      if (m.pending[f.stamp] case final label?)
                        m.curation.change(f, label),
                  ]),
          ),
        if (compact && candidates.isNotEmpty)
          IconButton(
            onPressed: titlesLocked ? null : configure,
            tooltip: 'Title settings',
            icon: const Icon(Icons.tune_rounded),
          )
        else
          TextButton.icon(
            onPressed: titlesLocked ? null : configure,
            icon: const Icon(Icons.tune_rounded),
            label: const Text('Title settings'),
          ),
        if (!m.reviewing && candidates.isNotEmpty)
          FilledButton(
            onPressed: locked
                ? null
                : m.localTitles
                ? () => m.reviewLocal()
                : () => assistant(candidates),
            child: Text(
              unchecked == 1
                  ? 'Check 1 title'
                  : m.localTitles
                  ? 'Check all $unchecked titles'
                  : candidates.length < unchecked
                  ? 'Check next ${candidates.length} titles'
                  : 'Check $unchecked titles',
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: compact || visible.isNotEmpty || m.curation.canUndo
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [summary, const SizedBox(height: 6), actions],
            )
          : Row(
              children: [
                Expanded(child: summary),
                actions,
              ],
            ),
    );
  }

  Widget _section(IconData icon, String heading, String detail, Widget child) =>
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: paper,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: rule),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(icon, color: teal, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(heading, style: headline.copyWith(fontSize: 21)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(detail, style: _secondary),
            const SizedBox(height: 16),
            child,
          ],
        ),
      );

  Widget folders() {
    final schedule = _section(
      Icons.schedule_rounded,
      'Scan schedule',
      'Choose how often to check folders, connected downloads and feeds while Mana Server is open. Turn on automatic downloads separately for each saved RSS feed.',
      DropdownButtonFormField<int>(
        key: ValueKey(m.interval),
        initialValue: m.interval,
        isExpanded: true,
        decoration: const InputDecoration(isDense: true),
        items: [
          for (final e in {
            0: 'At startup and on demand',
            15: 'Every 15 minutes',
            60: 'Hourly',
            360: 'Every 6 hours',
            1440: 'Daily',
          }.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: locked
            ? null
            : (v) {
                if (v == null || v == m.interval) return;
                m.pauseAutomatic();
                m.schedule(v);
              },
      ),
    );
    return ListView(
      key: const PageStorageKey('folders'),
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => switchTab(2),
            icon: const Icon(Icons.arrow_back_rounded),
            label: const Text('Back to connections'),
          ),
        ),
        const SizedBox(height: 8),
        _section(
          Icons.folder_open_rounded,
          'Watch folders',
          'Watching a folder lists books from all its subfolders in Files. Select books there to add them to Mana Reader or send them to a device.',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final folder in m.visibleRoots)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined, color: teal),
                  title: Tooltip(
                    message: folder,
                    child: Text(
                      folder,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 2,
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Make folder private',
                        onPressed: locked
                            ? null
                            : () => markPrivate(folder: folder),
                        icon: const Icon(Icons.lock_outline_rounded),
                      ),
                      IconButton(
                        tooltip:
                            'Stop watching this folder. Books stay on disk.',
                        onPressed: locked
                            ? null
                            : () async {
                                m.pauseAutomatic();
                                m.roots.remove(folder);
                                if (m.downloadPath == folder) {
                                  m.downloadPath = null;
                                }
                                m.save();
                                if (Platform.isMacOS) {
                                  await macAccess.prune(
                                    widget.shelf,
                                    m.roots,
                                    downloads: m.downloadPath,
                                  );
                                  if (!mounted) return;
                                }
                                m.scan();
                              },
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                    ],
                  ),
                ),
              if (m.visibleRoots.isNotEmpty) const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    style: actionStyle,
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Add folder'),
                  ),
                  OutlinedButton.icon(
                    onPressed: locked ? null : addPrivateFolder,
                    icon: const Icon(Icons.lock_outline_rounded),
                    label: const Text('Add private folder'),
                  ),
                  const FormatHelp(),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        schedule,
        if (m.automatic)
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 16, 4, 0),
            child: Text(
              'Changing folders or the schedule pauses automatic suggestions. Turn them back on in Review.',
              style: _secondary,
            ),
          ),
      ],
    );
  }

  void switchTab(int index, {bool folders = false}) => setState(() {
    // Each browser keeps its own filter and scroll position. Connections
    // always acts on the same Files selection, even after title review.
    tab = index;
    editingFolders = folders;
  });

  void clearSelection() {
    selected.clear();
    showSelected = false;
  }

  void selectFile(DesktopFile file) {
    selected.add(file.stamp);
    removedFromSelection.remove(file.path);
  }

  List<DesktopFile> get selectedFiles => selected.isEmpty
      ? const []
      : m.files.where((f) => selected.contains(f.stamp)).toList();

  void sendFromConnections() {
    final batch = selectedFiles;
    switchTab(0);
    if (batch.isEmpty) {
      note(
        m.files.isEmpty
            ? 'Add books to Files, then select the ones you want to send.'
            : 'Select books in Files, then choose Send.',
      );
      return;
    }
    deliver(batch, true);
  }

  bool get configured => m.roots.isNotEmpty || m.downloads != null;

  Widget navigation(bool wide) {
    final width = MediaQuery.sizeOf(context).width;
    final compact =
        width < 580 || MediaQuery.textScalerOf(context).scale(14) > 16;
    final showCounts = wide || !compact && width >= 680;
    final destinations = [
      (Icons.library_books_outlined, 'Files', m.files.length),
      (Icons.rate_review_outlined, 'Review', m.pendingAvailable),
      (Icons.hub_outlined, 'Connections', null),
    ];
    final items = <Widget>[];
    for (final (index, (icon, label, count)) in destinations.indexed) {
      final active = tab == index;
      final foreground = active
          ? night
          : wide
          ? paper
          : muted;
      items.add(
        Semantics(
          selected: active,
          child: TextButton(
            style: TextButton.styleFrom(
              backgroundColor: active ? mint : Colors.transparent,
              foregroundColor: foreground,
              minimumSize: const Size(0, 48),
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 16 : 8,
                vertical: 10,
              ),
              shape: const StadiumBorder(),
            ),
            onPressed: () => switchTab(index),
            child: Row(
              mainAxisAlignment: wide
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                if (!compact) ...[
                  Icon(icon, size: 20),
                  const SizedBox(width: 10),
                ],
                Flexible(
                  fit: wide ? FlexFit.tight : FlexFit.loose,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: wide ? Alignment.centerLeft : Alignment.center,
                    child: Text(
                      label,
                      textAlign: wide ? TextAlign.start : TextAlign.center,
                      style: TextStyle(
                        fontWeight: active ? FontWeight.bold : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                if (showCounts && count != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: wide && !active ? ocean : ice,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 12,
                        color: wide && !active ? ice : ink,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: items,
      );
    }
    return Material(
      color: paper,
      borderRadius: BorderRadius.circular(26),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            for (final (index, item) in items.indexed)
              Expanded(flex: index == 2 ? 5 : 3, child: item),
          ],
        ),
      ),
    );
  }

  Widget header() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const BrandMark('manaserver', 36),
      const SizedBox(width: 10),
      Text('Mana Server', style: headline.copyWith(fontSize: 22, color: paper)),
    ],
  );

  Widget scanButton() => IconButton(
    color: mint,
    disabledColor: paper.withValues(alpha: .5),
    onPressed: locked || !configured ? null : m.scan,
    tooltip: 'Scan now',
    icon: const Icon(Icons.refresh_rounded),
  );

  void showSelectionChanges() {
    final paths = removedFromSelection.toList()..sort();
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Removed from selection'),
        content: SizedBox(
          width: 480,
          height: 320,
          child: ListView.builder(
            itemCount: paths.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return const Text(
                  'These files changed or were unavailable. Mana Server won’t select them again automatically. Check the source, scan again and select the books you want in Files.',
                );
              }
              final path = paths[index - 1];
              return Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.basename(path),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SelectableText(path, style: _secondary),
                  ],
                ),
              );
            },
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
  }

  Widget selectionNotice() {
    final count = removedFromSelection.length;
    return Semantics(
      liveRegion: true,
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        children: [
          Text(
            count == 1
                ? '1 book deselected because its file changed or was unavailable. Select it again in Files.'
                : '$count books deselected because their files changed or were unavailable. Select them again in Files.',
            style: const TextStyle(color: ink, fontWeight: FontWeight.w600),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: showSelectionChanges,
                child: const Text('Show list'),
              ),
              IconButton(
                tooltip: 'Dismiss selection notice',
                onPressed: () => setState(removedFromSelection.clear),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget statusBar() {
    final paused = showPaused && m.status.isEmpty;
    final message = m.reviewError != null
        ? 'Title check paused. ${m.reviewError}'
        : paused
        ? 'Automatic title checks paused. Review your settings to resume.'
        : m.status;
    if (locked) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(message, maxLines: 1, overflow: TextOverflow.ellipsis),
      );
    }
    final reconnect =
        m.status.contains('qBittorrent is unavailable') && m.downloads == null;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: paper,
          border: Border.all(color: rule),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const Icon(Icons.info_outline_rounded, color: teal),
            const SizedBox(width: 10),
            Expanded(
              child: Tooltip(
                message: message,
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (paused || aiFailed || m.reviewError != null)
              TextButton(
                onPressed: titlesLocked ? null : configure,
                child: Text(paused ? 'Resume' : 'Title settings'),
              )
            else if (reconnect && tab == 2 && !editingFolders)
              TextButton(onPressed: torrent, child: const Text('Reconnect'))
            else if (tab != 2 || editingFolders)
              TextButton(
                onPressed: () => switchTab(2),
                child: const Text('View sources'),
              )
            else if (configured)
              TextButton(onPressed: m.scan, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }

  Widget sidebar() => SizedBox(
    width: 254,
    child: Material(
      color: night,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: FittedBox(
                alignment: Alignment.centerLeft,
                fit: BoxFit.scaleDown,
                child: header(),
              ),
            ),
            const SizedBox(height: 28),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    navigation(true),
                    const SizedBox(height: 10),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: paper,
                        alignment: Alignment.centerLeft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                      ),
                      icon: const Icon(Icons.lock_outline_rounded, size: 20),
                      label: const Text('Private library'),
                      onPressed: openPrivate,
                    ),
                  ],
                ),
              ),
            ),
            if (configured)
              ListTile(
                contentPadding: const EdgeInsets.only(left: 10),
                title: Text(switch (m.interval) {
                  0 => 'Manual scans',
                  60 => 'Hourly scans',
                  360 => 'Every 6 hours',
                  1440 => 'Daily scans',
                  _ => 'Every ${m.interval} min',
                }, style: const TextStyle(color: paper)),
                subtitle: m.last == null
                    ? null
                    : Text(
                        'Last scan ${TimeOfDay.fromDateTime(m.last!).format(context)}',
                        style: const TextStyle(color: rule),
                      ),
                trailing: scanButton(),
              ),
            const Divider(height: 28, color: ocean),
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 12,
                ),
                alignment: Alignment.centerLeft,
                foregroundColor: paper,
              ),
              onPressed: () => Navigator.pop(context),
              icon: const BrandMark('manareader', 26),
              label: const Text('Back to Mana Reader'),
            ),
          ],
        ),
      ),
    ),
  );

  Widget welcome({bool review = false}) => LayoutBuilder(
    builder: (context, size) {
      final waiting = review && m.files.isEmpty && m.pendingUnavailable > 0;
      final short = size.maxHeight < 310;
      final split = !review && size.maxWidth >= 760 && !short;
      final compact = size.maxHeight < 480;
      final align = split ? TextAlign.start : TextAlign.center;
      final artwork = review
          ? const CircleAvatar(
              radius: 38,
              backgroundColor: ice,
              child: Icon(Icons.auto_awesome_outlined, size: 36, color: teal),
            )
          : SizedBox(
              width: compact ? 228 : 342,
              child: AspectRatio(
                aspectRatio: 3 / 2,
                child: Image.asset(
                  'site/assets/desktop-reader.webp',
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                ),
              ),
            );
      final intro = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          crossAxisAlignment: split
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Text.rich(
              review || configured
                  ? TextSpan(
                      text: waiting
                          ? 'Waiting for your books'
                          : review
                          ? m.files.isEmpty
                                ? 'No titles to review'
                                : m.reviewing
                                ? 'Checking your titles'
                                : m.uncheckedCount == 0
                                ? 'All available titles checked'
                                : 'Ready to check titles'
                          : 'No books found',
                    )
                  : const TextSpan(
                      text: 'Organize your ',
                      children: [
                        TextSpan(
                          text: 'collection',
                          style: TextStyle(
                            color: teal,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ),
              style: headline.copyWith(
                fontSize: split
                    ? 46
                    : short
                    ? 23
                    : 32,
                height: 1.1,
              ),
              textAlign: align,
            ),
            SizedBox(height: short ? 4 : 14),
            Text(
              waiting
                  ? 'Your suggestions are saved. Reconnect the drive or download source in Connections, then scan again.'
                  : review && m.reviewing
                  ? 'You can keep browsing. Suggested changes will appear here for your approval.'
                  : review && short
                  ? m.files.isEmpty
                        ? 'Watch a folder in Files to get started.'
                        : m.uncheckedCount > 0
                        ? 'Start a check above or select books in Files.'
                        : 'Select books in Files to check them again.'
                  : review
                  ? m.files.isEmpty
                        ? 'Start in Files to watch a folder. You’ll be able to check titles and review changes here.'
                        : m.unreviewed.isNotEmpty
                        ? 'Start a check above or select books in Files. Only suggested changes appear here for your approval.'
                        : 'There are no changes waiting for approval. Select books in Files to check them again.'
                  : configured
                  ? 'Check your watched folders in Connections, or add another folder.'
                  : 'Watch a folder to list books from every subfolder without copying them. Choose which books to add to Mana Reader or send to a device.',
              textAlign: align,
              style: _secondary.copyWith(
                fontSize: short ? 14 : 17,
                height: short ? 1.3 : 1.55,
              ),
            ),
            SizedBox(height: short ? 8 : 24),
            if (waiting)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (configured)
                    FilledButton.icon(
                      onPressed: locked ? null : m.scan,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Scan now'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => switchTab(2),
                    icon: const Icon(Icons.hub_outlined),
                    label: const Text('Open connections'),
                  ),
                ],
              )
            else if (review)
              FilledButton.icon(
                onPressed: () => switchTab(0),
                icon: const Icon(Icons.library_books_outlined),
                label: const Text('Browse files'),
              )
            else
              Wrap(
                alignment: split ? WrapAlignment.start : WrapAlignment.center,
                spacing: 12,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: night),
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Choose a folder'),
                  ),
                  OutlinedButton.icon(
                    style: actionStyle,
                    onPressed: () => switchTab(2),
                    icon: const Icon(Icons.hub_outlined),
                    label: const Text('Browse connections'),
                  ),
                ],
              ),
          ],
        ),
      );
      return Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(vertical: short ? 2 : 16),
          child: short
              ? intro
              : split
              ? Row(
                  children: [
                    Expanded(flex: 12, child: intro),
                    const SizedBox(width: 24),
                    Expanded(flex: 10, child: artwork),
                  ],
                )
              : Column(children: [artwork, const SizedBox(height: 18), intro]),
        ),
      );
    },
  );

  Widget _selectionBar(List<DesktopFile> batch, int hidden, bool compact) {
    final size = bookSizeLabel(
      batch.fold<int>(0, (total, f) => total + f.size),
    );
    final suggest =
        !titlesLocked && (m.localTitles || batch.length <= batchSize);
    final canTranslate =
        Platform.isWindows &&
        !widget.shelf.isPrivate &&
        batch.length == 1 &&
        !m.isPrivatePath(batch.single.path) &&
        canTranslateFormat(formatLabel(batch.single.filename));
    final canOptimize =
        batch.length == 1 && formatLabel(batch.single.filename) == 'CBZ';
    final suggestionHint = m.reviewing
        ? 'Title check in progress'
        : m.localTitles
        ? 'Check the selected titles on this PC'
        : 'Suggest titles for up to $batchSize books';
    final tabletHint = canOptimize
        ? 'Optimize for tablet'
        : 'Select one CBZ or image ZIP to optimize for tablet';
    final onOptimize = !locked && canOptimize
        ? () => optimize(batch.single)
        : null;
    final summary = Row(
      children: [
        IconButton(
          tooltip: 'Clear selection',
          onPressed: locked ? null : () => setState(clearSelection),
          icon: const Icon(Icons.close_rounded),
        ),
        Expanded(
          child: Wrap(
            spacing: 10,
            children: [
              Text(
                '${batch.length} selected',
                style: const TextStyle(
                  color: teal,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(size, style: _secondary),
              if (hidden > 0)
                Text(
                  '$hidden hidden',
                  style: const TextStyle(
                    color: teal,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (hasManaServer && !canOptimize && !compact)
                Text(tabletHint, style: _secondary.copyWith(fontSize: 13)),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 146),
          child: TextButton(
            onPressed: locked
                ? null
                : () => setState(() => showSelected = !showSelected),
            child: Text(
              showSelected ? 'Back to results' : 'Show selected',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ],
    );
    final buttonStyle = compact
        ? actionStyle.copyWith(
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            ),
          )
        : null;
    final add = OutlinedButton(
      style: buttonStyle,
      onPressed: locked ? null : () => deliver(batch, false),
      child: const Text('Add to Mana Reader', textAlign: TextAlign.center),
    );
    final send = FilledButton(
      style: buttonStyle,
      onPressed: locked ? null : () => deliver(batch, true),
      child: const Text('Send to device', textAlign: TextAlign.center),
    );
    return Container(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          summary,
          if (compact)
            Row(
              children: [
                PopupMenuButton<String>(
                  tooltip: 'More book actions',
                  enabled: !locked,
                  onSelected: (key) {
                    if (key == 'private') markPrivate(books: batch);
                    if (key == 'titles') assistant(batch);
                    if (key == 'tablet') onOptimize?.call();
                    if (key == 'translate') translateFile(batch.single);
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'private',
                      child: Text('Make private'),
                    ),
                    PopupMenuItem(
                      value: 'titles',
                      enabled: suggest,
                      child: Text(suggest ? 'Suggest titles' : suggestionHint),
                    ),
                    if (canTranslate)
                      const PopupMenuItem(
                        value: 'translate',
                        child: Text('Translate'),
                      ),
                    if (hasManaServer)
                      PopupMenuItem(
                        value: 'tablet',
                        enabled: canOptimize,
                        child: Text(tabletHint),
                      ),
                  ],
                ),
                Expanded(flex: 6, child: add),
                const SizedBox(width: 8),
                Expanded(flex: 5, child: send),
              ],
            )
          else
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                TextButton.icon(
                  onPressed: locked ? null : () => markPrivate(books: batch),
                  icon: const Icon(Icons.lock_outline_rounded),
                  label: const Text('Make private'),
                ),
                Tooltip(
                  message: suggestionHint,
                  child: TextButton.icon(
                    onPressed: suggest ? () => assistant(batch) : null,
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Suggest titles'),
                  ),
                ),
                if (canTranslate)
                  TextButton.icon(
                    onPressed: locked
                        ? null
                        : () => translateFile(batch.single),
                    icon: const Icon(Icons.translate_rounded),
                    label: const Text('Translate'),
                  ),
                if (hasManaServer)
                  Tooltip(
                    message: tabletHint,
                    child: TextButton.icon(
                      onPressed: onOptimize,
                      icon: const Icon(Icons.tablet_android_rounded),
                      label: const Text('Optimize for tablet'),
                    ),
                  ),
                add,
                send,
              ],
            ),
        ],
      ),
    );
  }

  Widget _fileRow(DesktopFile f, bool compact, Set<String> linked) {
    final stamp = f.stamp;
    final chosen = tab == 0 && selected.contains(stamp);
    final label = m.label(f);
    final proposed = tab == 1 ? m.pending[stamp] : null;
    final size = bookSizeLabel(f.size);
    String title(Labels value) =>
        displayTitle(value.series, value.issue, separator: '  ·  ');
    void toggle() => setState(() {
      if (!selected.remove(stamp)) selectFile(f);
      if (selected.isEmpty) showSelected = false;
    });

    final decisions = proposed == null
        ? null
        : Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              TextButton(
                onPressed: locked
                    ? null
                    : () {
                        try {
                          m.resolve(f, null);
                        } on FileSystemException {
                          note(
                            'Could not keep this title. Check access to the library and try again.',
                          );
                        }
                      },
                child: const Text('Keep current'),
              ),
              FilledButton.tonal(
                onPressed: locked
                    ? null
                    : () => approveShelfTitle(
                        context,
                        m,
                        widget.shelf,
                        f,
                        proposed,
                      ),
                child: const Text('Use suggested'),
              ),
            ],
          );
    final link = m.matches[stamp]?.link;
    final cover = link == null ? null : m.curation.cachedCover(link);
    final details = Row(
      children: [
        if (proposed == null)
          Checkbox(
            value: chosen,
            semanticLabel: 'Select ${title(label)}',
            onChanged: locked ? null : (_) => toggle(),
          ),
        if (!compact && cover != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: Image.file(
              cover,
              width: 38,
              height: 54,
              cacheWidth: 96,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: f.path,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (proposed != null)
                  Text(
                    'Current  ·  ${title(label)}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: _secondary,
                  ),
                Text(
                  proposed == null
                      ? title(label)
                      : 'Suggested  ·  ${title(proposed)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: chosen || proposed != null ? teal : ink,
                  ),
                ),
                if (proposed != null)
                  Text(
                    m.reviewReason(f),
                    style: const TextStyle(color: teal, fontSize: 13),
                  ),
                if (proposed == null && m.pending.containsKey(stamp))
                  const Text(
                    'Suggestion in Review',
                    style: TextStyle(color: teal, fontSize: 13),
                  ),
                if (m.repeated[stamp] case final kept?)
                  Text(
                    'Duplicate of ${kept.filename}',
                    style: _secondary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (linked.contains(p.canonicalize(f.path)))
                  const Text(
                    'Linked in Mana Reader',
                    style: TextStyle(color: teal, fontSize: 13),
                  ),
                const SizedBox(height: 3),
                Text(
                  '${m.arrivals.contains(stamp) ? "New  ·  " : ""}${f.origin == "qBittorrent" ? "qBittorrent  ·  " : ""}${compact ? "$size  ·  " : ""}${f.filename}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _secondary.copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
        ),
        if (!compact) ...[
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatLabel(f.filename),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: teal,
                ),
              ),
              Text(size, style: _secondary.copyWith(fontSize: 13)),
            ],
          ),
        ],
        const SizedBox(width: 8),
        if (decisions == null)
          IconButton(
            tooltip: 'Edit title',
            onPressed: locked ? null : () => adjust(f),
            icon: const Icon(Icons.edit_outlined, size: 20),
          )
        else if (!compact)
          decisions,
      ],
    );
    return Ink(
      color: chosen ? ice : paper,
      child: InkWell(
        onTap: locked
            ? null
            : proposed == null
            ? toggle
            : () => adjust(f),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 4 : 12,
            vertical: 10,
          ),
          child: compact && decisions != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [details, const SizedBox(height: 6), decisions],
                )
              : details,
        ),
      ),
    );
  }

  Widget _fileBrowser(
    List<DesktopFile> visible,
    List<DesktopFile> batch,
    bool wide,
  ) => LayoutBuilder(
    builder: (context, space) {
      final compact =
          space.maxWidth < (tab == 1 ? 730 : 600) ||
          MediaQuery.textScalerOf(context).scale(14) > 16;
      final short = space.maxHeight < 370;
      final onlySelected = tab == 0 && showSelected && batch.isNotEmpty;
      final linked = {
        for (final book in widget.shelf.books)
          if (book.linked) p.canonicalize(book.path),
      };
      final scroll = tab == 1
          ? reviewScroll
          : onlySelected
          ? selectedScroll
          : filesScroll;
      final selectedHere = batch.isEmpty || tab != 0
          ? 0
          : visible.where((file) => selected.contains(file.stamp)).length;
      final allHere = selectedHere == visible.length;

      void filterChanged() {
        if (scroll.hasClients) scroll.jumpTo(0);
        setState(() {});
      }

      final stats = [
        onlySelected
            ? 'Selected books'
            : '${visible.length} ${visible.length == 1 ? "book" : "books"}',
        if (tab == 0 && m.curation.searching) 'Checking new series…',
        if (tab == 0 && m.arrivals.isNotEmpty)
          '${m.arrivals.length} new this session',
        if (!wide && m.last != null)
          'Last scan ${TimeOfDay.fromDateTime(m.last!).format(context)}',
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!short) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    tab == 0 ? 'Your files' : 'Review titles',
                    style: headline.copyWith(fontSize: compact ? 26 : 32),
                  ),
                ),
                if (tab == 0 && !compact && space.maxWidth >= 760)
                  TextButton.icon(
                    icon: const Icon(Icons.find_in_page_outlined),
                    label: const Text('Collection review'),
                    onPressed: locked
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => CollectionHealth(m),
                            ),
                          ),
                  )
                else if (tab == 0)
                  IconButton(
                    tooltip: 'Collection review',
                    icon: const Icon(Icons.find_in_page_outlined),
                    onPressed: locked
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => CollectionHealth(m),
                            ),
                          ),
                  ),
                if (tab == 0 && !compact)
                  FilledButton.icon(
                    style: actionStyle,
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Watch folder'),
                  )
                else if (tab == 0)
                  IconButton(
                    tooltip: 'Watch folder',
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
              ],
            ),
            if (space.maxHeight >= 440 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  tab == 1
                      ? 'Choose which title to keep, or select a suggestion to edit it.'
                      : !m.localTitles && batch.length > batchSize
                      ? 'To suggest titles, select up to $batchSize books at a time.'
                      : 'Select books to read in Mana Reader on this PC or send to a device over Wi-Fi.',
                  style: _secondary,
                ),
              ),
            const SizedBox(height: 12),
          ],
          if (!onlySelected)
            TextField(
              key: ValueKey('filter-$tab'),
              controller: query,
              onChanged: (_) => filterChanged(),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Filter by title or filename',
                suffixIcon: query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear filter',
                        onPressed: () {
                          query.clear();
                          filterChanged();
                        },
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
          if (!short || tab == 0 && !onlySelected)
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      stats.join('  ·  '),
                      style: _secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (tab == 0 && m.repeated.isNotEmpty && !onlySelected)
                  Tooltip(
                    message: showDuplicates
                        ? 'Hide verified duplicates'
                        : 'Show all verified duplicates',
                    child: TextButton.icon(
                      icon: Icon(
                        showDuplicates
                            ? Icons.visibility_off_outlined
                            : Icons.copy_all_outlined,
                      ),
                      label: Text(
                        compact
                            ? '${m.repeated.length}'
                            : showDuplicates
                            ? 'Hide duplicates'
                            : 'Show ${m.repeated.length} duplicates',
                      ),
                      onPressed: () =>
                          setState(() => showDuplicates = !showDuplicates),
                    ),
                  ),
                if (tab == 0 && visible.isNotEmpty && !onlySelected)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 185),
                    child: TextButton(
                      onPressed: locked
                          ? null
                          : () => setState(() {
                              if (allHere) {
                                selected.removeAll(
                                  visible.map((file) => file.stamp),
                                );
                              } else {
                                visible.forEach(selectFile);
                              }
                            }),
                      child: Text(
                        allHere ? 'Deselect matches' : 'Select all matches',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
            )
          else
            const SizedBox(height: 8),
          Expanded(
            child: Material(
              color: paper,
              shape: RoundedRectangleBorder(
                side: const BorderSide(color: rule),
                borderRadius: BorderRadius.circular(16),
              ),
              clipBehavior: Clip.antiAlias,
              child: visible.isEmpty
                  ? const Center(
                      child: Text(
                        'No matches. Try another title or filename.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      key: PageStorageKey('files-$tab-$onlySelected'),
                      controller: scroll,
                      itemCount: visible.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, color: rule),
                      itemBuilder: (_, i) =>
                          _fileRow(visible[i], compact, linked),
                    ),
            ),
          ),
          if (batch.isNotEmpty && tab == 0)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: space.maxHeight * .46),
              child: SingleChildScrollView(
                primary: false,
                child: _selectionBar(
                  batch,
                  batch.length - selectedHere,
                  compact || space.maxWidth < 730,
                ),
              ),
            ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      final q = query.text.trim().toLowerCase();
      final batch = selectedFiles;
      final visible = tab == 0 && showSelected && batch.isNotEmpty
          ? batch
          : tab == 2 ||
                (tab == 0 &&
                    q.isEmpty &&
                    (showDuplicates || m.repeated.isEmpty))
          ? m.files
          : m.files.where((f) {
              if (tab == 0 &&
                  !showDuplicates &&
                  m.repeated.containsKey(f.stamp)) {
                return false;
              }
              final proposal = tab == 1 ? m.pending[f.stamp] : null;
              if (tab == 1 && proposal == null) return false;
              if (q.isEmpty) return true;
              final label = m.label(f);
              return [
                f.filename,
                formatLabel(f.filename),
                label.series,
                label.issue,
                if (proposal != null) ...[proposal.series, proposal.issue],
              ].join(' ').toLowerCase().contains(q);
            }).toList();
      final largeType = MediaQuery.textScalerOf(context).scale(14) > 16;
      final wide = MediaQuery.sizeOf(context).width >= 900 && !largeType;
      final pane = tab == 2
          ? editingFolders
                ? folders()
                : Connections(
                    manager: m,
                    reader: widget.shelf,
                    onFolders: () => switchTab(2, folders: true),
                    onSettings: titlesLocked ? null : configure,
                    onTorrent: locked ? null : torrent,
                    onSend: locked ? null : sendFromConnections,
                    onMatch: () => chooseBookToMatch(context, widget.shelf, m),
                    selectedCount: batch.length,
                  )
          : (tab == 0 ? m.files.isEmpty : m.pendingAvailable == 0)
          ? welcome(review: tab == 1)
          : _fileBrowser(visible, batch, wide);
      final content = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 16,
              wide ? 26 : 8,
              wide ? 32 : 16,
              12,
            ),
            child: CustomScrollView(
              primary: false,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!wide) ...[
                        navigation(false),
                        const SizedBox(height: 12),
                      ],
                      if (locked) const LinearProgressIndicator(),
                      if (m.reviewing) reviewProgress(),
                      if (showPaused ||
                          m.status.isNotEmpty ||
                          m.reviewError != null)
                        statusBar(),
                      if (removedFromSelection.isNotEmpty) selectionNotice(),
                      if (tab == 1)
                        reviewTools(
                          MediaQuery.sizeOf(context).width < 580 || largeType,
                          visible,
                        ),
                    ],
                  ),
                ),
                // Let wrapped notices and controls scroll out of the way in
                // short windows, keeping the list and its actions reachable.
                SliverLayoutBuilder(
                  builder: (context, room) {
                    final remaining =
                        room.viewportMainAxisExtent -
                        room.precedingScrollExtent;
                    final minimum = tab == 0 && m.files.isNotEmpty
                        ? (largeType ? 365.0 : 300.0)
                        : tab == 1 && !largeType && m.pendingAvailable == 0
                        ? 124.0
                        : 220.0;
                    return SliverToBoxAdapter(
                      child: SizedBox(
                        height: remaining < minimum ? minimum : remaining,
                        child: pane,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
      return PopScope(
        canPop: !editingFolders,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && editingFolders) switchTab(2);
        },
        child: Scaffold(
          backgroundColor: tab == 0 && m.files.isEmpty ? ice : canvas,
          appBar: wide
              ? null
              : AppBar(
                  automaticallyImplyLeading: !editingFolders,
                  title: FittedBox(fit: BoxFit.scaleDown, child: header()),
                  actions: [
                    IconButton(
                      onPressed: openPrivate,
                      tooltip: 'Private library',
                      icon: const Icon(Icons.lock_outline_rounded),
                    ),
                    scanButton(),
                  ],
                ),
          body: wide
              ? Row(
                  children: [
                    sidebar(),
                    Expanded(child: content),
                  ],
                )
              : content,
        ),
      );
    },
  );
}
