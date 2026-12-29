import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'brand.dart';
import 'desktop_access.dart';
import 'catalog.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
import 'manager.dart';
import 'private_access.dart';
import 'private_library.dart';
import 'send_dialog.dart';

// Resolve Reader links by path. For PC copies only compare bytes when the
// length matches. Titles alone are never used to change an entry's privacy.
Future<int> protectLocalBooks(Manager manager, Shelf main) async {
  final linked = <Book>[];
  var unchecked = 0;
  final copies = <int, Map<String, Book>>{};
  for (final book in main.books.toList()) {
    if (book.linked) {
      if (manager.isPrivatePath(book.path)) linked.add(book);
    } else {
      final size = (await File(book.path).stat()).size;
      if (size > 0) (copies[size] ??= {})[p.basename(book.dir.path)] = book;
    }
  }
  if (copies.isNotEmpty) {
    for (final f in manager.privateFiles.toList()) {
      final bucket = copies[f.size];
      if (bucket == null || bucket.isEmpty) continue;
      try {
        final digest = await sha256.bind(File(f.path).openRead()).first;
        final match = bucket.remove(digest.toString());
        if (match != null) linked.add(match);
      } on FileSystemException {
        unchecked++;
      }
    }
  }
  if (linked.isEmpty) return unchecked;
  final failures = await main.moveBooksTo(main.loadPrivateLibrary(), linked);
  return failures.length + unchecked;
}

Future<bool> markPrivateSources(
  BuildContext context,
  Manager manager,
  Shelf main, {
  List<DesktopFile>? books,
  String? folder,
}) async {
  final targets = folder == null
      ? books!.map((b) => b.path).toList()
      : [folder];
  if (targets.isEmpty) return false;
  final description = folder == null
      ? 'Hide ${targets.length} selected ${targets.length == 1 ? "book" : "books"} in Mana Server.'
      : 'Hide this folder, its subfolders and future books in Mana Server.\n\n$folder';
  if (!await requestPrivateAccess(
        context,
        PrivateAccess(main.root),
        sources:
            '$description\n\nMatching books in Reader on this PC move to Private library. Send the books to apply privacy on the tablet.',
      ) ||
      !context.mounted) {
    return false;
  }
  try {
    if (folder != null &&
        Platform.isMacOS &&
        !manager.roots.contains(folder) &&
        !await macAccess.remember(folder)) {
      throw const FileSystemException();
    }
    manager.setPrivacy(
      targets,
      private: true,
      folder: folder != null,
      watch: folder != null,
    );
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Couldn’t save the privacy setting. No changes were made.',
          ),
        ),
      );
    }
    return false;
  }
  if (folder != null) await manager.scan();
  var error = false;
  try {
    error = await protectLocalBooks(manager, main) != 0;
  } catch (_) {
    error = true;
  }
  if (error && context.mounted) {
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (c) => AlertDialog(
        title: const Text('Check Mana Reader on this PC'),
        content: const Text(
          'Mana Server saved your privacy settings. Some Reader copies could not be checked or moved. Use Book details in Reader to check them.',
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
  return true;
}

Future<void> openPrivateShelf(
  BuildContext context,
  Manager manager,
  Shelf main,
) async {
  final access = PrivateAccess(main.root);
  if (!await requestPrivateAccess(context, access) || !context.mounted) return;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      allowSnapshotting: false,
      pageBuilder: (_, _, _) => PrivateSession(
        access: access,
        builder: (close) =>
            _PrivateShelf(manager: manager, main: main, close: close),
      ),
    ),
  );
}

class _PrivateShelf extends StatefulWidget {
  const _PrivateShelf({
    required this.manager,
    required this.main,
    required this.close,
  });
  final Manager manager;
  final Shelf main;
  final VoidCallback close;
  @override
  State<_PrivateShelf> createState() => _PrivateShelfState();
}

