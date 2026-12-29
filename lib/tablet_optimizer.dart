import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' show MoveFile;
import 'package:xml/xml.dart';

import 'catalog.dart';
import 'formats.dart';
import 'mana_format.dart';

class TabletCancelled implements Exception {
  const TabletCancelled();
}

typedef TabletPreview = ({
  Uint8List original,
  Uint8List optimized,
  int pages,
  int pageIndex,
  int originalBytes,
  int outputBytes,
  int estimatedBytes,
});

typedef TabletResult = ({
  int pages,
  int converted,
  int originalBytes,
  int outputBytes,
});

typedef TabletBook = ({
  String filename,
  int originalBytes,
  int? coverIndex,
  String? separateCover,
  Uint8List? comicInfo,
  ManaManifest? manifest,
  String editionId,
});

typedef TabletPage = ({
  String name,
  String originalName,
  String mime,
  int width,
  int height,
  int originalBytes,
  int outputBytes,
  bool converted,
});

typedef TabletEntries =
    Map<String, List<int>> Function(
      TabletBook source,
      List<TabletPage> outputPages,
    );

/// Samples one page, with the same eligibility and byte-size rules as export.
/// Only the packed bytes of pages of the same type are extrapolated.
Future<TabletPreview> previewForTablet(
  File source, {
  int? maxWidth,
  int quality = 90,
  bool lossless = false,
  int? coverIndex,
  int? pageIndex,
  bool Function()? cancelled,
}) async {
  final job = _Job(
    source.absolute.path,
    maxWidth,
    quality,
    coverIndex,
    lossless,
  );
  final port = _controller(cancelled: cancelled);
  try {
    return await job.preview(port.sendPort, pageIndex);
  } finally {
    port.close();
  }
}

/// Writes a new CBZ next to a private staging folder. An existing destination
/// is never replaced, even if it appears while the book is being encoded.
Future<TabletResult> optimizeForTablet(
  File source,
  File destination, {
  int? maxWidth,
  int quality = 90,
  bool lossless = false,
  int? coverIndex,
  bool keepSeparateCover = false,
  TabletEntries? extraEntries,
  void Function(int done, int total)? progress,
  bool Function()? cancelled,
}) async {
  final job = _Job(
    source.absolute.path,
    maxWidth,
    quality,
    coverIndex,
    lossless,
  );
  final path = destination.absolute.path;
  if (p.extension(path).toLowerCase() != '.cbz') {
    throw const FormatException('Choose a new file ending in .cbz.');
  }
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const FormatException('That file already exists. Choose a new name.');
  }
  final port = _controller(
    cancelled: cancelled,
    progress: progress,
    extraEntries: extraEntries,
  );
  try {
    return await job.export(
      port.sendPort,
      path,
      keepSeparateCover && extraEntries != null,
      extraEntries != null,
    );
  } finally {
    port.close();
  }
}

typedef _Size = ({int width, int height, bool animated});

// At most 48 MiB per full RGBA buffer. Both images have already passed
// _inspect at matching dimensions before either is decoded at full size.
const _verificationPixels = 12 * 1024 * 1024;

