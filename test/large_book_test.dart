import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/comic_feed.dart';
import 'package:mana_reader/feed_download.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/remote.dart';
import 'package:mana_reader/shelf_downloads.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Loopback extends HttpOverrides {}

// The entire response must never be held in memory by a mock or a downloader.
class _Server extends http.BaseClient {
  _Server(this.source, {this.truncated = false});
  final File source;
  final bool truncated;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      source.openRead(),
      200,
      contentLength: source.lengthSync() + (truncated ? 1 : 0),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const large = bool.fromEnvironment('MANA_LARGE_BOOK_TEST');
  const gib = int.fromEnvironment('MANA_LARGE_GIB', defaultValue: 2);
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('mana-large-book-'));
  tearDown(
    () => Shelf(root).retrySharingViolation(() => root.delete(recursive: true)),
  );

  for (final mode in ['finished', 'interrupted', 'cancelled']) {
    test('Android folder stream releases the document when $mode', () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      var reads = 0;
      messenger.setMockMethodCallHandler(folderChannel, (call) async {
        calls.add(call.method);
        if (call.method == 'openBook') {
          expect(call.arguments, {'path': 'content://sample'});
          return true;
        }
        if (call.method == 'closeBook') return true;
        expect(call.method, 'readBook');
        if (reads++ == 0) return Uint8List.fromList([1, 2]);
        if (mode == 'interrupted') throw PlatformException(code: 'read');
        if (reads == 2) return Uint8List.fromList([3, 4]);
        return Uint8List(0);
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(folderChannel, null),
      );
      final stream = readFolderDocument('content://sample');
      if (mode == 'interrupted') {
        final library = Shelf(root)..load();
        await expectLater(
          library.add('book.cbz', stream),
          throwsA(isA<PlatformException>()),
        );
        expect(library.books, isEmpty);
        expect(
          root.listSync().where(
            (f) => p.basename(f.path).startsWith('incoming-'),
          ),
          isEmpty,
        );
      } else if (mode == 'cancelled') {
        expect(await stream.first, [1, 2]);
        expect(reads, 1);
      } else {
        expect(await stream.expand((b) => b).toList(), [1, 2, 3, 4]);
      }
      expect(calls.first, 'openBook');
      expect(calls.last, 'closeBook');
    });
  }

  test('a truncated WebDAV response is not published', () async {
    final source = File(p.join(root.path, 'one.txt'))
      ..writeAsStringSync('short');
    final folder = root.createTempSync('downloads');
    final remote = Remote(
      Server.webdav,
      Uri.parse('https://test.example/'),
      '',
      '',
      client: _Server(source, truncated: true),
    );
    addTearDown(remote.close);
    final data = remote.read((
      path: 'https://test.example/story.txt',
      name: 'story.txt',
      folder: false,
    ));
    await expectLater(
      downloadServerFile(folder, 'story.txt', data),
      throwsFormatException,
    );
    expect(folder.listSync(), isEmpty);
  });

  test(
    large
        ? 'multi-GiB comic delivery and offline reading'
        : 'streamed comic delivery and offline reading',
    () async {
      final page = File('assets/storybook.png').readAsBytesSync();
      // Cross both the old 1 GiB gate and the signed 32-bit offset boundary.
      final pageCount = large ? ((gib << 30) ~/ page.length + 3) : 3;
      final source = File(p.join(root.path, 'River v01.cbz'));
      final writer = ZipFileEncoder()..create(source.path);
      try {
        for (var i = 1; i <= pageCount; i++) {
          writer.addArchiveFile(
            ArchiveFile.noCompress('$i.png', page.length, page),
          );
        }
      } finally {
        await writer.close();
      }
      final size = source.lengthSync();
      if (large) {
        expect(size, greaterThan(gib << 30));
        stdout.writeln(
          'Generated $size bytes in $pageCount valid image pages.',
        );
      }
      final feed = FeedDownloader(client: _Server(source));
      addTearDown(feed.close);
      final enclosure = await feed.download(
        ComicEntry(
          id: 'sample',
          title: 'River',
          enclosure: Uri.parse('https://comics.example/river.cbz'),
        ),
        root.createTempSync('feed'),
        'Market',
      );
      expect(enclosure.lengthSync(), size);
      expect(scan(enclosure.path).pages, hasLength(pageCount));
      await enclosure.delete();
      final watch = root.createTempSync('watch');
      final remote = Remote(
        Server.komga,
        Uri.parse('https://test.example/'),
        '',
        '',
        client: _Server(source),
      );
      addTearDown(remote.close);
      final data = remote.read((
        path: 'https://test.example/River.zip',
        name: 'River.zip',
        folder: false,
      ));
      final saved = await downloadServerFile(watch, 'River v01.zip', data);
      final manager = Manager(root.createTempSync('manager'))
        ..roots.add(watch.path);
      addTearDown(manager.dispose);
      await manager.scan();
      final selected = manager.files.single;
      expect(selected.size, size);
      final linked = Shelf(root.createTempSync('linked'))..load();
      final scanResult = await scanFolder(watch.path, linked.root);
      final report = await importFolder(
        linked,
        scanResult,
        link: true,
        cancelled: () => false,
        progress: (_, _) {},
      );
      expect(report.added, 1);
      await linked.books.single.openLink();
      expect(linked.books.single.count, pageCount);
      expect(linked.books.single.path, saved.path);
      final local = Shelf(root.createTempSync('copy'))..load();
      var copied = 0;
      final copiedReport = await importFolder(
        local,
        scanResult,
        link: false,
        cancelled: () => false,
        progress: (_, _) {},
        copyProgress: (n) => copied = n,
      );
      expect(copiedReport.errors, isEmpty);
      expect(copiedReport.added, 1);
      expect(copied, size);
      expect(local.books.single.linked, isFalse);
      expect(local.books.single.count, pageCount);
      if (large) {
        stdout.writeln(
          'RSS, server download, watch and read-in-place passed. Starting transfer.',
        );
      }
      final reader = Shelf(root.createTempSync('tablet'))..load();
      final receiver = Receiver(reader, (_) {});
      final target = Uri.parse(
        await receiver.start(InternetAddress.loopbackIPv4),
      );
      var previous = 0;
      try {
        final result = await sendBook(
          target,
          receiver.code,
          saved,
          selected.filename,
          manager.label(selected),
          preflight: true,
          onProgress: (sent, total) {
            expect(total, size);
            expect(sent, inInclusiveRange(previous, size));
            previous = sent;
          },
          transport: _Loopback().createHttpClient(null)
            ..findProxy = (_) => 'DIRECT',
        );
        expect(result, startsWith('Added '));
        expect(previous, size);
        expect(receiver.added, 1);
      } finally {
        receiver.stop();
      }
      final book = reader.books.single;
      expect(book.count, pageCount);
      expect(File(book.path).lengthSync(), size);
      expect(book.cover.existsSync(), isTrue);
      if (large) {
        stdout.writeln(
          'Received $size bytes. Checking first, middle and last pages.',
        );
      }
      for (final i in {0, pageCount ~/ 2, pageCount - 1}) {
        final image = await book.page(i, 240);
        expect(image.height, greaterThan(0));
        image.dispose();
      }
      book.data['index'] = pageCount - 1;
      book.save();
      final offline = Shelf(reader.root)..load();
      expect(offline.books.single.index, pageCount - 1);
      expect(offline.books.single.issue, selected.guess.issue);
      final digest = await sha256.bind(source.openRead()).first;
      expect(p.basename(book.dir.path), digest.toString());
      expect(p.basename(local.books.single.dir.path), digest.toString());
      if (large) {
        stdout.writeln(
          'Source digest matched streamed library ID. Offline resume passed.',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
