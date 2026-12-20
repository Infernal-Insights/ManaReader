import 'dart:io';

import 'package:path/path.dart' as p;

import 'catalog.dart';
import 'formats.dart';

class DesktopFile {
  DesktopFile(this.path, this.size, this.modified, this.origin)
    : guess = identify(p.basename(path));
  final String path, origin;
  final int size, modified;
  final Labels guess;
  String get filename => p.basename(path);
  late final String stamp = '$modified/$size/$path';
}

// Scan metadata only. No page decoding or library copies on discovery.
({List<DesktopFile> files, List<String> skipped}) discover(
  List<String> roots, {
  String? exclude,
}) {
  final result = <DesktopFile>[];
  final skipped = <String>[];
  for (final path in roots) {
    final root = Directory(path);
    final directories = [root];
    while (directories.isNotEmpty) {
      final dir = directories.removeLast();
      if (exclude != null && p.equals(dir.path, exclude)) continue;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        skipped.add(dir.path);
        continue;
      }
      for (final entity in entries) {
        if (entity is Directory) {
          directories.add(entity);
          continue;
        }
        if (entity is! File || !supported(entity.path)) {
          continue;
        }
        final info = entity.statSync();
        if (info.type != FileSystemEntityType.file || info.size == 0) continue;
        result.add(
          DesktopFile(
            entity.path,
            info.size,
            info.modified.millisecondsSinceEpoch,
            path,
          ),
        );
      }
    }
  }
  return (files: result, skipped: skipped);
}