Future<TransferableTypedData?> _rgba(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    if (codec.frameCount != 1) return null;
    final frame = await codec.getNextFrame();
    try {
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return pixels == null ? null : TransferableTypedData.fromList([pixels]);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

// Run the byte comparison off the UI isolate. A premultiplied decoder can
// lose the original RGB values under transparency. Retain such source pages.
Future<bool> _samePixels(
  SendPort port,
  Uint8List source,
  Uint8List encoded,
  _Size size,
) async {
  Future<Uint8List?> decode(Uint8List bytes) async {
    final data = await _request<TransferableTypedData?>(port, (
      rgba: TransferableTypedData.fromList([bytes]),
    ));
    return data?.materialize().asUint8List();
  }

  final original = await decode(source);
  if (original == null || original.length != size.width * size.height * 4) {
    return false;
  }
  for (var i = 3; i < original.length; i += 4) {
    if (original[i] != 255) return false;
  }
  final candidate = await decode(encoded);
  if (candidate == null || candidate.length != original.length) return false;
  final a = original.buffer.asUint32List();
  final b = candidate.buffer.asUint32List();
  for (var i = 0; i < a.length; ++i) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// Flutter's decoder registry is available only on the root isolate. Validate
// that the reader can actually decode an image, retaining only a tiny frame.
Future<_Size> _inspect(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final w = descriptor.width, h = descriptor.height;
      if (w <= 0 || h <= 0 || w * h > manaMaxPixels) {
        throw const FormatException('A page is too large to optimize safely.');
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: 1,
        targetHeight: 1,
      );
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
        return (width: w, height: h, animated: codec.frameCount > 1);
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

// Only one request is pending at a time. Never capture UI closures in the
// worker, which owns all ZIP streams, checksums, and the encoder process.
ReceivePort _controller({
  bool Function()? cancelled,
  void Function(int, int)? progress,
  TabletEntries? extraEntries,
}) {
  final events = ReceivePort();
  events.listen((message) async {
    final (reply, request) = message as (SendPort, Object);
    try {
      if (cancelled?.call() == true) throw const TabletCancelled();
      final Object? response;
      switch (request) {
        case (rgba: TransferableTypedData data):
          response = await _rgba(data.materialize().asUint8List());
        case TransferableTypedData data:
          response = await _inspect(data.materialize().asUint8List());
        case (TabletBook book, List<TabletPage> pages):
          response = extraEntries!(book, List.unmodifiable(pages));
        case (int done, int total):
          progress?.call(done, total);
          response = true;
        default:
          response = true;
      }
      if (cancelled?.call() == true) throw const TabletCancelled();
      reply.send(response);
    } on TabletCancelled {
      reply.send(const TabletCancelled());
    } on FormatException catch (e) {
      reply.send(FormatException(e.message));
    } catch (_) {
      reply.send(
        FormatException(
          request is TransferableTypedData
              ? 'A page image could not be decoded.'
              : 'Could not prepare the tablet copy.',
        ),
      );
    }
  });
  return events;
}

Future<T> _request<T>(SendPort port, Object value) async {
  final channel = ReceivePort();
  try {
    port.send((channel.sendPort, value));
    final result = await channel.first;
    if (result is Exception) throw result;
    return result as T;
  } finally {
    channel.close();
  }
}

Future<_Size> _dimensions(SendPort port, Uint8List bytes) =>
    _request(port, TransferableTypedData.fromList([bytes]));

const _encoderSha256 =
    '6a2f5cb5dce71366353ab1d9caf9c636e039f25703acfce1c148eed346f2f72a';

String _encoder() {
  if (Platform.isMacOS) {
    // The signed app embeds one sandbox-inheriting helper. Never resolve an
    // encoder from PATH or the user's Homebrew installation.
    final contents = File(Platform.resolvedExecutable).parent.parent;
    var exe = p.join(contents.path, 'Helpers', 'cwebp');
    assert(() {
      const testTool = String.fromEnvironment('MANA_TEST_CWEBP');
      if (testTool.isNotEmpty) exe = testTool;
      return true;
    }());
    if (FileSystemEntity.typeSync(exe, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException(
        'The tablet encoder is missing. Reinstall Mana Reader for macOS.',
      );
    }
    return exe;
  }
  if (!Platform.isWindows) {
    throw const FormatException(
      'Create tablet copies in Mana Server for Windows.',
    );
  }
  var exe = p.join(
    p.dirname(Platform.resolvedExecutable),
    'data',
    'webp',
    'cwebp.exe',
  );
  assert(() {
    const testTool = String.fromEnvironment('MANA_TEST_CWEBP');
    if (testTool.isNotEmpty) exe = testTool;
    return true;
  }());
  final file = File(exe);
  if (!file.existsSync() ||
      file.lengthSync() != 753664 ||
      sha256.convert(file.readAsBytesSync()).toString() != _encoderSha256) {
    throw const FormatException(
      'The tablet encoder is missing or damaged. Extract the complete Windows package again.',
    );
  }
  return exe;
}

// cwebp's Windows build cannot transfer EXIF reliably. Leave tagged originals,
// high-depth PNGs, and animated pages intact rather than changing their display.
bool _sensitive(Uint8List bytes, String type) {
  if (bytes.length < 32) return true;
  final b = ByteData.sublistView(bytes);
  if (type == 'image/webp') {
    return b.getUint32(12) == 0x56503858 && (bytes[20] & 0x2e) != 0;
  }
  if (type == 'image/png') {
    if (bytes[24] > 8) return true;
    // EXIF may follow the image data, even though ICC must precede it.
    for (var i = 8; i + 12 <= bytes.length;) {
      final chunk = String.fromCharCodes(bytes, i + 4, i + 8);
      if (chunk == 'IEND') return false;
      if (const {'acTL', 'iCCP', 'eXIf', 'cICP', 'cHRM'}.contains(chunk)) {
        return true;
      }
      if (chunk == 'gAMA' && b.getUint32(i + 8) != 45455) return true;
      i += 12 + b.getUint32(i);
    }
    return true;
  }
  if (type == 'image/jpeg') {
    // APP1: EXIF or XMP. APP2: ICC. Four-component JPEGs need color management.
    for (var i = 2; i + 4 <= bytes.length;) {
      if (bytes[i++] != 0xff) return true;
      final marker = bytes[i++];
      if (marker == 0xda) return false;
      if (marker == 0xe1 || marker == 0xe2) return true;
      if (marker >= 0xc0 &&
          marker <= 0xc3 &&
          i + 7 < bytes.length &&
          bytes[i + 7] > 3) {
        return true;
      }
      final length = b.getUint16(i);
      if (length < 2) return true;
      i += length;
    }
  }
  return true;
}

Future<Uint8List> _encode(
  String tool,
  Uint8List bytes,
  int quality,
  int? width,
  bool lossless,
) async {
  // All image I/O goes over pipes, never a user-controlled archive path.
  final process = await Process.start(tool, [
    '-quiet',
    if (lossless) ...[
      '-lossless',
      '-exact',
    ] else ...[
      '-q',
      '$quality',
      '-sharp_yuv',
    ],
    if (width != null) ...['-resize', '$width', '0'],
    '-o',
    '-',
    '--',
    '-',
  ]);
  final output = BytesBuilder(copy: false);
  final timer = Timer(const Duration(seconds: 60), () => process.kill());
  try {
    await Future.wait([
      process.stderr.drain<void>(),
      process.stdout.forEach((chunk) {
        if (output.length + chunk.length > maxPage) {
          process.kill();
          throw const FormatException('The optimized page is too large.');
        }
        output.add(chunk);
      }),
      () async {
        process.stdin.add(bytes);
        await process.stdin.close();
      }(),
    ]);
    if (await process.exitCode != 0 || output.isEmpty) {
      throw const FormatException('The WebP encoder could not convert a page.');
    }
    return output.takeBytes();
  } catch (_) {
    process.kill();
    rethrow;
  } finally {
    timer.cancel();
  }
}

int? _frontCover(String? metadata, int count) {
  if (metadata != null) {
    try {
      for (final element in XmlDocument.parse(
        metadata,
      ).findAllElements('Page')) {
        if (element.getAttribute('Type')?.toLowerCase() == 'frontcover') {
          final index = int.tryParse(element.getAttribute('Image') ?? '');
          if (index != null && index >= 0 && index < count) return index;
        }
      }
    } on XmlException {
      // Retain malformed optional metadata byte-for-byte.
    }
  }
  return null;
}

class _Job {
  _Job(this.path, this.width, this.quality, this.coverIndex, this.lossless) {
    if (!const {'.zip', '.cbz'}.contains(p.extension(path).toLowerCase())) {
      throw const FormatException('Select a ZIP or CBZ comic.');
    }
    if (lossless && width != null) {
      throw const FormatException(
        'Lossless copies must use the original page dimensions.',
      );
    }
    if (quality < 1 ||
        quality > 100 ||
        width != null && (width! < 1 || width! > 16383)) {
      throw const FormatException('Choose a valid quality and page width.');
    }
  }

  final String path;
  final int? width, coverIndex;
  final int quality;
  final bool lossless;

  Future<TabletPreview> preview(SendPort port, int? index) =>
      Isolate.run(() => _open(port, (comic) => comic.preview(index)));

  Future<TabletResult> export(
    SendPort port,
    String destination,
    bool separate,
    bool enhanced,
  ) => Isolate.run(
    () => _open(port, (comic) => comic.export(destination, separate, enhanced)),
  );

  Future<T> _open<T>(SendPort port, Future<T> Function(_Comic) run) async {
    await _request<bool>(port, true);
    final tool = _encoder();
    try {
      final source = File(path);
      final stat = source.statSync();
      if (stat.type != FileSystemEntityType.file) {
        throw const FormatException('The original book is unavailable.');
      }
      final stream = InputFileStream(path);
      try {
        final zip = ZipDirectory()..read(stream, verify: true);
        if (zip.filePosition < 0 || zip.fileHeaders.length > 50000) {
          throw const FormatException(
            'The ZIP is invalid or has too many entries.',
          );
        }
        final scan = scanComic(path);
        final entries = <String, ZipFileHeader>{};
        ZipFileHeader? info;
        for (final entry in zip.fileHeaders) {
          if (hiddenEntry(entry.filename)) continue;
          final name = entry.filename.replaceAll('\\', '/');
          if (p.posix.basename(name).toLowerCase() == 'comicinfo.xml') {
            info = entry;
          }
          if (isImage(name)) {
            if (entries.containsKey(entry.filename)) {
              throw const FormatException(
                'The archive has duplicate page names.',
              );
            }
            entries[entry.filename] = entry;
          }
        }
        final pages = [for (final name in scan.scan.pages) entries[name]!];
        if (pages.isEmpty || pages.length > 20000) {
          throw const FormatException(
            'A tablet copy supports 1 to 20,000 pages.',
          );
        }
        final manifest = scan.manifest;
        final separate =
            manifest?.coverPath != null && manifest?.coverIndex == null
            ? entries[manifest!.coverPath]
            : null;
        final cover =
            coverIndex ??
            manifest?.coverIndex ??
            (separate == null
                ? _frontCover(scan.scan.metadata, pages.length) ?? 0
                : null);
        if (cover != null && (cover < 0 || cover >= pages.length)) {
          throw const FormatException(
            'The selected cover page is unavailable.',
          );
        }
        return await run(
          _Comic(
            this,
            port,
            tool,
            stat,
            pages,
            manifest,
            cover,
            separate,
            info,
          ),
        );
      } finally {
        stream.closeSync();
      }
    } on FormatException {
      rethrow;
    } on TabletCancelled {
      rethrow;
    } on FileSystemException catch (e) {
      if (const [28, 112].contains(e.osError?.errorCode)) {
        throw const FormatException('Not enough free space to save the copy.');
      }
      throw const FormatException(
        'Check access to the original book and output folder.',
      );
    } on Exception {
      throw const FormatException(
        'The archive could not be processed. Check the original file.',
      );
    }
  }
}

typedef _PageData = ({Uint8List original, Uint8List output, TabletPage info});

class _Comic {
  _Comic(
    this.job,
    this.port,
    this.tool,
    this.stat,
    this.pages,
    this.manifest,
    this.cover,
    this.separate,
    this.comicInfo,
  );
  final _Job job;
  final SendPort port;
  final String tool;
  final FileStat stat;
  final List<ZipFileHeader> pages;
  final ManaManifest? manifest;
  final int? cover;
  final ZipFileHeader? separate, comicInfo;

  bool _candidate(int i) {
    if (i == cover) return false;
    final type = manaMediaType(pages[i].filename);
    return type == 'image/jpeg' ||
        type == 'image/png' ||
        (type == 'image/webp' && job.width != null);
  }

  Future<_PageData> _page(int index) async {
    final entry = pages[index];
    final original = readManaEntry(entry, maxPage);
    final ext = p.posix.extension(entry.filename).toLowerCase();
    final type = manaMediaType(entry.filename)!;
    var size = await _dimensions(port, original);
    final limit = job.width;
    final resize = limit != null && size.width > limit;
    Uint8List output = original;
    if (_candidate(index) &&
        !size.animated &&
        (type != 'image/webp' || resize) &&
        size.width <= 16383 &&
        size.height <= 16383 &&
        (!job.lossless || size.width * size.height <= _verificationPixels) &&
        !_sensitive(original, type)) {
      final encoded = await _encode(
        tool,
        original,
        job.quality,
        resize ? limit : null,
        job.lossless,
      );
      if (encoded.length < math.min(original.length, entry.compressedSize)) {
        final actual = await _dimensions(port, encoded);
        final w = resize ? limit : size.width;
        final h = resize
            ? (size.height * limit / size.width).round()
            : size.height;
        if (job.lossless) {
          if (actual == size &&
              await _samePixels(port, original, encoded, size)) {
            output = encoded;
          }
        } else if (actual.width != w ||
            (actual.height - h).abs() > 1 ||
            actual.animated) {
          throw const FormatException(
            'The encoder produced an invalid page size.',
          );
        } else {
          output = encoded;
          size = actual;
        }
      }
    }
    final converted = !identical(original, output);
    final number = (index + 1).toString().padLeft(5, '0');
    final TabletPage page = (
      name: 'pages/$number${converted ? ".webp" : ext}',
      originalName: entry.filename,
      mime: converted ? 'image/webp' : type,
      width: size.width,
      height: size.height,
      originalBytes: entry.compressedSize,
      outputBytes: converted ? output.length : entry.compressedSize,
      converted: converted,
    );
    return (original: original, output: output, info: page);
  }

  Future<TabletPreview> preview(int? requested) async {
    final candidates = [
      for (var i = 0; i < pages.length; i++)
        if (_candidate(i)) i,
    ];
    final index =
        requested ??
        (candidates.isEmpty
            ? pages.length ~/ 2
            : candidates[candidates.length ~/ 2]);
    if (index < 0 || index >= pages.length) {
      throw const FormatException('That page is unavailable.');
    }
    final page = await _page(index);
    final before = page.info.originalBytes, after = page.info.outputBytes;
    final type = manaMediaType(page.info.originalName);
    var comparable = 0;
    for (final i in candidates) {
      if (manaMediaType(pages[i].filename) == type) {
        comparable += pages[i].compressedSize;
      }
    }
    return (
      original: page.original,
      optimized: page.output,
      pages: pages.length,
      pageIndex: index,
      originalBytes: before,
      outputBytes: after,
      estimatedBytes: math.max(
        0,
        stat.size - (comparable * (1 - after / before)).round(),
      ),
    );
  }

  Future<TabletResult> export(
    String destination,
    bool keepCover,
    bool enhanced,
  ) async {
    await _request<bool>(port, (0, pages.length));
    final folder = File(destination).parent.createTempSync('.mana-export-');
    final temp = File(p.join(folder.path, 'tablet.cbz'));
    try {
      final details = <TabletPage>[];
      final checksums = <String, int>{};
      final stream = OutputFileStream(temp.path);
      try {
        final writer = ZipEncoder()..startEncode(stream);
        void add(String name, List<int> data, [ZipFileHeader? original]) {
          if (checksums.containsKey(name)) {
            throw const FormatException('Duplicate output archive entries.');
          }
          final crc = original?.crc32 ?? getCrc32(data);
          checksums[name] = crc;
          if (original != null && original.compressionMethod == 8) {
            // readManaEntry consumed the raw stream when it verified the CRC.
            // Reuse the exact deflate stream for unmodified pages.
            final file = original.file!;
            file.getStream(decompress: false).setPosition(0);
            writer.add(
              ArchiveFile.file(name, data.length, file)..crc32 = crc,
              autoClose: false,
            );
          } else {
            writer.add(ArchiveFile.noCompress(name, data.length, data));
          }
        }

        for (final (i, entry) in pages.indexed) {
          final page = await _page(i);
          add(page.info.name, page.output, page.info.converted ? null : entry);
          details.add(page.info);
          await _request<bool>(port, (i + 1, pages.length));
        }
        Uint8List? info;
        if (comicInfo case final entry?) {
          info = readManaEntry(entry, 2 << 20);
          add('ComicInfo.xml', info, entry);
        }
        String? separateCover;
        if (keepCover && separate != null && cover == null) {
          final image = readManaEntry(separate!, maxPage);
          await _dimensions(port, image);
          separateCover =
              'cover${p.posix.extension(separate!.filename).toLowerCase()}';
          add(separateCover, image, separate);
        }
        if (enhanced) {
          final id =
              manifest?.editionId ??
              'urn:sha256:${await sha256.bind(File(job.path).openRead()).first}';
          final TabletBook book = (
            filename: p.basename(job.path),
            originalBytes: stat.size,
            coverIndex: cover,
            separateCover: separateCover,
            comicInfo: info,
            manifest: manifest,
            editionId: id,
          );
          final extras = await _request<Map<String, List<int>>>(port, (
            book,
            details,
          ));
          for (final extra in extras.entries) {
            if (!const {
                  manaMarker,
                  manaManifestName,
                  'ComicInfo.xml',
                }.contains(extra.key) ||
                extra.value.isEmpty ||
                extra.value.length > (2 << 20)) {
              throw const FormatException(
                'Unexpected or oversized book metadata.',
              );
            }
            add(extra.key, extra.value);
          }
        }
        writer.endEncode();
      } finally {
        stream.closeSync();
      }

      // scanComic uses the same readManaManifest validator as the reader.
      // A missing marker must not silently downgrade our enhanced output.
      final reopened = scanComic(temp.path);
      if ((keepCover || checksums.containsKey(manaManifestName)) &&
          reopened.manifest?.versioned != true) {
        throw const FormatException('Could not verify the book manifest.');
      }
      final verified = reopened.scan.pages;
      if (verified.length != pages.length ||
          verified.indexed.any((pair) => pair.$2 != details[pair.$1].name)) {
        throw const FormatException(
          'Could not verify the exported page order.',
        );
      }
      // Reopen independently, including the actual compressed payload on disk.
      final check = InputFileStream(temp.path);
      try {
        final zip = ZipDirectory()..read(check, verify: true);
        for (final (i, entry) in zip.fileHeaders.indexed) {
          if (i % 8 == 0) await _request<bool>(port, true);
          if (checksums.remove(entry.filename) != entry.crc32) {
            throw const FormatException(
              'The exported book failed verification.',
            );
          }
          readManaEntry(entry, maxPage);
        }
        if (checksums.isNotEmpty) {
          throw const FormatException('The exported book is incomplete.');
        }
      } finally {
        check.closeSync();
      }

      final now = File(job.path).statSync();
      if (now.size != stat.size || now.modified != stat.modified) {
        throw const FormatException('The original book changed. Try again.');
      }
      final result = (
        pages: pages.length,
        converted: details.where((e) => e.converted).length,
        originalBytes: stat.size,
        outputBytes: temp.lengthSync(),
      );
      await _request<bool>(port, true);
      if (!_publishCopy(temp.path, destination)) {
        throw const FormatException(
          'Could not save the copy. Choose a new name in a writable folder.',
        );
      }
      return result;
    } finally {
      if (temp.existsSync()) temp.deleteSync();
      folder.deleteSync();
    }
  }
}

typedef _Rename = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32);
typedef _Move = int Function(Pointer<Utf8>, Pointer<Utf8>, int);

// File.rename can replace a file created after the initial check. Publish
// from the same volume with one exclusive move, or fail without a fallback.
bool _publishCopy(String source, String destination) {
  if (Platform.isMacOS) {
    const renameExcl = 0x00000004; // Darwin sys/stdio.h, RENAME_EXCL
    final lib = DynamicLibrary.process();
    final rename = lib.lookupFunction<_Rename, _Move>('renamex_np');
    final moved = using(
      (arena) => rename(
        source.toNativeUtf8(allocator: arena),
        destination.toNativeUtf8(allocator: arena),
        renameExcl,
      ),
    );
    return moved == 0;
  }
  if (!Platform.isWindows) return false;
  final moved = using(
    (arena) => MoveFile(
      source.toNativeUtf16(allocator: arena),
      destination.toNativeUtf16(allocator: arena),
    ),
  );
  return moved != 0;
}
