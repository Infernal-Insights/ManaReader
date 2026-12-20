import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'brand.dart';
import 'desktop_access.dart';
import 'catalog.dart';
import 'folder_import.dart';

enum AddSource { folder, files, images, remote }

Future<AddSource?> chooseSource(BuildContext context) => showDialog<AddSource>(
  context: context,
  builder: (c) => SimpleDialog(
    title: Text('Add books', style: headline.copyWith(fontSize: 24)),
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    children: [
      for (final (choice, icon, title, detail) in [
        (
          AddSource.folder,
          Icons.create_new_folder_outlined,
          'Choose a folder',
          'Add books from this folder and every subfolder.',
        ),
        (
          AddSource.files,
          Icons.library_add_outlined,
          'Choose files',
          'Pick books or a set of image pages.',
        ),
        (
          AddSource.images,
          Icons.photo_library_outlined,
          'Import image folder',
          'Turn loose images in one folder into a single comic.',
        ),
        (
          AddSource.remote,
          Icons.cloud_download_outlined,
          'Wi-Fi or server',
          'Receive books or browse a remote library.',
        ),
      ])
        SizedBox(
          width: 420,
          child: ListTile(
            leading: Icon(icon, color: plum),
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(detail),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 4,
            ),
            onTap: () => Navigator.pop(c, choice),
          ),
        ),
      const Divider(indent: 24, endIndent: 24),
      const Padding(
        padding: EdgeInsets.fromLTRB(24, 8, 24, 8),
        child: Text(
          'ZIP and CBZ comics open directly, including images in subfolders.',
          style: TextStyle(color: muted),
        ),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.only(right: 16),
          child: TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
        ),
      ),
    ],
  ),
);

