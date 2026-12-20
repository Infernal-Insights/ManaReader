import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:unseal/unseal.dart' as u;

import 'formats.dart';

part 'saved_web.dart';
part 'umd.dart';

const documentImagePrefix = '\u0000image:';
const djvuExtensions = {'.djvu', '.djv'};
typedef DocumentContent = ({Publication book, List<Uint8List> images});

// These formats expand into a reading model in memory. Their limit does not
// apply to the streaming comic and PDF paths. Always call from an isolate.
Uint8List _input(String path, int limit) {
  final file = File(path).openSync();
  try {
    final size = file.lengthSync();
    if (size == 0 || size > limit) {
      throw FormatException(
        'Use a nonempty document up to ${limit >> 20} MiB.',
      );
    }
    final data = file.readSync(size);
    if (data.length != size) {
      throw const FormatException('Incomplete document.');
    }
    return data;
  } finally {
    file.closeSync();
  }
}

Future<DocumentContent> readDocument(String path, String extension) async {
  final bytes = _input(path, switch (extension) {
    '.html' || '.htm' || '.md' || '.markdown' => 16 << 20,
    '.mhtml' || '.mht' || '.umd' => 32 << 20,
    _ => 64 << 20,
  });
  try {
    if (extension == '.umd') return _readUmd(bytes);
    if (extension == '.mht' || extension == '.mhtml') {
      return await _readWebArchive(bytes);
    }
    // Use only the selected document. Never follow a file path, a link,
    // an external stylesheet, or an adjacent metadata file.
    final book = switch (extension) {
      '.mobi' || '.azw' || '.azw3' || '.prc' =>
        bytes.length >= 68 && String.fromCharCodes(bytes, 60, 68) == 'TEXtREAd'
            ? u.parsePalmdocBook(bytes)
            : u.parseMobiBook(bytes),
      '.fb2' => u.parseFb2Book(bytes),
      '.docx' => u.parseDocxBook(bytes),
      '.odt' => u.parseOdtBook(bytes),
      '.rtf' => u.parseRtfBook(bytes),
      '.chm' => u.parseChmBook(bytes),
      '.md' || '.markdown' => u.parseMarkdownBook(bytes),
      '.html' || '.htm' => u.parseHtmlBook(bytes),
      _ => throw const FormatException('Unknown document format.'),
    };
    final sections = {for (final e in book.files.html) e.path: e.content};
    final resources = {for (final e in book.files.images) e.path: e.content};
    final out = _Pages();
    for (final chapter in book.readingOrder) {
      final content = sections[chapter.name];
      if (content != null) {
        out.addHtml(content, (src) {
          final key = Uri.decodeFull(src.split('#').first);
          return resources[p.posix.normalize(
                p.posix.join(p.posix.dirname(chapter.name), key),
              )] ??
              resources[key];
        });
      }
    }
    return out.finish(
      book.metadata.title,
      rtl: u.isRtlLanguage(book.metadata.languages.firstOrNull),
    );
  } on u.DrmProtectedException {
    throw const FormatException('Protected book. Choose a DRM-free copy.');
  } on FormatException {
    rethrow;
  } on Exception {
    throw FormatException('Unreadable or unsupported $extension document.');
  } on RangeError {
    throw FormatException('Incomplete $extension document.');
  }
}

class _Pages {
  final _pages = <String>[];
  final _images = <Uint8List>[];
  final _indexes = <Uint8List, int>{};
  int _remaining = 16 << 20;
  int _bytes = 64 << 20;
  bool _rtl = false;

  void text(String value) {
    _remaining -= value.length;
    if (_remaining < 0 || _pages.length > 30000) {
      throw const FormatException('Document has too much text.');
    }
    appendText(_pages, value);
  }

  bool image(Uint8List? data) {
    if (data == null ||
        data.isEmpty ||
        data.length > 16 << 20 ||
        u.sniffImageType(data) == null) {
      return false;
    }
    if (_pages.length > 30000) throw const FormatException('Too many pages.');
    final index = _indexes.putIfAbsent(data, () {
      _bytes -= data.length;
      if (_bytes < 0) throw const FormatException('Too many embedded images.');
      _images.add(data);
      return _images.length - 1;
    });
    _pages.add('$documentImagePrefix$index');
    return true;
  }

