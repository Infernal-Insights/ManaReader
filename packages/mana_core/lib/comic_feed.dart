import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import 'formats.dart';

class ComicFeed {
  const ComicFeed({required this.title, required this.entries, this.next});
  final Uri? next;

  final String title;
  final List<ComicEntry> entries;
}

class ComicEntry {
  const ComicEntry({
    required this.id,
    required this.title,
    this.link,
    this.enclosure,
    this.images = const [],
    this.note,
    this.catalog,
    this.suffix,
  });

  final String id, title;
  final Uri? link, enclosure;
  final Uri? catalog;
  final String? suffix;
  final List<Uri> images;
  final String? note;
}

/// The downloader must check resolved addresses too, including on redirects.
bool isPublicFeedAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 16) {
    // Only global unicast. Exclude transition and documentation prefixes.
    return bytes.first & 0xe0 == 0x20 &&
        !(bytes[0] == 0x20 && bytes[1] == 2) &&
        !(bytes[0] == 0x20 &&
            bytes[1] == 1 &&
            (bytes[2] <= 1 || (bytes[2] == 0x0d && bytes[3] == 0xb8))) &&
        !(bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] < 0x10);
  }
  return switch ((bytes[0], bytes[1], bytes[2])) {
    (0 || 10 || 127 || >= 224, _, _) ||
    (100, >= 64 && <= 127, _) ||
    (169, 254, _) ||
    (172, >= 16 && <= 31, _) ||
    (192, 0, 0 || 2) ||
    (192, 88, 99) ||
    (192, 168, _) ||
    (198, 18 || 19, _) ||
    (198, 51, 100) ||
    (203, 0, 113) => false,
    _ => true,
  };
}

final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

bool isPublicFeedUri(Uri uri) {
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.toString().length > 4096) {
    return false;
  }
  final host = uri.host;
  if (host.isEmpty || host.length > 253 || host.contains('%')) return false;
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return isPublicFeedAddress(literal);
  final labels = host.split('.');
  return labels.length > 1 &&
      labels.every(_hostLabel.hasMatch) &&
      RegExp(r'^[a-z]').hasMatch(labels.last) &&
      !const {
        'local',
        'localhost',
        'lan',
        'internal',
        'home',
        'arpa',
      }.contains(labels.last);
}

Uri? _resolve(Uri base, String? path) {
  if (path == null || path.trim().isEmpty || path.length > 4096) return null;
  try {
    final url = base.resolve(path.trim());
    if (!isPublicFeedUri(url) ||
        url.pathSegments.any((part) => part.contains('\u0000'))) {
      return null;
    }
    return url;
  } on FormatException {
    return null;
  }
}

Uri _base(XmlElement node, Uri parent) =>
    _resolve(parent, node.getAttribute('xml:base')) ?? parent;

String? _text(XmlElement node, String name) =>
    node.getElement(name, namespaceUri: '*')?.innerText.trim();

String? _label(String? value) {
  final text = value?.trim().replaceAll(RegExp(r'\s+'), ' ');
  return text == null || text.isEmpty ? null : text;
}

XmlElement _root(String xml) {
  if (xml.length > 2 << 20) throw const FormatException('Feed exceeds 2 MiB.');
  var depth = 0, count = 0;
  try {
    final events = parseEvents(
      xml.trim(),
      validateNesting: true,
      validateDocument: true,
    );
    final checked = events.map((event) {
      if (event is XmlDoctypeEvent) {
        throw const FormatException(
          'Feeds with document types are unsupported.',
        );
      }
      if (event is XmlStartElementEvent && !event.isSelfClosing) depth++;
      if (event is XmlEndElementEvent) depth--;
      if (depth > 64 || ++count > 50000) {
        throw const FormatException('Feed contains too much markup.');
      }
      return event;
    });
    return XmlDocument(
      const XmlNodeDecoder().convert(checked.toList(growable: false)),
    ).rootElement;
  } on XmlException {
    throw const FormatException('Could not read the feed XML.');
  } on StateError {
    throw const FormatException('Empty feed.');
  }
}

ComicFeed parseComicFeed(String xml, Uri source) {
  if (!isPublicFeedUri(source)) {
    throw const FormatException('Use a public HTTPS feed address.');
  }
  final root = _root(xml);
  final atom = root.name.local == 'feed';
  final channel = atom ? root : root.getElement('channel', namespaceUri: '*');
  if (channel == null || (!atom && root.name.local != 'rss')) {
    throw const FormatException('Expected an RSS or Atom feed.');
  }
  final base = _base(channel, atom ? source : _base(root, source));
  final entries = <String, ComicEntry>{};
  for (final item
      in channel
          .findElements(atom ? 'entry' : 'item', namespaceUri: '*')
          .take(200)) {
    final entry = _entry(item, _base(item, base), atom);
    if (entry != null) entries.putIfAbsent(entry.id, () => entry);
  }
  return ComicFeed(
    next: atom
        ? channel
              .findElements('link', namespaceUri: '*')
              .where((e) => e.getAttribute('rel') == 'next')
              .map(
                (e) => _resolve(_base(e, base), e.getAttribute('href') ?? ''),
              )
              .whereType<Uri>()
              .firstOrNull
        : null,
    title: _label(_text(channel, 'title')) ?? source.host,
    entries: List.unmodifiable(entries.values),
  );
}

