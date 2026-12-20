import 'dart:io';

import 'package:path/path.dart' as p;

// Set only for local runs. Never commit, bundle or upload a reader's books.
const mangaPath = String.fromEnvironment('MANA_TEST_CBZ');
const skipWithoutManga = mangaPath == ''
    ? 'Supply a local multi-page manga CBZ with --dart-define=MANA_TEST_CBZ=…'
    : false;

File mangaSource() {
  final file = File(mangaPath);
  if (!p.isAbsolute(mangaPath) ||
      p.extension(mangaPath).toLowerCase() != '.cbz' ||
      !file.existsSync()) {
    throw ArgumentError('Choose an existing, multi-page CBZ.');
  }
  return file;
}
