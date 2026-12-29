import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:collection/collection.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:koni_archive/io.dart' as ka;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';
import 'package:archive/archive_io.dart';

const otherArchives = {'.rar', '.cbr', '.7z', '.cb7', '.cbt', '.tar'};
// Shared by Reader, the folder pickers, Wi-Fi uploads and Mana Server sources.
const documentExtensions = {
  '.mobi',
  '.azw',
  '.azw3',
  '.prc',
  '.fb2',
  '.djvu',
  '.djv',
  '.docx',
  '.odt',
  '.rtf',
  '.md',
  '.markdown',
  '.html',
  '.htm',
  '.mht',
  '.mhtml',
  '.chm',
  '.umd',
};
const bookExtensions = {
  '.pdf',
  '.cbz',
  '.zip',
  '.epub',
  '.txt',
  ...documentExtensions,
  ...otherArchives,
};
const images = {'.png', '.jpg', '.jpeg', '.webp', '.bmp', '.gif'};
const maxPage = 64 << 20;
// ZIP comics and CBZ files have the same layout. Keep the original name
// for display and transfers. Search and archive processing use a shared type.
String formatLabel(String name) {
  final ext = p.extension(name).toUpperCase();
  return ext == '.ZIP' ? 'CBZ' : ext.replaceFirst('.', '');
}

bool hiddenEntry(String name) => name
    .replaceAll('\\', '/')
    .split('/')
    .any((part) => part == '__MACOSX' || (part.startsWith('.') && part != '.'));

bool isImage(String name) =>
    images.contains(p.extension(name).toLowerCase()) && !hiddenEntry(name);
bool supported(String name) =>
    bookExtensions.contains(p.extension(name).toLowerCase());

Future<List<String>> archivePages(String path) async {
  final archive = await ka.openArchiveFile(path);
  try {
    final pages = [
      for (final entry in archive.files)
        if (isImage(entry.path)) entry.path,
    ]..sort((a, b) => compareNatural(a.toLowerCase(), b.toLowerCase()));
    if (pages.isEmpty) {
      throw const FormatException('No image pages');
    }
    return pages;
  } finally {
    await archive.close();
  }
}

Future<Uint8List> archivePage(String path, String name) async {
  final archive = await ka.openArchiveFile(path);
  try {
    return await archive.readBytes(archive.entry(name)!, maxSize: maxPage);
  } finally {
    await archive.close();
  }
}

typedef Publication = ({List<String> pages, String? title, bool rtl});
const textPrefix = '\u0000text:';
void appendText(List<String> pages, String text) {
  // Some documents arrive as one long section. Use a cursor instead of
  // copying the unread portion of the book after every page.
  final value = text.trim();
  final space = RegExp(r'\s');
  final gap = RegExp(r'\s+');
  var start = 0;
  while (start < value.length) {
    var end = value.length;
    if (end - start > 1300) {
      final cut = value.substring(start, start + 1301).lastIndexOf(space);
      end = start + (cut < 650 ? 1300 : cut);
      if (value.codeUnitAt(end - 1) >= 0xd800 &&
          value.codeUnitAt(end - 1) <= 0xdbff) {
        end--;
      }
    }
    pages.add('$textPrefix${value.substring(start, end).trimRight()}');
    start = gap.matchAsPrefix(value, end)?.end ?? end;
  }
}