bool _tiny(String? dimension) {
  if (dimension == null) return false;
  final value = double.tryParse(dimension.replaceFirst(RegExp(r'px$'), ''));
  return value != null && value <= 2;
}

final _decoration = RegExp(
  r'(^|[\W_])(avatar|emoji|pixel|spacer|thumbnail|tracker|tracking|wp-smiley)([\W_]|$)',
  caseSensitive: false,
);

ComicEntry? _entry(XmlElement item, Uri base, bool atom) {
  final identifier = item.getElement(atom ? 'id' : 'guid', namespaceUri: '*');
  final guid = identifier?.innerText.trim() ?? '';
  Uri? link, enclosure, catalog;
  String? suffix;
  final pages = <Uri>{};
  String? note;
  void addPage(Uri url) {
    pages.add(url.removeFragment());
    if (pages.length > 100) {
      throw const FormatException('A feed post exceeds 100 images.');
    }
  }

  // Prefer files deliberately attached to the post over preview artwork.
  for (final node in item.descendantElements) {
    final tag = node.name.local;
    final rel = node.getAttribute('rel');
    final type = node
        .getAttribute('type')
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (atom &&
        tag == 'link' &&
        type == 'application/atom+xml' &&
        node.parent == item &&
        (rel == null || rel == 'subsection' || rel == 'collection')) {
      catalog ??= _resolve(_base(node, base), node.getAttribute('href') ?? '');
      continue;
    }
    if (atom &&
        tag == 'link' &&
        node.parent == item &&
        (rel == 'http://opds-spec.org/acquisition' ||
            rel == 'http://opds-spec.org/acquisition/open-access')) {
      final url = _resolve(_base(node, base), node.getAttribute('href') ?? '');
      if (url != null && enclosure == null) {
        final file = url.pathSegments.lastOrNull ?? '';
        final ext = supported(file)
            ? file.substring(file.lastIndexOf('.')).toLowerCase()
            : const {
                'application/epub+zip': '.epub',
                'application/pdf': '.pdf',
                'application/vnd.comicbook+zip': '.cbz',
                'application/x-cbz': '.cbz',
                'text/plain': '.txt',
                'application/x-mobipocket-ebook': '.mobi',
              }[type];
        if (ext != null) {
          enclosure = url.removeFragment();
          suffix = ext;
        }
      }
      continue;
    }
    if (tag == 'link' &&
        node.parent == item &&
        (rel == null || rel == 'alternate')) {
      link ??= _resolve(
        _base(node, base),
        node.getAttribute('href') ?? node.innerText,
      );
      continue;
    }
    final attachment =
        tag == 'enclosure' || (tag == 'link' && rel == 'enclosure');
    if (!attachment && tag != 'content') continue;
    final url = _resolve(
      _base(node, base),
      node.getAttribute('url') ??
          node.getAttribute('href') ??
          node.getAttribute('src'),
    );
    if (url == null) continue;
    final name = url.pathSegments.lastOrNull ?? '';
    if (attachment && supported(name)) {
      enclosure ??= url.removeFragment();
    } else if ((isImage(name) ||
            node.getAttribute('medium') == 'image' ||
            (node.getAttribute('type') ?? '').startsWith('image/')) &&
        !_tiny(node.getAttribute('width')) &&
        !_tiny(node.getAttribute('height'))) {
      addPage(url);
    }
  }
  if (identifier?.getAttribute('isPermaLink') != 'false' &&
      guid.startsWith('https://')) {
    link ??= _resolve(base, guid);
  }

  // Read markup supplied by the feed itself. Never fetch a linked web page.
  if (enclosure == null && pages.isEmpty && catalog == null) {
    for (final tag
        in atom ? ['content', 'summary'] : ['encoded', 'description']) {
      final body = item.getElement(tag, namespaceUri: '*');
      if (body == null) continue;
      final markup = body.childElements.isEmpty
          ? body.innerText
          : body.innerXml;
      if ('<'.allMatches(markup).take(2049).length > 2048) {
        throw const FormatException('A feed post contains too much markup.');
      }
      final contentBase = _base(body, base);
      for (final image in html.parseFragment(markup).querySelectorAll('img')) {
        final attr = image.attributes;
        final src = attr['data-src'] ?? attr['data-original'] ?? attr['src'];
        final url = _resolve(contentBase, src);
        if (url == null ||
            _tiny(attr['width']) ||
            _tiny(attr['height']) ||
            attr.containsKey('hidden') ||
            _decoration.hasMatch(
              [attr['class'], url.pathSegments.lastOrNull].join(' '),
            )) {
          continue;
        }
        if (pages.isEmpty) note = _label(attr['title']) ?? _label(attr['alt']);
        addPage(url);
      }
      if (pages.isNotEmpty) break;
    }
  }
  if (link == null && enclosure == null && pages.isEmpty && catalog == null) {
    return null;
  }
  final title = _label(_text(item, 'title')) ?? 'Untitled comic';
  final id = guid.isNotEmpty
      ? guid
      : link?.toString() ??
            catalog?.toString() ??
            sha256
                .convert(utf8.encode([title, enclosure, ...pages].join('\n')))
                .toString();
  return ComicEntry(
    id: id,
    title: title,
    link: link,
    catalog: catalog,
    suffix: suffix,
    enclosure: enclosure,
    images: enclosure == null ? List.unmodifiable(pages) : const [],
    note: note,
  );
}