String _size(int bytes) {
  if (bytes < 1000) return '$bytes B';
  if (bytes < 1000000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
  if (bytes < 1000000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  return '${(bytes / 1000000000).toStringAsFixed(1)} GB';
}

class FolderDialog extends StatefulWidget {
  const FolderDialog(
    this.shelf,
    this.folder,
    this.approved, {
    super.key,
    this.selection,
    this.fromManager = false,
  });
  final Shelf shelf;
  final String? folder;
  final FolderScan? selection;
  final bool fromManager;
  final Map<String, Labels> approved;
  @override
  State<FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<FolderDialog> {
  FolderScan? scan;
  int? available;
  ImportReport? report;
  String? error;
  bool link = hasManaShelf;
  bool importing = false, stopping = false;
  int position = 0;
  String current = '';

  @override
  void initState() {
    super.initState();
    locate();
  }

  Future<void> locate() async {
    try {
      final found =
          widget.selection ??
          await scanFolder(widget.folder!, widget.shelf.root);
      if (!mounted) return;
      final space = await freeBytes(widget.shelf.root);
      if (!mounted) return;
      setState(() {
        scan = found;
        available = space;
        if (found.files.isEmpty) {
          error = widget.selection != null
              ? "No supported books selected."
              : found.skipped.isNotEmpty
              ? 'Could not read all folders. Check folder access and try again.'
              : 'No supported books found in this folder or its subfolders. For loose images, choose Import image folder.';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is PlatformException && e.code == 'permission'
              ? 'Folder access was lost. Choose the folder again to grant access.'
              : 'Could not scan this folder. Reconnect its drive or choose a different folder.',
        );
      }
    }
  }

  Future<void> start() async {
    setState(() => importing = true);
    try {
      if (Platform.isMacOS && link && !widget.fromManager) {
        // Save one grant for a whole folder, even for large libraries. Files
        // chosen individually need separate grants. Copies need none.
        final folder = widget.folder;
        final paths = folder == null
            ? scan!.files.map((file) => file.path)
            : [folder];
        for (final path in paths) {
          if (stopping || !mounted) break;
          if (!await macAccess.remember(path)) {
            throw const FormatException(
              'Could not save access. Choose the original folder or files again, or select Copy into library.',
            );
          }
        }
      }
      final result = await importFolder(
        widget.shelf,
        scan!,
        link: link,
        approved: widget.approved,
        cancelled: () => stopping || !mounted,
        progress: (n, path) {
          if (mounted) {
            setState(() {
              position = n;
              current = path;
            });
          }
        },
      );
      if (mounted) setState(() => report = result);
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FormatException
              ? e.message
              : 'Unable to save the library. Check available storage.',
        );
      }
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  Widget preview(FolderScan found, bool fits) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '${found.files.length} ${found.files.length == 1 ? "book" : "books"} · ${found.unknownSize ? "at least " : ""}${_size(found.bytes)}',
        style: const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.bold,
          color: plum,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        widget.selection != null
            ? (found.files.length == 1
                  ? found.files.single.relative
                  : 'Selected files')
            : Platform.isAndroid
            ? 'Includes all subfolders.'
            : '${widget.folder} · Includes all subfolders',
        style: const TextStyle(color: muted),
      ),
      if (found.skipped.isNotEmpty)
        Text('${found.skipped.length} unavailable items skipped.'),
      const SizedBox(height: 16),
      if (hasManaShelf)
        RadioGroup<bool>(
          groupValue: link,
          onChanged: (value) => setState(() => link = value!),
          child: Column(
            children: [
              const RadioListTile<bool>(
                contentPadding: EdgeInsets.zero,
                value: true,
                title: Text('Read in place'),
                subtitle: Text(
                  'Keep books where they are. Leave the drive connected to read them.',
                ),
              ),
              const RadioListTile<bool>(
                contentPadding: EdgeInsets.zero,
                value: false,
                title: Text('Copy into library'),
                subtitle: Text('Keep a separate copy on this computer.'),
              ),
            ],
          ),
        )
      else
        const Text(
          'Books will be copied into your library for offline reading.',
        ),
      const SizedBox(height: 12),
      if (link)
        const Text(
          'Covers load as you browse. Repeated file paths are skipped.',
          style: TextStyle(color: muted),
        )
      else if (available != null)
        Text(
          '${_size(available!)} available. ${fits ? "Duplicate copies are skipped." : "Not enough room for this folder. Choose a smaller folder${hasManaShelf ? " or read in place" : ""}."}',
          style: TextStyle(
            color: fits ? muted : Theme.of(context).colorScheme.error,
          ),
        ),
    ],
  );

  Widget summary(ImportReport result) {
    final unavailable = scan?.skipped.length ?? 0;
    final failed = result.errors.length - unavailable;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${result.added} added  ·  ${result.duplicates} already in your library',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (result.errors.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            [
              if (unavailable > 0) '$unavailable unavailable',
              if (failed > 0) '$failed failed',
            ].join('  ·  '),
          ),
          for (final issue in result.errors.take(30))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(issue, style: const TextStyle(color: muted)),
            ),
          if (result.errors.length > 30)
            Text('… and ${result.errors.length - 30} more'),
        ],
        if (result.stopped) ...[
          const SizedBox(height: 12),
          const Text(
            'Books already added are ready to read. Choose the folder again to resume after fixing any issues. Existing books are skipped.',
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final found = scan, result = report;
    final done = error != null || result != null;
    final fits =
        found == null || available == null || found.copyBytes < available!;
    return PopScope(
      canPop: !importing,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        scrollable: true,
        title: Text(
          error != null
              ? 'Unable to import'
              : result != null
              ? (result.stopped ? 'Import stopped' : 'Import complete')
              : importing
              ? 'Adding books'
              : found == null
              ? 'Scanning subfolders'
              : widget.selection != null
              ? 'Add books'
              : 'Add folder',
        ),
        content: SizedBox(
          width: 420,
          child: error != null
              ? Text(error!)
              : result != null
              ? summary(result)
              : importing || found == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LinearProgressIndicator(
                      value: found == null
                          ? null
                          : position / found.files.length,
                    ),
                    const SizedBox(height: 14),
                    if (found != null) ...[
                      Text(
                        stopping
                            ? 'Stopping after the current book…'
                            : '$position of ${found.files.length}',
                      ),
                      Text(
                        current,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: muted),
                      ),
                    ] else
                      const Text(
                        'Looking for books in the selected folder and all subfolders.',
                      ),
                  ],
                )
              : preview(found, fits),
        ),
        actions: [
          if (done)
            FilledButton(
              onPressed: () => Navigator.pop(context, result?.added ?? 0),
              child: const Text('Done'),
            )
          else if (importing)
            TextButton(
              onPressed: stopping
                  ? null
                  : () => setState(() => stopping = true),
              child: const Text('Stop'),
            )
          else ...[
            TextButton(
              onPressed: () async {
                if (Platform.isAndroid &&
                    widget.selection == null &&
                    found == null) {
                  try {
                    await folderChannel.invokeMethod<void>('cancel');
                  } on PlatformException {
                    /* The scan already ended. */
                  }
                }
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('Cancel'),
            ),
            if (found != null)
              FilledButton(
                onPressed: link || fits ? start : null,
                child: Text(found.files.length == 1 ? 'Add book' : 'Add all'),
              ),
          ],
        ],
      ),
    );
  }
}