  void addHtml(String source, Uint8List? Function(String) lookup) {
    final document = html.parse(source);
    final body = document.body;
    if (body == null) return;
    if (_pages.isEmpty) {
      _rtl =
          (body.attributes['dir'] ??
              document.documentElement?.attributes['dir']) ==
          'rtl';
    }
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      text(buffer.toString());
      buffer.clear();
    }

    // Only emit inert text and embedded raster pages. No WebView or scripts.
    void visit(dom.Node node, int depth) {
      if (depth > 160) throw const FormatException('Markup too deeply nested.');
      if (node is dom.Text) {
        buffer.write(node.data.replaceAll(RegExp(r'\s+'), ' '));
        return;
      }
      if (node is! dom.Element) return;
      final tag = node.localName;
      if (node.attributes.containsKey('hidden') ||
          const {
            'style',
            'script',
            'noscript',
            'iframe',
            'object',
            'embed',
            'template',
          }.contains(tag)) {
        return;
      }
      if (tag == 'img' || tag == 'image') {
        final src =
            node.attributes['src'] ??
            node.attributes['href'] ??
            node.attributes['xlink:href'] ??
            '';
        Uint8List? data;
        try {
          if (src.startsWith('data:image/') && src.length <= 22 << 20) {
            data = UriData.parse(src).contentAsBytes();
          } else if (src.isNotEmpty) {
            data = lookup(src);
          }
        } on FormatException {
          // One malformed image must not discard the rest of the document.
        }
        if (data != null) flush();
        if (!image(data)) buffer.write(node.attributes['alt'] ?? '');
        return;
      }
      if (tag == 'pre') {
        buffer.writeln(node.text);
        return;
      }
      if (tag == 'li') buffer.write('• ');
      for (final child in node.nodes) {
        visit(child, depth + 1);
      }
      if (tag == 'td' || tag == 'th') buffer.write('  ');
      if (const {
        'br',
        'p',
        'li',
        'div',
        'tr',
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'section',
        'blockquote',
      }.contains(tag)) {
        buffer.writeln();
      }
    }

    visit(body, 0);
    flush();
  }

  DocumentContent finish(String? title, {bool rtl = false}) {
    if (_pages.isEmpty) {
      throw const FormatException('No readable document pages.');
    }
    final label = title?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return (
      book: (
        pages: _pages,
        title: label != null && label.length <= 512 ? label : null,
        rtl: rtl || _rtl,
      ),
      images: _images,
    );
  }
}

// Unseal 1.3 decodes every page of a bundle at once. Validate the untouched
// container first. In the disposable in-memory copy, expose non-selected page
// FORM chunks as resources so DIRM offsets and shared dictionaries still work.
// No writes to the book. Only the requested scan is rasterized.
({int count, Uint8List? image, int rotation}) djvuPage(
  String path, [
  int? index,
]) {
  final bytes = _input(path, 64 << 20);
  try {
    u.readDjvuMetadata(bytes);
    final data = ByteData.sublistView(bytes);
    final pages = <int>[];
    if (data.getUint32(12) == 0x444a5655) {
      // DJVU
      pages.add(4);
    } else {
      // The validated DIRM is the first child of FORM:DJVM.
      final count = data.getUint16(25);
      for (var i = 0; i < count; ++i) {
        final offset = data.getUint32(27 + 4 * i);
        if (data.getUint32(offset + 8) == 0x444a5655) {
          pages.add(offset);
        }
      }
    }
    if (index == null) return (count: pages.length, image: null, rotation: 0);
    final offset = pages[index];
    final w = data.getUint16(offset + 20), h = data.getUint16(offset + 22);
    if (w * h > 20000000) {
      throw const FormatException('DjVu page exceeds 20 megapixels.');
    }
    for (final other in pages) {
      if (other != offset) bytes[other + 11] = 0x49; // DJVI
    }
    final page = u.parseDjvuBook(bytes).pages.single;
    return (
      count: pages.length,
      image: page.image.content,
      rotation: page.rotation,
    );
  } on u.DjvuUnsupportedCodecException {
    throw const FormatException(
      'Choose a single or bundled DjVu file with supported image layers.',
    );
  } on u.UnsealException {
    throw const FormatException('Incomplete or unreadable DjVu document.');
  }
}
