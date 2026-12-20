import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'catalog.dart';
import 'device_budget.dart';
import 'folder_import.dart';
import 'library_backup.dart';

class BackupDialog extends StatefulWidget {
  const BackupDialog(this.shelf, {super.key, this.isPrivateSource});
  final Shelf shelf;
  final bool Function(String)? isPrivateSource;
  @override
  State<BackupDialog> createState() => _BackupDialogState();
}

class _BackupDialogState extends State<BackupDialog> {
  bool busy = false, stop = false, changed = false;
  String status = '';
  MainLibraryBackup? plan;
  final timer = Stopwatch()..start();
  void report(int done, int total, int bytes) {
    if (!mounted || (done < total && timer.elapsedMilliseconds < 250)) return;
    timer.reset();
    setState(
      () => status =
          '$done of $total books · ${(bytes / 1048576).toStringAsFixed(1)} MiB',
    );
  }

  bool cancelled() => stop || !mounted;
  Future<bool> save(MainLibraryBackup backup) async {
    final source = backup.write(progress: report, cancel: cancelled);
    if (Platform.isAndroid) {
      if (await folderChannel.invokeMethod<bool>('pickBackup', {
            'save': true,
          }) !=
          true) {
        return false;
      }
      try {
        await for (final bytes in source) {
          await folderChannel.invokeMethod<bool>(
            'writeBackup',
            bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
          );
        }
      } finally {
        await folderChannel.invokeMethod<bool>('closeBackup');
      }
      return true;
    }
    final folder = await pickBookFolder();
    if (folder == null) return false;
    try {
      final available = await freeBytes(Directory(folder));
      if (available != null &&
          available < backup.size + DeviceBudget.current.reserve) {
        throw const FormatException(
          'Choose a destination with more free space.',
        );
      }
      final name =
          'Mana Reader ${DateTime.now().millisecondsSinceEpoch}.manabackup';
      final dest = File(p.join(folder, name));
      final temp = File('${dest.path}.partial');
      await temp.create(exclusive: true);
      try {
        final out = await temp.open(mode: FileMode.writeOnly);
        try {
          await for (final bytes in source) {
            await out.writeFrom(bytes);
          }
          await out.flush();
        } finally {
          await out.close();
        }
        if (await dest.exists()) {
          throw const FormatException(
            'A backup with this name already exists.',
          );
        }
        await temp.rename(dest.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
      return true;
    } finally {
      await releaseBookFolder();
    }
  }

  Stream<List<int>> androidFile() async* {
    while (true) {
      final data = await folderChannel.invokeMethod<Uint8List>('readBackup');
      if (data == null) throw const FormatException('Backup unavailable.');
      if (data.isEmpty) break;
      yield data;
    }
  }

  Future<String> restore() async {
    Stream<List<int>> source;
    if (Platform.isAndroid) {
      if (await folderChannel.invokeMethod<bool>('pickBackup', {
            'save': false,
          }) !=
          true) {
        return '';
      }
      source = androidFile();
    } else {
      final file = await FilePicker.platform.pickFiles(
        dialogTitle: 'Choose a Mana Reader backup',
        withData: false,
      );
      final path = file?.files.single.path;
      if (path == null) return '';
      source = File(path).openRead();
    }
    try {
      final result = await restoreMainLibrary(
        widget.shelf,
        source,
        progress: report,
        cancel: cancelled,
      );
      return '${result.added} restored · ${result.skipped} already present';
    } finally {
      if (Platform.isAndroid) {
        await folderChannel.invokeMethod<bool>('closeBackup');
      }
    }
  }

  Future<void> perform({bool restoring = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      stop = false;
      status = restoring
          ? 'Choose a backup…'
          : plan == null
          ? 'Checking your books…'
          : 'Choose a destination…';
    });
    final before = widget.shelf.books.length;
    try {
      if (restoring) {
        plan = null;
        status = await restore();
      } else if (plan == null) {
        final next = await MainLibraryBackup.plan(
          widget.shelf,
          privatePath: widget.isPrivateSource,
          cancel: cancelled,
        );
        if (next.files.isEmpty) {
          throw const FormatException(
            'No main-library books are available to back up.',
          );
        }
        plan = next;
        status =
            '${next.files.length} books · at least ${(next.size / 1048576).toStringAsFixed(1)} MiB. Choose a local folder or removable drive with enough space.';
      } else {
        final saved = await save(plan!);
        status = saved ? 'Backup saved. Keep it somewhere private.' : '';
        plan = null;
      }
    } on BackupStopped {
      status = restoring
          ? 'Stopped. Completed books were kept.'
          : 'Stopped. Discard any unfinished backup.';
      plan = null;
    } on FormatException catch (e) {
      status = e.message;
      plan = null;
    } catch (_) {
      status = restoring
          ? 'Could not finish. Check the backup and your free space.'
          : 'Backup failed. Check access and free space. Discard any incomplete file.';
      plan = null;
    } finally {
      final n = widget.shelf.books.length - before;
      if (n > 0) changed = true;
      if (restoring && n > 0 && !status.startsWith('$n restored')) {
        status += ' $n restored before stopping. You can retry.';
      }
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Back up & restore'),
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'A local backup includes your main-library books, linked originals, titles, progress, ratings, bookmarks, categories and saved translations.',
            ),
            const SizedBox(height: 12),
            const Text(
              'Backups are unencrypted. Private books, PINs and connections are excluded. A book moved to Private later remains in older backups.',
            ),
            const SizedBox(height: 12),
            const Text(
              'Restore adds missing books as local copies. Existing copies keep their current progress. Only open backups you trust.',
            ),
            const SizedBox(height: 16),
            if (busy) const LinearProgressIndicator(),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    status,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            if (!busy) ...[
              FilledButton.icon(
                onPressed: widget.shelf.books.isEmpty ? null : () => perform(),
                icon: const Icon(Icons.save_alt),
                label: Text(plan == null ? 'Prepare backup' : 'Save backup'),
              ),
              TextButton.icon(
                onPressed: () => perform(restoring: true),
                icon: const Icon(Icons.restore),
                label: const Text('Restore from file'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (busy)
          TextButton(
            onPressed: stop ? null : () => setState(() => stop = true),
            child: Text(stop ? 'Stopping…' : 'Stop'),
          )
        else
          TextButton(
            onPressed: () => Navigator.pop(context, changed),
            child: const Text('Close'),
          ),
      ],
    ),
  );
}
