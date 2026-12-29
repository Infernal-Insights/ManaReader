import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' show MoveFile;
import 'package:xml/xml.dart';

import 'catalog.dart';
import 'comic_feed.dart';
import 'document_reader.dart';
import 'formats.dart';
import 'mana_format.dart' show manaMaxPixels;
import 'storage.dart';

// The inline image collection is built into a new comic. Downloadable book
// enclosures stream directly to disk and have a separate storage budget.
const _maxInlineImages = 256 << 20;
const _timeout = Duration(seconds: 20);

/// Derive a plain filename without using paths supplied by the feed. The
/// bracketed ID distinguishes identically titled episodes in the same folder.
File feedFile(ComicEntry entry, Directory destination, String feedTitle) {
  final suffix = entry.enclosure == null
      ? '.cbz'
      : entry.suffix ??
            p.posix
                .extension(entry.enclosure!.pathSegments.lastOrNull ?? '')
                .toLowerCase();
  if (!bookExtensions.contains(suffix)) {
    throw const FormatException('Unsupported book enclosure.');
  }
  final hash = sha256
      .convert(utf8.encode(jsonEncode([feedTitle, entry.id])))
      .toString()
      .substring(0, 16);
  final label =
      (feedTitle == entry.title ? feedTitle : '$feedTitle - ${entry.title}')
          .replaceAll(
            RegExp(r'[\x00-\x1f<>:"/\\|?*\x7f\u202a-\u202e\u2066-\u2069]'),
            ' ',
          )
          .replaceAll(RegExp(r'\s+'), ' ')
          .replaceFirst(RegExp(r'^[. ]+'), '');
  final name = String.fromCharCodes(label.runes.take(80)).trim();
  return File(p.join(destination.path, '$name [$hash]$suffix'));
}

http.Client _publicClient() {
  final client = HttpClient()..connectionTimeout = _timeout;
  client.findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, _, _) async {
    // Connect to a checked address directly. InternetAddress.lookup keeps
    // the hostname for TLS verification without performing another lookup.
    final addresses = await InternetAddress.lookup(uri.host).timeout(_timeout);
    final address = addresses.where(isPublicFeedAddress).firstOrNull;
    if (address == null) {
      throw const FormatException('Feeds must use a public server.');
    }
    return SecureSocket.startConnect(address, uri.port);
  };
  return IOClient(client);
}

class FeedDownloader {
  FeedDownloader({http.Client? client}) : _client = client ?? _publicClient();
  final http.Client _client;
  final _active = <String, Future<File>>{};

  void close() => _client.close();

  // Recheck every redirect and return the effective URL for relative media.
  Future<Uri> _copy(
    Uri url,
    int limit,
    FutureOr<void> Function(List<int>) write, {
    Stopwatch? timer,
    bool enclosure = false,
  }) async {
    final tooLarge = FormatException(
      enclosure
          ? 'This book exceeds the space available for downloads.'
          : 'The feed or file exceeds the size limit.',
    );
    final elapsed = timer ?? (Stopwatch()..start());
    final savedPage =
        enclosure &&
        {'.html', '.htm'}.contains(p.url.extension(url.path).toLowerCase());
    for (var redirects = 0; redirects <= 4; redirects++) {
      if (!isPublicFeedUri(url)) {
        throw const FormatException('Use a public HTTPS feed or file.');
      }
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers['User-Agent'] = 'ManaServer/1.0';
      final response = await _client.send(request).timeout(_timeout);
      final length = response.contentLength;
      final status = response.statusCode;
      final type = response.headers['content-type']
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (status == 200 &&
          (type == 'text/html' || type == 'application/xhtml+xml') &&
          !savedPage) {
        response.stream.listen(null).cancel().ignore();
        throw const FormatException(
          'This address returned a web page instead of a feed or comic.',
        );
      }
      if (status != 200 || (length != null && length > limit)) {
        response.stream.listen(null).cancel().ignore();
        final location = response.headers['location'];
        if ({301, 302, 303, 307, 308}.contains(status) && location != null) {
          url = url.resolve(location);
          continue;
        }
        if (status != 200) {
          throw FormatException('Feed server returned HTTP $status.');
        }
        throw tooLarge;
      }
      var received = 0;
      await for (final bytes in response.stream.timeout(_timeout)) {
        received += bytes.length;
        if (received > limit) throw tooLarge;
        // A large, active book download can legitimately take much longer
        // than four minutes. Keep the per-chunk inactivity timeout above.
        if (!enclosure && elapsed.elapsed > const Duration(minutes: 4)) {
          throw const FormatException(
            'The download timed out. Try again later.',
          );
        }
        await write(bytes);
      }
      if (received == 0 ||
          (length != null &&
              received != length &&
              !response.headers.containsKey('content-encoding'))) {
        throw const FormatException('The download was incomplete.');
      }
      return url;
    }
    throw const FormatException('Too many redirects.');
  }

  Future<ComicFeed> load(Uri source) async {
    final data = BytesBuilder(copy: false);
    final base = await _copy(source, 2 << 20, data.add);
    return parseComicFeed(utf8.decode(data.takeBytes()), base);
  }

  Future<File> download(
    ComicEntry entry,
    Directory destination,
    String feedTitle,
  ) {
    final output = feedFile(entry, destination, feedTitle);
    final name = p.basename(output.path);
    final suffix = name.substring(name.lastIndexOf('['));
    final key = p.join(destination.path, suffix);
    return _active.putIfAbsent(
      key,
      () => _save(entry, output, feedTitle, suffix).whenComplete(() {
        _active.remove(key);
      }),
    );
  }

