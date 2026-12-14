import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:path/path.dart' as p;

void main() {
  const folder = String.fromEnvironment('EBOOKS');
  if (folder.isEmpty) {
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'real EPUB reading order and image folders',
    () async {
      final root = Directory.systemTemp.createTempSync('mana-formats-');
      final files = Directory(folder)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .toList();
      final epub = files
          .where((f) => p.extension(f.path).toLowerCase() == '.epub')
          .toList();
      final folders = files
          .where((f) => isImage(f.path))
          .map((f) => f.parent.path)
          .toSet();
      var errors = 0, hasText = 0, hasImages = 0;
      try {
        for (final (i, f) in epub.indexed) {
          try {
            final pub = publication(f.path, false);
            if (pub.pages.any((s) => s.startsWith(textPrefix))) {
              hasText++;
            }
            if (pub.pages.any((s) => !s.startsWith(textPrefix))) {
              hasImages++;
            }
            if (i % 24 == 0) {
              final b = (await Shelf(
                root,
              ).add(p.basename(f.path), f.openRead()))!;
              for (final j in {0, b.count ~/ 2, b.count - 1}) {
                final image = await b.page(j, 600);
                image.dispose();
              }
            }
          } catch (e) {
            errors++;
            stdout.writeln('EPUB $i ${e.runtimeType} $e');
          }
        }
        stdout.writeln(
          '${epub.length} EPUBs, $hasText with text, $hasImages with images, $errors failures',
        );
        final zip = await packFolder(Directory(folders.first), root);
        final b = (await Shelf(root).add('Folder.cbz', zip.openRead()))!;
        stdout.writeln(
          '${folders.length} folders, sample contains ${b.count} pages',
        );
        expect(errors, 0);
      } finally {
        await Shelf(
          root,
        ).retrySharingViolation(() => root.delete(recursive: true));
      }
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