Publication publication(String path, bool plain) {
  final pages = <String>[];
  if (plain) {
    final f = File(path);
    if (f.lengthSync() > 16 << 20) {
      throw const FormatException('Text file exceeds 16 MiB');
    }
    appendText(pages, f.readAsStringSync());
    if (pages.isEmpty) {
      throw const FormatException('Empty text file');
    }
    return (pages: pages, title: null, rtl: false);
  }
  final source = InputFileStream(path);
  try {
    final directory = ZipDirectory()..read(source);
    final files = {
      for (final entry in directory.fileHeaders) entry.filename: entry,
    };
    var remaining = 32 << 20;
    String read(String name) {
      final entry = files[name];
      if (entry == null) {
        throw const FormatException('Missing EPUB resource');
      }
      if (entry.uncompressedSize > remaining) {
        throw const FormatException('EPUB text exceeds 32 MiB');
      }
      remaining -= entry.uncompressedSize;
      return utf8.decode(
        entry.file!.getStream().toUint8List(),
        allowMalformed: true,
      );
    }

    String resolve(String parent, String ref) => p.posix.normalize(
      p.posix.join(
        p.posix.dirname(parent),
        Uri.decodeFull(ref.split('#').first),
      ),
    );
    final container = XmlDocument.parse(read('META-INF/container.xml'));
    final opf = container.descendants
        .whereType<XmlElement>()
        .firstWhere((e) => e.name.local == 'rootfile')
        .getAttribute('full-path')!;
    final doc = XmlDocument.parse(read(opf));
    Iterable<XmlElement> tags(String key) => doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == key);
    final manifest = {
      for (final item in tags('item'))
        item.getAttribute('id'): resolve(opf, item.getAttribute('href')!),
    };
    for (final ref in tags('itemref')) {
      final name = manifest[ref.getAttribute('idref')];
      if (name == null) {
        throw const FormatException('Broken EPUB reading order');
      }
      if (isImage(name)) {
        pages.add(name);
        continue;
      }
      final body = html.parse(read(name)).body;
      if (body == null) {
        continue;
      }
      final text = StringBuffer();
      void flush() {
        appendText(pages, text.toString());
        text.clear();
      }

      void visit(dom.Node n) {
        if (n is dom.Text) {
          text.write(n.data.replaceAll(RegExp(r'\s+'), ' '));
          return;
        }
        if (n is! dom.Element) {
          return;
        }
        final tag = n.localName;
        if (['style', 'script', 'noscript', 'iframe'].contains(tag)) {
          return;
        }
        if (tag == 'img' || tag == 'image') {
          final src =
              n.attributes['src'] ??
              n.attributes['href'] ??
              n.attributes['xlink:href'] ??
              n.attributes.entries
                  .firstWhereOrNull((e) => e.key.toString().endsWith(':href'))
                  ?.value;
          if (src != null && !src.startsWith('data:')) {
            final key = resolve(name, src);
            if (isImage(key) && files.containsKey(key)) {
              flush();
              pages.add(key);
            }
          }
          return;
        }
        for (final child in n.nodes) {
          visit(child);
        }
        if ([
          'br',
          'p',
          'li',
          'div',
          'h1',
          'h2',
          'h3',
          'section',
          'blockquote',
        ].contains(tag)) {
          text.writeln();
        }
      }

      visit(body);
      flush();
    }
    if (pages.isEmpty) {
      throw const FormatException('No readable EPUB pages');
    }
    return (
      pages: pages,
      title: tags('title').firstOrNull?.innerText.trim(),
      rtl:
          tags(
            'spine',
          ).firstOrNull?.getAttribute('page-progression-direction') ==
          'rtl',
    );
  } finally {
    source.closeSync();
  }
}

Future<File> packFolder(Directory dir, Directory stage) async {
  final files =
      dir
          .listSync(followLinks: false)
          .whereType<File>()
          .where((f) => isImage(p.basename(f.path)))
          .toList()
        ..sort((a, b) => compareNatural(a.path, b.path));
  return packImages(files, stage);
}

Future<File> packImages(List<File> files, Directory stage) async {
  if (files.isEmpty) {
    throw const FormatException('Choose a folder containing images directly.');
  }
  final zip = File(p.join(stage.path, 'images.cbz'));
  final encoder = ZipFileEncoder()..create(zip.path);
  try {
    for (final (index, file) in files.indexed) {
      await encoder.addFile(file, '$index${p.extension(file.path)}', 0);
    }
  } finally {
    await encoder.close();
  }
  return zip;
}
