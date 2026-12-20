import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'catalog.dart';
import 'categories.dart';
import 'device_budget.dart';
import 'reading_sync.dart';
import 'storage.dart';

/// Streaming local backup, version 1. Magic, uint32 BE record count, then
/// length-prefixed JSON, the original file, and SHA-256 of JSON + file.
/// A record passes its integrity check before Shelf.add publishes the book.
/// Filenames are labels. The importer never uses them as destination paths.
final _signature = ascii.encode('MANA-BACKUP-1\n');
const _headerLimit = 2 << 20;
const _invalid = FormatException('The backup is incomplete or damaged.');
Uint8List _word(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();

class _Hash implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class BackupStopped implements Exception {
  const BackupStopped();
}

typedef BackupProgress = void Function(int done, int total, int bytes);
typedef BackupSource = ({Book book, int size, DateTime time});

class MainLibraryBackup {
  MainLibraryBackup._(this.shelf, this.files, this.privatePath);
  final Shelf shelf;
  final List<BackupSource> files;
  final bool Function(String path)? privatePath;
  int get size => files.fold(0, (v, f) => v + f.size);

  static Future<MainLibraryBackup> plan(
    Shelf shelf, {
    bool Function(String path)? privatePath,
    bool Function()? cancel,
  }) async {
    if (shelf.isPrivate) {
      throw const FormatException('Backups are for the main library only.');
    }
    final files = <BackupSource>[];
    final hidden = shelf.privateEntryIds();
    for (final b in shelf.books.toList()) {
      if (cancel?.call() == true) throw const BackupStopped();
      if (hidden.contains(p.basename(b.dir.path)) ||
          (b.linked && privatePath?.call(b.path) == true)) {
        continue;
      }
      final stat = await File(b.path).stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
        throw const FormatException(
          'A source is unavailable. Reconnect your drive and try again.',
        );
      }
      files.add((book: b, size: stat.size, time: stat.modified));
    }
    return MainLibraryBackup._(shelf, files, privatePath);
  }

  Stream<List<int>> write({
    BackupProgress? progress,
    bool Function()? cancel,
  }) async* {
    if (files.isEmpty) {
      throw const FormatException('No main-library books to back up.');
    }
    yield _signature;
    yield _word(files.length);
    var bytes = 0;
    final active = shelf.books.toSet();
    final hidden = shelf.privateEntryIds();
    for (final (i, source) in files.indexed) {
      if (cancel?.call() == true) throw const BackupStopped();
      final b = source.book;
      if (!active.contains(b) ||
          hidden.contains(p.basename(b.dir.path)) ||
          (b.linked && privatePath?.call(b.path) == true)) {
        throw const FormatException(
          'The library changed during backup. Try again.',
        );
      }
      final f = File(b.path);
      final info = utf8.encode(
        jsonEncode({
          if (b.linked) 'linkId': p.basename(b.dir.path),
          'name': p.basename(b.name),
          'size': source.size,
          'series': b.series,
          'issue': b.issue,
          if (b.indexed) 'state': readingState(b),
          if (!b.indexed) ...{
            'stars': b.stars,
            'favorite': b.data['favorite'] == true,
            'done': b.done,
            for (final k in BookLabelKind.values) k.key: b.labels(k),
          },
          'rtl': b.rtl,
          'chosenCover': ?b.data['chosenCover'],
          'translations': ?b.data['translations'],
        }),
      );
      if (info.length > _headerLimit) {
        throw const FormatException('Too much metadata in one book.');
      }
      final hash = _Hash();
      final sink = sha256.startChunkedConversion(hash)..add(info);
      yield _word(info.length);
      yield info;
      var copied = 0;
      await for (final part in f.openRead()) {
        if (cancel?.call() == true) throw const BackupStopped();
        copied += part.length;
        bytes += part.length;
        if (copied > source.size) throw _invalid;
        sink.add(part);
        yield part;
        progress?.call(i, files.length, bytes);
      }
      final stat = await f.stat();
      if (copied != source.size ||
          stat.modified != source.time ||
          stat.size != source.size) {
        throw const FormatException(
          'A book changed while being backed up. Try again.',
        );
      }
      sink.close();
      yield hash.value.bytes;
      progress?.call(i + 1, files.length, bytes);
    }
  }
}

