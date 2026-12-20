import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'catalog.dart';
import 'formats.dart';
import 'manager.dart';
import 'storage.dart';
export 'storage.dart' show freeBytes, folderChannel;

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
  // Folder imports stream into the library's staging file, including SAF.
  int get copyBytes => bytes;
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

Stream<List<int>> readFolderDocument(String path) async* {
  await folderChannel.invokeMethod<bool>('openBook', {'path': path});
  try {
    while (true) {
      final chunk = await folderChannel.invokeMethod<Uint8List>('readBook');
      if (chunk == null) throw const FormatException('Document unavailable');
      if (chunk.isEmpty) return;
      yield chunk;
    }
  } finally {
    await folderChannel.invokeMethod<bool>('closeBook');
  }
}

class _StopCopy implements Exception {}

Stream<List<int>> _copyBytes(
  FolderFile file,
  void Function(int)? progress,
  bool Function() cancelled,
) async* {
  final source = Platform.isAndroid && file.path.startsWith('content://')
      ? readFolderDocument(file.path)
      : File(file.path).openRead();
  final timer = Stopwatch()..start();
  var received = 0;
  const incomplete = FormatException('File changed or the copy was incomplete');
  await for (final chunk in source) {
    if (cancelled()) throw _StopCopy();
    received += chunk.length;
    if (file.size >= 0 && received > file.size) throw incomplete;
    yield chunk;
    if (timer.elapsedMilliseconds >= 200 || received == file.size) {
      progress?.call(received);
      timer.reset();
    }
  }
  if (cancelled()) throw _StopCopy();
  if (file.size >= 0 && received != file.size) throw incomplete;
}

Future<ImportReport> importFolder(
  Shelf shelf,
  FolderScan scan, {
  required bool link,
  required bool Function() cancelled,
  required void Function(int index, String name) progress,
  void Function(int bytes)? copyProgress,
  Map<String, Labels> approved = const {},
  Map<String, CatalogMatch> matches = const {},
}) async {
  final report = ImportReport()
    ..errors.addAll(scan.skipped.map((x) => 'Skipped inaccessible item · $x'));
  final known = <String>{};
  final copies = <int, Set<String>>{};
  final pending = <Book>[];
  final other = Platform.isAndroid ? <String>{} : shelf.otherEntryIds();
  if (link) {
    for (final id in other.where((id) => !id.startsWith('link-'))) {
      final file = File(p.join(shelf.otherRoot.path, id, 'source'));
      final size = (await file.stat()).size;
      (copies[size] ??= {}).add(id);
    }
  }
  for (final b in shelf.books) {
    if (b.linked) {
      known.add(p.canonicalize(b.path));
    }
  }
  final tick = Stopwatch()..start();
  final addedAt = DateTime.now().millisecondsSinceEpoch;
  for (final (i, f) in scan.files.indexed) {
    if (cancelled()) {
      report.stopped = true;
      break;
    }
    if (!link ||
        i == 0 ||
        tick.elapsedMilliseconds > 90 ||
        i == scan.files.length - 1) {
      progress(i + 1, f.relative);
      tick.reset();
      await Future<void>.delayed(Duration.zero);
    }
    try {
      Labels? override;
      CatalogMatch? match;
      if (!Platform.isAndroid) {
        if (!known.add(p.canonicalize(f.path)) ||
            (other.isNotEmpty &&
                other.contains(p.basename(shelf.linkDir(f.path).path)))) {
          report.duplicates++;
          continue;
        }
        final stat = await File(f.path).stat();
        if (stat.type != FileSystemEntityType.file || stat.size != f.size) {
          throw const FormatException('File changed or is unavailable');
        }
        final stamp =
            '${stat.modified.millisecondsSinceEpoch}/${f.size}/${f.path}';
        override = approved[stamp];
        match = matches[stamp];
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
            ...catalogFields(match),
          }),
        );
      } else if (await shelf.add(
            f.name,
            _copyBytes(f, copyProgress, cancelled),
            override: override,
            match: match,
          ) ==
          null) {
        report.duplicates++;
      } else {
        report.added++;
      }
    } on _StopCopy {
      report.stopped = true;
      break;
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
    final count = await shelf.addLinks(pending, cancelled: cancelled);
    report.added += count;
    if (cancelled() && count == 0) {
      report.stopped = true;
    } else {
      report.duplicates += pending.length - count;
    }
  }
  return report;
}
