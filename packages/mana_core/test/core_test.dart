import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:mana_core/mana_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-core-');
  });

  tearDown(() => root.delete(recursive: true));

  test('discovery skips library, empty files and partial downloads', () async {
    final shelf = root.createTempSync('shelf');
    final nested = root.createTempSync('source');
    final path = p.join(nested.path, '[Team] Moon_v02_c003.5.ZIP');
    File(path).writeAsStringSync('unparsed');
    File(p.join(root.path, 'zero.cbz')).createSync();
    File(p.join(root.path, 'partial.cbz.!qB')).writeAsStringSync('x');
    File(p.join(shelf.path, 'copy.txt')).writeAsStringSync('x');
    final offline = p.join(root.path, 'offline');
    final result = await Isolate.run(
      () => discover([root.path, offline], exclude: shelf.path),
    );

    expect(result.skipped, [offline]);
    final book = result.files.single;
    expect(book.origin, root.path);
    expect(book.path, path);
    expect(book.guess, (series: 'Moon', issue: 'Vol. 2 · Ch. 3.5'));
    expect(book.stamp, '${book.modified}/8/$path');
    expect(formatLabel(book.filename), 'CBZ');
    expect(File(path).readAsStringSync(), 'unparsed');
  });

  test('Windows review keys retain the original drive and path', () {
    const path = r'E:\Comics\New Books\Moon 02.cbz';
    final book = DesktopFile(path, 123, 456, r'E:\Comics');
    expect(book.stamp, '456/123/$path');
    if (Platform.isWindows) {
      expect(book.filename, 'Moon 02.cbz');
      expect(book.guess, (series: 'Moon', issue: '#2'));
    }
  });

  test('ZIP inspection preserves natural order and ComicInfo labels', () {
    final info = utf8.encode(
      '<ComicInfo><Series>Moon</Series><Number>12</Number></ComicInfo>',
    );
    final zip = Archive()
      ..addFile(ArchiveFile.bytes('10.jpg', utf8.encode('ten')))
      ..addFile(ArchiveFile.bytes('2.jpg', utf8.encode('two')))
      ..addFile(ArchiveFile.bytes('__MACOSX/._2.jpg', utf8.encode('x')))
      ..addFile(ArchiveFile.bytes('ComicInfo.xml', info));
    final path = p.join(root.path, 'Wrong 4.cbz');
    File(path).writeAsBytesSync(ZipEncoder().encode(zip));

    final result = scanComic(path);
    expect(result.scan.pages, ['2.jpg', '10.jpg']);
    expect(result.manifest, isNull);
    final labels = identify(path, result.scan.metadata);
    expect(labels, (series: 'Moon', issue: '#12'));
    expect(extract(path, result.scan.pages.first), utf8.encode('two'));
  });
}
