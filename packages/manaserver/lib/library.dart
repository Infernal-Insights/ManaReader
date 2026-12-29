import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart' show compareNatural;
import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:mana_core/catalog.dart';
import 'package:mana_core/discovery.dart';
import 'package:mana_core/reading_state.dart';
import 'package:path/path.dart' as p;

typedef Json = Map<String, dynamic>;

/// The network only sees an opaque ID and the display fields. Never use a
/// parameter supplied by a peer as a filename.
class Volume {
  Volume(this.file, this.root, String source)
    : folder = folderKey(source, root, p.dirname(file.path)),
      id = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                if (source != 'books') source,
                p.relative(file.path, from: root),
                file.modified,
                file.size,
              ]),
            ),
          )
          .toString();
  final DesktopFile file;
  final String root, id, folder;
  // Use the same series names and grouping as the desktop library.
  late final String seriesKey = keyFor(file.guess.series);
  late final String searchName = file.filename.toLowerCase();
  late final String searchSeries = file.guess.series.toLowerCase();
  late final bool preview = const {
    '.cbz',
    '.zip',
  }.contains(p.extension(searchName));
  String? digest;
  Future<String>? _inFlight;

  bool available() {
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final source = File(file.path);
      if (!p.equals(source.resolveSymbolicLinksSync(), file.path)) return false;
      final now = source.statSync();
      return now.type == FileSystemEntityType.file &&
          now.size == file.size &&
          now.modified.millisecondsSinceEpoch == file.modified;
    } on FileSystemException {
      return false;
    }
  }

  Future<String> fingerprint() =>
      _inFlight ??= _hash().whenComplete(() => _inFlight = null);
  Future<String> _hash() async {
    if (digest != null) return digest!;
    final value = await sha256.bind(File(file.path).openRead()).first;
    return digest = value.toString();
  }

  Json row(Json? state) => {
    'id': id,
    'name': file.filename,
    'size': file.size,
    'series': file.guess.series,
    'issue': file.guess.issue,
    'digest': ?digest,
    if (state != null) 'rev': revisionOf(state),
  };
}

String folderKey(String source, String root, String path) =>
    p.equals(root, path)
    ? source
    : '$source/${p.split(p.relative(path, from: root)).join('/')}';

typedef ScanResult = ({
  Map<String, Volume> books,
  int skipped,
  Set<String> folders,
});

Future<ScanResult> scanLibrary(Map<String, String> sources) => Isolate.run(() {
  final books = <String, Volume>{};
  final folders = <String>{};
  var skipped = 0;
  for (final entry in sources.entries) {
    final root = entry.value;
    // Disconnected mounts and replacement symlinks cannot change the scan root.
    if (FileSystemEntity.typeSync(root, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(Directory(root).resolveSymbolicLinksSync(), root)) {
      skipped++;
      continue;
    }
    final found = discover(
      [root],
      skipHidden: true,
      onDirectory: (path) {
        // A second Docker bind mount may refer to a directory already under
        // /books even though the container paths look unrelated.
        final private = sources['private'];
        if (entry.key == 'books' &&
            private != null &&
            FileSystemEntity.identicalSync(path, private)) {
          throw const FormatException(
            'Keep the private mount outside the public library.',
          );
        }
        folders.add(folderKey(entry.key, root, path));
      },
    );
    skipped += found.skipped.length;
    for (final file in found.files) {
      final name = file.filename;
      if (RegExp(r'[\x00-\x1f\\]').hasMatch(name) ||
          name.length > 512 ||
          file.guess.series.length > 1024 ||
          file.guess.issue.length > 512) {
        skipped++;
        continue;
      }
      final book = Volume(file, root, entry.key);
      if (book.available()) {
        books[book.id] = book;
      } else {
        skipped++;
      }
    }
  }
  // Sort once, off the server event loop. Pagination must be stable across
  // scans even if the filesystem changes the directory enumeration order.
  final ordered = books.values.toList()
    ..sort((a, b) {
      var order = compareNatural(a.seriesKey, b.seriesKey);
      if (order == 0) {
        order = compareNatural(a.file.guess.issue, b.file.guess.issue);
      }
      if (order == 0) order = compareNatural(a.searchName, b.searchName);
      if (order == 0) order = a.folder.compareTo(b.folder);
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
  return (
    books: {for (final book in ordered) book.id: book},
    skipped: skipped,
    folders: folders,
  );
});

/// A single, bounded first-frame decode, off the server event loop. A reader
/// can still browse and download formats without a headless cover decoder.
Future<Uint8List?> comicThumbnail(String path) => Isolate.run(() {
  if (!const {'.cbz', '.zip'}.contains(p.extension(path).toLowerCase())) {
    return null;
  }
  try {
    final comic = scanComic(path);
    final name =
        comic.manifest?.coverPath ??
        comic.scan.pages[comic.manifest?.coverIndex ?? 0];
    final data = extract(path, name, bounded: true);
    if (data.length > 16 << 20) return null;
    final decoder = image.findDecoderForData(data);
    if (decoder == null) return null;
    final info = decoder.startDecode(data);
    if (info == null ||
        info.width <= 0 ||
        info.height <= 0 ||
        info.width > 16384 ||
        info.height > 16384 ||
        info.width * info.height > 16000000) {
      return null;
    }
    final cover = decoder.decodeFrame(0);
    if (cover == null) return null;
    final ratio = math.min(
      1.0,
      math.min(192 / cover.width, 320 / cover.height),
    );
    final scaled = image.copyResize(
      cover,
      width: math.max(1, (cover.width * ratio).round()),
      height: math.max(1, (cover.height * ratio).round()),
      interpolation: image.Interpolation.average,
    );
    // Strip unrelated image properties and metadata.
    final clean = image.Image(
      width: scaled.width,
      height: scaled.height,
      numChannels: 4,
    );
    image.compositeImage(clean, scaled);
    final png = image.encodePng(clean);
    return png.length <= 256 * 1024 ? png : null;
  } catch (_) {
    return null;
  }
});

void saveJson(File file, Json value) {
  final temp = File('${file.path}.new');
  temp.writeAsStringSync(jsonEncode(value), flush: true);
  temp.renameSync(file.path);
}
