import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'brand.dart';
import 'desktop_access.dart';
import 'feed_download.dart' show publishDownload;
import 'formats.dart';
import 'manager.dart';
import 'storage.dart';

Future<Directory?> downloadDirectory(
  BuildContext context,
  Manager manager, {
  bool choose = false,
}) async {
  try {
    final current = manager.downloadPath;
    if (!choose && current != null && Directory(current).existsSync()) {
      return Directory(current);
    }
    if (Platform.isMacOS) {
      // A watched folder may have only a read-only grant. Let the system
      // picker authorize just the destination selected for future downloads.
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Choose a folder for Mana Server downloads',
        initialDirectory: current,
      );
      if (path == null || !context.mounted) return null;
      if (!await macAccess.remember(path, downloads: true)) {
        throw const FileSystemException();
      }
      manager.watchDownloads(path);
      return Directory(path);
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Choose a download folder'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 12),
            child: Text(
              'Use a watched folder or choose where to create a new “Mana Server Downloads” folder. Books appear in Files for reading or sending.',
            ),
          ),
          for (final path in manager.visibleRoots)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, path),
              child: Text(path, style: const TextStyle(color: teal)),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: const Text(
              'Create a download folder…',
              style: TextStyle(color: teal, fontWeight: FontWeight.bold),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (!context.mounted || selected == null) return null;
    final Directory folder;
    if (selected.isNotEmpty) {
      folder = Directory(selected);
      if (!folder.existsSync()) throw const FileSystemException();
    } else {
      final path = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Where should Mana Server Downloads go?',
      );
      if (!context.mounted || path == null) return null;
      folder = Directory(p.join(path, 'Mana Server Downloads'));
      await folder.create();
    }
    if (!context.mounted) return null;
    manager.watchDownloads(folder.path);
    return folder;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not use that folder. Check access or choose a different folder.',
          ),
        ),
      );
    }
    return null;
  }
}

Future<File> downloadServerFile(
  Directory folder,
  String name,
  Stream<List<int>> data,
) async {
  if (!supported(name) ||
      p.windows.basename(name) != name ||
      RegExp(
        r'[<>:"/\\|?*\x00-\x1f]|^(con|prn|aux|nul|com\d|lpt\d)\.',
        caseSensitive: false,
      ).hasMatch(name)) {
    throw const FormatException('This filename cannot be saved on this PC.');
  }
  final file = File(p.join(folder.path, name));
  void checkDestination() {
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException(
        'This filename already exists. Check Files or change the download folder.',
      );
    }
  }

  checkDestination();
  final capacity = await downloadCapacity(folder);
  final stage = await folder.createTemp('.incoming-');
  final part = File(p.join(stage.path, 'server.part'));
  try {
    var size = 0;
    final sink = await part.open(mode: FileMode.write);
    try {
      await for (final bytes in data.timeout(const Duration(seconds: 60))) {
        size += bytes.length;
        if (capacity != null && size > capacity) {
          throw const FormatException(
            'Not enough space in the download folder for this book.',
          );
        }
        await sink.writeFrom(bytes);
      }
    } finally {
      await sink.close();
    }
    if (size == 0) {
      throw const FormatException('The downloaded file was empty.');
    }
    checkDestination();
    await publishDownload(part, file);
    return file;
  } on FileSystemException catch (error) {
    if (error.osError?.errorCode == (Platform.isWindows ? 112 : 28)) {
      throw const FormatException('The download folder ran out of space.');
    }
    rethrow;
  } finally {
    if (part.existsSync()) await part.delete();
    await stage.delete();
  }
}