  Future<File> _save(
    ComicEntry entry,
    File output,
    String feedTitle,
    String suffix,
  ) async {
    if (entry.enclosure == null && entry.images.isEmpty) {
      throw const FormatException(
        'This post only links to the creator’s website.',
      );
    }
    final type = await FileSystemEntity.type(output.path, followLinks: false);
    if (type == FileSystemEntityType.file && await output.length() > 0) {
      return output;
    }
    if (type != FileSystemEntityType.notFound) {
      throw const FormatException('Another file is using this name.');
    }
    await output.parent.create(recursive: true);
    // A publisher can rename a post while keeping its GUID. Check the stable
    // suffix only on demand, never while rendering every row in the feed.
    await for (final other in output.parent.list(followLinks: false)) {
      if (other is File &&
          other.path.endsWith(suffix) &&
          await other.length() > 0) {
        return other;
      }
    }
    final stage = await output.parent.createTemp('.mana-rss-');
    // The folder can be scanned while the download is still in progress.
    final part = File(p.join(stage.path, 'download.part'));
    try {
      if (entry.enclosure case final enclosure?) {
        final capacity = await downloadCapacity(output.parent);
        final writer = await part.open(mode: FileMode.write);
        try {
          await _copy(enclosure, capacity ?? (8 << 30), (chunk) async {
            await writer.writeFrom(chunk);
          }, enclosure: true);
        } finally {
          await writer.close();
        }
        await _inspectEnclosure(part.path, p.extension(output.path));
      } else {
        await _makeComic(entry, feedTitle, part);
      }
      await publishDownload(part, output);
      return output;
    } finally {
      if (await part.exists()) await part.delete();
      await stage.delete();
    }
  }

  Future<void> _makeComic(ComicEntry entry, String feedTitle, File part) async {
    if (entry.images.length > 100) {
      throw const FormatException('A comic post may contain up to 100 images.');
    }
    final zip = ZipFileEncoder()..create(part.path);
    try {
      final xml = XmlBuilder();
      xml.element(
        'ComicInfo',
        nest: () {
          xml.element('Series', nest: feedTitle);
          xml.element('Title', nest: entry.title);
          if (entry.link case final link?) {
            xml.element('Web', nest: link.toString());
          }
          if (entry.note case final note?) xml.element('Notes', nest: note);
        },
      );
      zip.addArchiveFile(
        ArchiveFile.string('ComicInfo.xml', xml.buildDocument().toXmlString()),
      );
      var remaining = _maxInlineImages;
      final timer = Stopwatch()..start();
      for (final (index, url) in entry.images.indexed) {
        final image = BytesBuilder(copy: false);
        await _copy(url, min(maxPage, remaining), image.add, timer: timer);
        final bytes = image.takeBytes();
        remaining -= bytes.length;
        final ext = await _imageType(bytes);
        final name = (index + 1).toString().padLeft(4, '0');
        zip.addArchiveFile(
          ArchiveFile.noCompress('$name.$ext', bytes.length, bytes),
        );
      }
    } finally {
      await zip.close();
    }
  }
}

Future<String> _imageType(Uint8List data) async {
  final type = switch (data) {
    [0x89, 80, 78, 71, 13, 10, 26, 10, ...] => 'png',
    [0xff, 0xd8, 0xff, ...] => 'jpg',
    [71, 73, 70, 56, 55 || 57, 97, ...] => 'gif',
    [82, 73, 70, 70, _, _, _, _, 87, 69, 66, 80, ...] => 'webp',
    [66, 77, ...] => 'bmp',
    _ => throw const FormatException(
      'The feed did not provide a supported image.',
    ),
  };
  final buffer = await ui.ImmutableBuffer.fromUint8List(data);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > manaMaxPixels) {
        throw const FormatException('This image is too large to read safely.');
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: 1,
        targetHeight: 1,
      );
      try {
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
  return type;
}

// Isolate closures must never capture the download's open file or HTTP client.
Future<void> _inspectEnclosure(String path, String ext) =>
    Isolate.run(() => _validateBook(path, ext));

Future<void> _validateBook(String path, String ext) async {
  if (ext == '.pdf') {
    final file = File(path).openSync();
    try {
      if (ascii.decode(file.readSync(5), allowInvalid: true) != '%PDF-') {
        throw const FormatException('The enclosure is not a PDF.');
      }
      file.setPositionSync(max(0, file.lengthSync() - 2048));
      if (!latin1.decode(file.readSync(2048)).contains('%%EOF')) {
        throw const FormatException('The PDF is incomplete.');
      }
    } finally {
      file.closeSync();
    }
  } else if (ext == '.txt' || ext == '.epub') {
    publication(path, ext == '.txt');
  } else if (djvuExtensions.contains(ext)) {
    djvuPage(path, 0);
  } else if (documentExtensions.contains(ext)) {
    await readDocument(path, ext);
  } else if (otherArchives.contains(ext)) {
    await archivePages(path);
  } else {
    scanComic(path);
  }
}

// Publish on the same volume only after validation succeeds. MoveFile refuses
// to replace a conflicting destination created while we were downloading.
Future<void> publishDownload(File part, File output) async {
  if (Platform.isWindows) {
    final moved = using(
      (arena) => MoveFile(
        part.path.toNativeUtf16(allocator: arena),
        output.path.toNativeUtf16(allocator: arena),
      ),
    );
    if (moved == 0) {
      throw const FormatException(
        'Could not save this book. Check the download folder.',
      );
    }
    return;
  }
  await output.create(exclusive: true);
  try {
    await part.rename(output.path);
  } catch (_) {
    await output.delete();
    rethrow;
  }
}