class _PrivateShelfState extends State<_PrivateShelf> {
  Manager get manager => widget.manager;
  final selected = <String>{};
  final query = TextEditingController();
  bool sources = false, includeMain = false;

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> addFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a private folder',
    );
    if (path == null || !mounted) return;
    try {
      if (Platform.isMacOS && !await macAccess.remember(path)) {
        throw const FileSystemException();
      }
      manager.setPrivacy([path], private: true, folder: true, watch: true);
      await manager.scan();
      if (await protectLocalBooks(manager, widget.main) != 0) {
        throw const FileSystemException();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Check the folder settings and any existing copies in Mana Reader.',
            ),
          ),
        );
      }
    }
  }

  Future<void> unmark(String path, bool folder) async {
    final confirm = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('Remove private setting?'),
        content: Text(
          '$path\n\nThis source can appear in Files and future transfers to the main library. Other private settings still apply. Books already on devices stay private.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove setting'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      setState(() => selected.clear());
      manager.setPrivacy([path], private: false, folder: folder);
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Couldn’t save. The private setting is still active.'),
        ),
      );
    }
  }

  Future<void> send(List<DesktopFile> batch) async {
    final sent = await sendToDevice(context, manager, batch);
    if (mounted) setState(() => selected.removeAll(sent));
  }

  Future<void> addToReader(List<DesktopFile> batch) async {
    final scan = FolderScan([
      for (final f in batch)
        (
          path: f.path,
          name: f.filename,
          relative: f.filename,
          size: f.size,
          labels: f.guess,
        ),
    ], []);
    final count = await showDialog<int>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (_) => FolderDialog(
        widget.main.loadPrivateLibrary(),
        null,
        manager.approved,
        matches: manager.matches,
        selection: scan,
      ),
    );
    if (mounted && count == batch.length) setState(() => selected.clear());
  }

  Widget source(String path, bool folder) => ListTile(
    leading: Icon(
      folder ? Icons.folder_outlined : Icons.book_outlined,
      color: teal,
    ),
    title: Text(p.basename(path), maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(path, maxLines: 3, overflow: TextOverflow.ellipsis),
    trailing: IconButton(
      tooltip: 'Remove private setting',
      icon: const Icon(Icons.lock_open_outlined),
      onPressed: manager.busy ? null : () => unmark(path, folder),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: manager,
    builder: (context, _) {
      final folders = manager.privateFolders.toList();
      final singles = manager.privateBooks.toList();
      final items = [
        ...manager.privateFiles,
        if (includeMain) ...manager.files,
      ];
      final batch = items.where((f) => selected.contains(f.stamp)).toList();
      final term = query.text.trim().toLowerCase();
      final visible = term.isEmpty
          ? items
          : items
                .where(
                  (f) => '${manager.label(f).series} ${f.path}'
                      .toLowerCase()
                      .contains(term),
                )
                .toList();
      final privateCount = batch
          .where((f) => manager.isPrivatePath(f.path))
          .length;
      final all =
          visible.isNotEmpty &&
          visible.every((f) => selected.contains(f.stamp));
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Lock and return to Mana Server',
            icon: const Icon(Icons.lock_outline_rounded),
            onPressed: widget.close,
          ),
          title: const Text('Private library'),
          actions: [
            IconButton(
              tooltip: 'Scan now',
              onPressed: manager.busy ? null : manager.scan,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 940),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    if (manager.busy) const LinearProgressIndicator(),
                    Expanded(
                      child: CustomScrollView(
                        slivers: [
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      ChoiceChip(
                                        label: Text(
                                          'Books · ${manager.privateFiles.length}',
                                        ),
                                        selected: !sources,
                                        onSelected: (_) =>
                                            setState(() => sources = false),
                                      ),
                                      ChoiceChip(
                                        label: const Text('Privacy settings'),
                                        selected: sources,
                                        onSelected: (_) =>
                                            setState(() => sources = true),
                                      ),
                                      OutlinedButton.icon(
                                        icon: const Icon(
                                          Icons.create_new_folder_outlined,
                                        ),
                                        onPressed: manager.busy
                                            ? null
                                            : addFolder,
                                        label: const Text('Add private folder'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    sources
                                        ? 'Private folders include all subfolders and future downloads. Remove a setting here to change future transfers.'
                                        : 'Private books go straight to Private library when you send them. Set up a PIN on the tablet once, then use Receive over Wi-Fi from its main library.',
                                    style: const TextStyle(color: muted),
                                  ),
                                  if (!sources) ...[
                                    const SizedBox(height: 14),
                                    TextField(
                                      controller: query,
                                      onChanged: (_) => setState(() {}),
                                      enableSuggestions: false,
                                      enableIMEPersonalizedLearning: false,
                                      decoration: const InputDecoration(
                                        hintText: 'Search books or folders',
                                        prefixIcon: Icon(Icons.search),
                                      ),
                                    ),
                                    Wrap(
                                      spacing: 12,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        TextButton(
                                          onPressed: visible.isEmpty
                                              ? null
                                              : () => setState(() {
                                                  for (final f in visible) {
                                                    if (all) {
                                                      selected.remove(f.stamp);
                                                    } else {
                                                      selected.add(f.stamp);
                                                    }
                                                  }
                                                }),
                                          child: Text(
                                            all
                                                ? 'Deselect shown'
                                                : 'Select shown',
                                          ),
                                        ),
                                        FilterChip(
                                          label: const Text(
                                            'Include main books',
                                          ),
                                          selected: includeMain,
                                          onSelected: (v) => setState(() {
                                            includeMain = v;
                                            if (!v) {
                                              selected.removeAll(
                                                manager.files.map(
                                                  (f) => f.stamp,
                                                ),
                                              );
                                            }
                                          }),
                                        ),
                                      ],
                                    ),
                                  ],
                                  if (sources
                                      ? folders.isEmpty && singles.isEmpty
                                      : visible.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 24,
                                      ),
                                      child: Text(
                                        term.isNotEmpty && !sources
                                            ? 'No matching books.'
                                            : 'Add a private folder here or select books in Files and choose Make private.',
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (sources)
                            SliverList.builder(
                              itemCount: folders.length + singles.length,
                              itemBuilder: (_, i) => i < folders.length
                                  ? source(folders[i], true)
                                  : source(singles[i - folders.length], false),
                            )
                          else
                            SliverList.builder(
                              itemCount: visible.length,
                              itemBuilder: (_, i) {
                                final f = visible[i];
                                final label = manager.label(f);
                                final folder = manager.inheritedFrom(f.path);
                                final hidden = manager.isPrivatePath(f.path);
                                return CheckboxListTile(
                                  value: selected.contains(f.stamp),
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  onChanged: (v) => setState(() {
                                    if (v == true) {
                                      selected.add(f.stamp);
                                    } else {
                                      selected.remove(f.stamp);
                                    }
                                  }),
                                  title: Text(
                                    displayTitle(label.series, label.issue),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    '${hidden ? (folder == null ? "Private" : "Private · ${p.basename(folder)}") : "Main library"} · ${f.filename}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  secondary: Icon(
                                    hidden
                                        ? Icons.lock_outline_rounded
                                        : Icons.library_books_outlined,
                                    color: hidden ? teal : muted,
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                    if (!sources && batch.isNotEmpty) ...[
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '$privateCount private · ${batch.length - privateCount} main',
                            ),
                            TextButton(
                              onPressed: () => setState(() => selected.clear()),
                              child: const Text('Clear'),
                            ),
                            if (privateCount == batch.length)
                              OutlinedButton(
                                onPressed: manager.busy
                                    ? null
                                    : () => addToReader(batch),
                                child: const Text('Add to private Reader'),
                              ),
                            FilledButton.icon(
                              icon: const Icon(Icons.wifi_rounded),
                              onPressed: manager.busy
                                  ? null
                                  : () => send(batch),
                              label: const Text('Send to device'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