class _Input {
  _Input(Stream<List<int>> input) : chunks = StreamIterator(input);
  final StreamIterator<List<int>> chunks;
  List<int> chunk = const [];
  int offset = 0;
  Future<bool> available() async {
    while (offset >= chunk.length) {
      if (!await chunks.moveNext()) return false;
      chunk = chunks.current;
      offset = 0;
    }
    return true;
  }

  Future<Uint8List> read(int n) async {
    final result = Uint8List(n);
    var used = 0;
    while (used < n) {
      if (!await available()) throw _invalid;
      final size = math.min(n - used, chunk.length - offset);
      result.setRange(used, used + size, chunk, offset);
      offset += size;
      used += size;
    }
    return result;
  }

  Future<int> word() async => ByteData.sublistView(await read(4)).getUint32(0);
}

Future<({int added, int skipped})> restoreMainLibrary(
  Shelf shelf,
  Stream<List<int>> input, {
  BackupProgress? progress,
  bool Function()? cancel,
  Future<int?> Function(Directory) capacity = freeBytes,
}) async {
  if (shelf.isPrivate) {
    throw const FormatException('Restore from your main library.');
  }
  final reader = _Input(input);
  var added = 0, skipped = 0, totalBytes = 0;
  try {
    const equal = ListEquality<int>();
    if (!equal.equals(await reader.read(_signature.length), _signature)) {
      throw _invalid;
    }
    final count = await reader.word();
    if (count < 1 || count > 1000000) throw _invalid;
    final linked = {
      ...shelf.privateEntryIds(),
      for (final b in shelf.books)
        if (b.linked) p.basename(b.dir.path),
    };
    for (var i = 0; i < count; i++) {
      if (cancel?.call() == true) throw const BackupStopped();
      final length = await reader.word();
      if (length < 1 || length > _headerLimit) throw _invalid;
      final info = await reader.read(length);
      final data = jsonDecode(utf8.decode(info));
      if (data is! Map<String, dynamic>) throw _invalid;
      final name = data['name'],
          size = data['size'],
          series = data['series'],
          issue = data['issue'];
      if (name is! String ||
          name.isEmpty ||
          name.length > 1024 ||
          name.contains(RegExp(r'[/\\\x00-\x1f]')) ||
          size is! int ||
          size <= 0 ||
          series is! String ||
          issue is! String ||
          series.length > 4096 ||
          issue.length > 4096) {
        throw _invalid;
      }
      final space = await capacity(shelf.root);
      if (space != null &&
          space < size + math.max(DeviceBudget.current.reserve, 32 << 20)) {
        throw const FormatException(
          'Not enough space for the next book. Free up space and retry.',
        );
      }
      Stream<List<int>> source() async* {
        final hash = _Hash();
        final sink = sha256.startChunkedConversion(hash)..add(info);
        var remaining = size;
        while (remaining > 0) {
          if (cancel?.call() == true) throw const BackupStopped();
          final part = await reader.read(math.min(256 << 10, remaining));
          remaining -= part.length;
          totalBytes += part.length;
          sink.add(part);
          yield part;
          progress?.call(i, count, totalBytes);
        }
        sink.close();
        if (!equal.equals(hash.value.bytes, await reader.read(32))) {
          throw _invalid;
        }
      }

      if (data['linkId'] is String && linked.contains(data['linkId'])) {
        await source().drain<void>();
        skipped++;
        progress?.call(i + 1, count, totalBytes);
        continue;
      }
      final book = await shelf.add(
        name,
        source(),
        override: (series: series, issue: issue),
        prepareRestoredBook: (b) async {
          final state =
              data['state'] ??
              {
                'count': b.count,
                'index': 0,
                'opened': 0,
                'stars': data['stars'],
                'favorite': data['favorite'],
                'done': data['done'],
                for (final k in BookLabelKind.values) k.key: data[k.key],
              };
          b.data.addAll(checkedReading(state, b.count));
          if (data['rtl'] is bool) b.data['rtl'] = data['rtl'];
          final cover = data['chosenCover'];
          if (cover is int && cover >= 0 && cover < b.count) {
            await b.setCover(cover);
          }
          if (data['translations'] != null) {
            b.saveTranslations(data['translations']);
          }
        },
      );
      if (book == null) {
        skipped++;
      } else {
        added++;
      }
      progress?.call(i + 1, count, totalBytes);
    }
    if (await reader.available()) throw _invalid;
    return (added: added, skipped: skipped);
  } finally {
    await reader.chunks.cancel();
  }
}
