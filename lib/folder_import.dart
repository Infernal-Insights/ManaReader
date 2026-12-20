import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' show GetDiskFreeSpaceEx;
import 'catalog.dart';
import 'desktop_access.dart';
import 'formats.dart';
import 'manager.dart';

const folderChannel = MethodChannel('mana_reader/folder');
typedef FolderFile = ({
  String path,
  String name,
  String relative,
  int size,
  Labels? labels,
});

class FolderScan {
  FolderScan(this.files, this.skipped);
  final List<FolderFile> files;
  final List<String> skipped;
  late final bytes = files.fold(0, (total, f) => total + math.max(0, f.size));
  late final unknownSize = files.any((f) => f.size < 0);
  // SAF stages only the current document, not the entire folder.
  int get copyBytes =>
      bytes +
      (Platform.isAndroid
          ? files
                .where((f) => f.path.startsWith('content://'))
                .fold(0, (size, f) => math.max(size, f.size))
          : 0);
}

Future<String?> pickBookFolder() => Platform.isAndroid || Platform.isIOS
    ? folderChannel.invokeMethod<String>('pick')
    : FilePicker.platform.getDirectoryPath(dialogTitle: 'Choose a book folder');

Future<void> releaseBookFolder() async {
  if (!Platform.isIOS) return;
  try {
    await folderChannel.invokeMethod<void>('release');
  } on PlatformException {
    debugPrint('Could not release iOS folder access.');
  } on MissingPluginException {
    // A detached engine has already dropped the native session.
  }
}

Future<int?> freeBytes(Directory root) async {
  if (Platform.isAndroid) return folderChannel.invokeMethod<int>('freeBytes');
  if (Platform.isMacOS) return macAccess.freeBytes();
  if (!Platform.isWindows) return null;
  return using((arena) {
    final value = arena<Uint64>();
    final path = root.absolute.path.toNativeUtf16(allocator: arena);
    return GetDiskFreeSpaceEx(path, value, nullptr, nullptr) == 0
        ? null
        : value.value;
  });
}

FolderScan _localScan((String, String) paths) {
  final (folder, exclude) = paths;
  final found = discover([folder], exclude: exclude);
  return FolderScan([
    for (final f in found.files)
      (
        path: f.path,
        name: f.filename,
        relative: p.relative(f.path, from: folder),
        size: f.size,
        labels: f.guess,
      ),
  ], found.skipped);
}

Future<FolderScan> scanFolder(String folder, Directory library) async {
  if (!Platform.isAndroid) {
    return compute(_localScan, (folder, library.path));
  }
  final found = await folderChannel.invokeMapMethod<String, dynamic>('scan', {
    'root': folder,
    'extensions': bookExtensions.toList(),
  });
  final files = <FolderFile>[];
  for (final entry in (found!['files'] as List).cast<Map>()) {
    final name = entry['name'] as String;
    if (!supported(name) || entry['size'] == 0) continue;
    files.add((
      name: name,
      path: entry['path'] as String,
      relative: entry['relative'] as String,
      size: entry['size'] as int,
      labels: null,
    ));
  }
  return FolderScan(files, List<String>.from(found['skipped']));
}

Future<String> _digest(String file) async =>
    (await sha256.bind(File(file).openRead()).first).toString();

class ImportReport {
  int added = 0, duplicates = 0;
  bool stopped = false;
  final errors = <String>[];
}

Future<Book?> _copy(Shelf shelf, FolderFile f, Labels? override) async {
  File? temp;
  try {
    if (Platform.isAndroid && f.path.startsWith("content://")) {
      final path = await folderChannel.invokeMethod<String>('stage', {
        'path': f.path,
      });
      temp = File(path!);
    }
    return await shelf.add(
      f.name,
      (temp ?? File(f.path)).openRead(),
      override: override,
    );
  } finally {
    if (temp != null && await temp.exists()) await temp.delete();
  }
}

Future<ImportReport> importFolder(
  Shelf shelf,
  FolderScan scan, {
  required bool link,
  required bool Function() cancelled,
  required void Function(int index, String name) progress,
  Map<String, Labels> approved = const {},
}) async {
  final report = ImportReport()
    ..errors.addAll(scan.skipped.map((x) => 'Skipped inaccessible item · $x'));
  final known = <String>{};
  final copies = <int, Set<String>>{};
  final pending = <Book>[];
  for (final b in shelf.books) {
    if (b.linked) {
      known.add(p.canonicalize(b.path));
    } else if (link) {
      // Only hash candidates that could be an existing copied book.
      final size = (await File(b.path).stat()).size;
      (copies[size] ??= {}).add(p.basename(b.dir.path));
    }
  }
  final tick = Stopwatch()..start();
  final addedAt = DateTime.now().millisecondsSinceEpoch;
  for (final (i, f) in scan.files.indexed) {
    if (cancelled()) {
      report.stopped = true;
      break;
    }
    if (i == 0 || tick.elapsedMilliseconds > 90 || i == scan.files.length - 1) {
      progress(i + 1, f.relative);
      tick.reset();
      await Future<void>.delayed(Duration.zero);
    }
    try {
      Labels? override;
      if (!Platform.isAndroid) {
        if (!known.add(p.canonicalize(f.path))) {
          report.duplicates++;
          continue;
        }
        final stat = await File(f.path).stat();
        if (stat.type != FileSystemEntityType.file || stat.size != f.size) {
          throw const FormatException('File changed or is unavailable');
        }
        override =
            approved['${stat.modified.millisecondsSinceEpoch}/${f.size}/${f.path}'];
      }
      if (link) {
        final matches = copies[f.size];
        if (matches != null &&
            matches.contains(await compute(_digest, f.path))) {
          report.duplicates++;
          continue;
        }
        final labels = override ?? f.labels ?? identify(f.name);
        pending.add(
          Book(shelf.linkDir(f.path), {
            'linkedPath': f.path,
            'name': f.name,
            'added': addedAt,
            'series': labels.series,
            'issue': labels.issue,
            'customLabels': override != null,
          }),
        );
      } else if (await _copy(shelf, f, override) == null) {
        report.duplicates++;
      } else {
        report.added++;
      }
    } catch (e) {
      final osError = e is FileSystemException ? e.osError?.errorCode : null;
      final full =
          (Platform.isWindows ? osError == 112 : osError == 28) ||
          (e is PlatformException && e.code == 'no_space');
      final accessLost =
          (Platform.isWindows
              ? osError == 5
              : const [1, 13].contains(osError)) ||
          (e is PlatformException && e.code == 'permission');
      final reason = full
          ? 'Not enough free space'
          : accessLost
          ? 'Access lost. Choose the folder again.'
          : e is FormatException
          ? e.message
          : 'Unable to import';
      report.errors.add('${f.relative} · $reason');
      if (full) {
        report.stopped = true;
        break;
      }
    }
  }
  if (pending.isNotEmpty) {
    await shelf.addLinks(pending);
    report.added += pending.length;
  }
  return report;
}
