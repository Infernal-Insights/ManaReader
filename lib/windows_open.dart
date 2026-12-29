import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'catalog.dart';
import 'formats.dart';
import 'manager.dart';

// Existing portable shortcuts and sign-in links can still open the server.
bool isServerLaunch(String argument) =>
    argument == '--manaserver' || argument == '--manashelf';

// Explorer sends a quoted path, not a URL. Never split it on whitespace or
// treat ordinary archives as shell documents. In-app imports still accept them.
String? windowsBookArgument(Iterable<String> arguments) {
  for (final argument in arguments) {
    if (argument.startsWith('-') || !supported(argument)) continue;
    final extension = p.extension(argument).toLowerCase();
    if (const {'.zip', '.7z', '.rar', '.tar'}.contains(extension)) continue;
    return p.normalize(p.absolute(argument));
  }
  return null;
}

const windowsLaunchChannel = BasicMessageChannel<Object?>(
  'mana_reader/windows_launch',
  StandardMessageCodec(),
);

/// Open exactly one file, without scanning its parent folder or importing a
/// second copy. Respect the same private paths and approved titles as Add books.
Future<Book> windowsBook(Shelf shelf, Manager? manager, String path) async {
  const private = FormatException('Open this book from Private library.');
  final file = File(path);
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size == 0) {
    throw const FormatException('The file is empty or unavailable.');
  }
  final resolved = await file.resolveSymbolicLinks();
  for (final location in {path, resolved}) {
    if (manager?.isPrivatePath(location) == true ||
        p.isWithin(shelf.privateRoot.path, location) ||
        Directory(
          p.join(
            shelf.privateRoot.path,
            p.basename(shelf.linkDir(location).path),
          ),
        ).existsSync()) {
      throw private;
    }
  }
  final stamp = '${stat.modified.millisecondsSinceEpoch}/${stat.size}/$path';
  return shelf.linkForReading(
    path,
    stat.size,
    labels: manager?.approved[stamp],
    match: manager?.matches[stamp],
  );
}
