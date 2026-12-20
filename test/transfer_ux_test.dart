import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/categories.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/private_access.dart';
import 'package:mana_reader/send_dialog.dart';
import 'package:mana_reader/services.dart' show storeBuild;
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

// Exercise the sender's real length and storage checks without allocating a
// multi-GiB fixture or letting a failed preflight read a single byte.
class _SizeOnly implements FileStat {
  @override
  int get size => (3 << 30) + 1;
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('Only the size is needed to reject this transfer');
}

class _LargeFile implements File {
  @override
  Future<FileStat> stat() async => _SizeOnly();

  @override
  Future<int> length() async => (3 << 30) + 1;

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('File access before preflight completed');
}

HttpClient client() =>
    _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT';

const catalog = (
  link: 'https://anilist.co/manga/4',
  genres: ['Drama', 'Fantasy', '日本語'],
);
const labels = (series: 'The Secret Garden', issue: 'Vol. 3');

void main() {
  late Directory root;
  late Shelf shelf;
  late Manager manager;
  late Receiver receiver;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-transfer-test-');
    manager = Manager(root.createTempSync('pc'));
    shelf = Shelf(root.createTempSync('reader'))..load();
    receiver = Receiver(shelf, (_) {});
  });
  tearDown(() async {
    receiver.stop();
    manager.dispose();
    await shelf.retrySharingViolation(() => root.delete(recursive: true));
  });

  DesktopFile book(String name, String text) {
    final file = File(p.join(root.path, name))..writeAsStringSync(text);
    // Match discover() and the sender's stat check on every filesystem.
    final stat = file.statSync();
    return DesktopFile(
      file.path,
      stat.size,
      stat.modified.millisecondsSinceEpoch,
      'test',
    );
  }

  test(
    'bounded catalog metadata respects store builds and label normalization',
    () {
      final encoded = encodeTransferCatalog((
        link: catalog.link,
        genres: [' Drama ', 'drama', 'Fantasy', '日本語'],
      ));
      final decoded = decodeTransferCatalog(encoded)!;
      expect(decoded.link, catalog.link);
      expect(decoded.genres, catalog.genres);
      expect(decodeTransferCatalog(null), isNull);
      expect(decodeTransferCatalog('bad header!'), isNull);
      expect(decodeTransferCatalog('A' * 6001), isNull);
      expect(
        encodeTransferCatalog((
          link: catalog.link,
          genres: [for (var i = 0; i < 64; i++) '$i${'山' * 75}'],
        )),
        isNull,
      );
      expect(
        encodeTransferCatalog((
          link: 'https://mangadex.org/title/abc-123',
          genres: <String>[],
        )),
        storeBuild ? isNull : isNotNull,
      );
      for (final link in [
        'http://anilist.co/manga/4',
        'https://example.com/manga/4',
        'https://anilist.co/manga/4?token=x',
        'https://anilist.co@evil.test/manga/4',
      ]) {
        final bad = base64Url.encode(
          utf8.encode(
            jsonEncode({
              'link': link,
              'genres': ['Ignore'],
            }),
          ),
        );
        expect(decodeTransferCatalog(bad), isNull);
      }
    },
  );

  test(
    'Wi-Fi keeps approved catalog and issue after restart, duplicates preserve edits',
    () async {
      final f = book('unclean.txt', 'A single page');
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      Future<String> send(Labels l) => sendBook(
        url,
        receiver.code,
        File(f.path),
        f.filename,
        l,
        transport: client(),
        match: catalog,
      );
      expect(await send(labels), startsWith('Added'));
      final stored = (Shelf(shelf.root)..load()).books.single;
      expect(stored.title, contains(labels.series));
      expect(stored.issue, labels.issue);
      expect(stored.data['catalogLink'], catalog.link);
      expect(stored.labels(BookLabelKind.genre), catalog.genres);
      expect(
        File(stored.path).readAsBytesSync(),
        File(f.path).readAsBytesSync(),
      );
      await shelf.updateLabels(BookLabelKind.genre, shelf.books.toList(), [
        'Local',
      ], replace: true);
      expect(
        await send((series: 'Replace me', issue: '')),
        startsWith('Already'),
      );
      expect(shelf.books.single.series, labels.series);
      expect(shelf.books.single.labels(BookLabelKind.genre), ['Local']);
      expect([receiver.added, receiver.duplicates, receiver.failed], [1, 1, 0]);
    },
  );

  test(
    'large preflight checks the code and space without importing anything',
    () async {
      const size = (3 << 30) + 1;
      var available = size;
      var checks = 0;
      final messages = <String>[];
      receiver = Receiver(
        shelf,
        messages.add,
        availableBytes: (dir) async {
          checks++;
          expect(dir.path, shelf.root.path);
          return available;
        },
      );
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      final http = client();
      addTearDown(() => http.close(force: true));
      final page = await (await http.getUrl(url)).close();
      expect(page.headers.value('X-Mana-Preflight'), '1');
      await page.drain<void>();
      Future<int> check(String pin, String length) async {
        final req = await http.postUrl(url);
        req.headers.set('X-Code', pin);
        req.headers.set('X-Mana-Size', length);
        req.contentLength = 0;
        final res = await req.close();
        expect(await utf8.decodeStream(res), isNot(contains('$available')));
        return res.statusCode;
      }

      expect(await check('wrong', '$size'), 403);
      for (final size in ['-1', '0', 'bad', '9223372036854775808']) {
        expect(await check(receiver.code, size), 400);
      }
      expect(checks, 0);
      expect(await check(receiver.code, '$size'), 204);
      available--;
      expect(await check(receiver.code, '$size'), 507);
      expect(checks, 2);
      expect(messages.last, contains('Not enough free space'));
      expect(receiver.busy, isFalse);
      expect(shelf.root.listSync(), isEmpty);
      expect([receiver.added, receiver.duplicates, receiver.failed], [0, 0, 5]);
    },
  );

  test('empty and unknown-length uploads never enter the library', () async {
    final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
    final http = client();
    addTearDown(() => http.close(force: true));
    for (final length in [0, -1]) {
      final request = await http.postUrl(url);
      request.headers.set('X-Code', receiver.code);
      request.headers.set('X-File', 'book.txt');
      if (length == 0) {
        request.contentLength = 0;
      } else {
        request.headers.chunkedTransferEncoding = true;
        request.add(utf8.encode('Unknown size'));
      }
      final response = await request.close();
      expect(response.statusCode, 400);
      expect(response.headers.value('X-Mana-Error'), 'size');
      await response.drain<void>();
    }
    expect(receiver.failed, 2);
    expect(shelf.root.listSync(), isEmpty);
  });

  test('sender checks a multi-GiB size before opening the source', () async {
    receiver = Receiver(shelf, (_) {}, availableBytes: (_) async => 3 << 30);
    final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
    await expectLater(
      sendBook(
        url,
        receiver.code,
        _LargeFile(),
        'archive.cbz',
        null,
        transport: client(),
        preflight: true,
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          contains('free space'),
        ),
      ),
    );
    expect(receiver.failed, 1);
    expect(shelf.root.listSync(), isEmpty);
  });

  test('the actual POST rechecks capacity and a retry can finish', () async {
    final f = book('test.txt', 'Bytes');
    var checks = 0;
    receiver = Receiver(
      shelf,
      (_) {},
      availableBytes: (_) async => ++checks == 2 ? 0 : null,
    );
    final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
    final progress = <(int, int)>[];
    Future<String> send() => sendBook(
      url,
      receiver.code,
      File(f.path),
      f.filename,
      null,
      transport: client(),
      preflight: true,
      onProgress: (sent, total) => progress.add((sent, total)),
    );
    await expectLater(
      send(),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          contains('free space'),
        ),
      ),
    );
    expect(checks, 2);
    expect(receiver.failed, 1);
    expect(shelf.root.listSync(), isEmpty);
    expect(await send(), startsWith('Added'));
    expect(checks, 4);
    expect(progress.last, (f.size, f.size));
    expect(shelf.books.single.name, f.filename);
  });

  test('a truncated multi-GiB POST removes its partial copy', () async {
    final started = Completer<void>(), failed = Completer<void>();
    receiver = Receiver(shelf, (message) {
      if (message.startsWith('Receiving') && !started.isCompleted) {
        started.complete();
      }
      if (receiver.failed > 0 && !failed.isCompleted) failed.complete();
    }, availableBytes: (_) async => 4 << 30);
    final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
    final socket = await Socket.connect(url.host, url.port);
    addTearDown(socket.destroy);
    socket.write(
      'POST / HTTP/1.1\r\nHost: ${url.authority}\r\n'
      'X-Code: ${receiver.code}\r\nX-File: short.txt\r\n'
      'Content-Length: ${(3 << 30) + 1}\r\n\r\nFirst page only',
    );
    await socket.flush();
    await started.future.timeout(const Duration(seconds: 5));
    await socket.close();
    await failed.future.timeout(const Duration(seconds: 5));
    expect(receiver.busy, isFalse);
    expect(receiver.progress, isNull);
    expect([receiver.added, receiver.duplicates, receiver.failed], [0, 0, 1]);
    expect(shelf.root.listSync(), isEmpty);
    expect(shelf.books, isEmpty);
  });

  test(
    'browser uploads tolerate missing and malformed catalog headers',
    () async {
      final http = client();
      addTearDown(() => http.close(force: true));
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      for (final header in [null, 'bad']) {
        final req = await http.postUrl(url);
        req.headers.set('X-Code', receiver.code);
        req.headers.set('X-File', 'book.txt');
        if (header != null) req.headers.set('X-Mana-Catalog', header);
        final bytes = utf8.encode('Pages $header');
        req.contentLength = bytes.length;
        req.add(bytes);
        final res = await req.close();
        expect(res.statusCode, 200);
        expect(
          res.headers.value('X-Mana-Catalog-Status'),
          header == null ? null : 'skipped',
        );
        await res.drain<void>();
      }
      expect(shelf.books, hasLength(2));
      expect(shelf.books.first.data['catalogLink'], isNull);
    },
  );

  test(
    'ten incorrect codes lock the session and reject even the old valid code',
    () async {
      final f = book('File.txt', 'text');
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      final wrong = receiver.code == '00000000' ? '11111111' : '00000000';
      for (var i = 1; i <= 11; i++) {
        await expectLater(
          sendBook(
            url,
            i <= 10 ? wrong : receiver.code,
            File(f.path),
            f.filename,
            null,
            transport: client(),
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'reason',
              contains(i < 10 ? 'Check' : 'Restart'),
            ),
          ),
        );
      }
      expect(receiver.locked, isTrue);
      expect(shelf.books, isEmpty);
    },
  );

  test(
    'an old receiver still accepts original bytes and signals a missing match',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final contents = 'legacy' * 50000; // Force multiple upload chunks.
      final file = book('legacy.txt', contents);
      final uri = Uri.parse('http://127.0.0.1:${server.port}');
      final seen = <String>[];
      server.listen((request) async {
        seen.add(await utf8.decodeStream(request));
        request.response.write('Added legacy');
        await request.response.close();
      });
      final reply = await sendBook(
        uri,
        '01234567',
        File(file.path),
        file.filename,
        labels,
        match: catalog,
        transport: client(),
      );
      expect(seen, [contents]);
      expect(reply, contains('Catalog details skipped'));
    },
  );

  for (final stage in ['upload', 'headers', 'body']) {
    test('timeout during $stage closes the connection', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final file = book('stalled.txt', 'Hello');
      final source = File(file.path);
      if (stage == 'upload') {
        // Large enough to fill the TCP buffers when the peer stops reading.
        source.openSync(mode: FileMode.write)
          ..truncateSync(32 * 1024 * 1024)
          ..closeSync();
      }
      final peer = server.first;
      final sent = expectLater(
        sendBook(
          Uri.parse('http://127.0.0.1:${server.port}'),
          '01234567',
          source,
          file.filename,
          null,
          transport: client(),
          idleTimeout: const Duration(milliseconds: 500),
        ),
        throwsA(isA<TimeoutException>()),
      );
      final socket = await peer.timeout(const Duration(seconds: 5));
      addTearDown(socket.destroy);
      if (stage == 'body') {
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\nAdded ');
        await socket.flush();
      }
      await sent.timeout(const Duration(seconds: 5));
      // Only start reading after the timeout. A stuck request would still
      // hold the socket open, or finish writing the entire large file.
      final received = await socket
          .fold<int>(0, (sum, data) => sum + data.length)
          .timeout(const Duration(seconds: 5));
      expect(received, greaterThan(0));
      if (stage == 'upload') expect(received, lessThan(source.lengthSync()));
    });
  }

  Future<void> until(WidgetTester t, String text) async {
    for (var n = 0; n < 200 && find.text(text).evaluate().isEmpty; n++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.text(text), findsOneWidget);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String name) async {
    await t.ensureVisible(find.text(name));
    await t.pumpAndSettle();
    await t.tap(find.text(name));
    await t.pump();
  }

  Future<void> open(
    WidgetTester t,
    List<DesktopFile> files,
    Set<String> completed, {
    DesktopFile? original,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        theme: readerTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                completed.addAll(
                  await sendToDevice(
                    context,
                    manager,
                    files,
                    original: original,
                    transport: client,
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await press(t, 'Open');
    await t.pumpAndSettle();
  }

  Future<void> enter(WidgetTester t, String address, String pin) async {
    await t.enterText(find.byType(TextFormField).first, address);
    await t.enterText(find.byType(TextFormField).last, pin);
  }

  testWidgets('a new receiver can reconnect, recover from lockout and finish', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    t.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    int attempts = 0;
    late Receiver session;
    await t.pumpWidget(
      MaterialApp(
        theme: readerTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => Transfer(
                  shelf,
                  connect: (r) async {
                    session = r;
                    if (attempts++ == 0) throw const SocketException('Offline');
                    return 'http://192.168.1.100:50984';
                  },
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await press(t, 'Open');
    await t.pumpAndSettle();
    await press(t, 'Try again');
    await t.pumpAndSettle();
    expect(find.text('Device address'), findsOneWidget);
    final previous = session;
    session.attempts = 10;
    session.notify('Locked');
    await t.pumpAndSettle();
    await press(t, 'Start new transfer');
    await t.pumpAndSettle();
    expect(previous.closed, isTrue);
    expect(session.locked, isFalse);
    session.busy = true;
    session.notify('Receiving test');
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.byType(Transfer), findsOneWidget);
    session.busy = false;
    session.added = 1;
    session.notify('Added test');
    await t.pumpAndSettle();
    expect(find.text('1 added · 0 already in library'), findsOneWidget);
    await press(t, 'Done');
    await t.pumpAndSettle();
    expect(session.closed, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'compact sender shows selected files and validates before sending',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      t.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final result = <String>{};
      final books = [book('Night.txt', 'Night'), book('Day.txt', 'Day')];
      await open(t, books, result);
      await press(t, 'View all 2 books');
      await t.pumpAndSettle();
      expect(find.textContaining('Night.txt'), findsOneWidget);
      expect(find.textContaining('Day.txt'), findsOneWidget);
      await press(t, 'Back');
      await t.pumpAndSettle();
      await enter(t, 'http://203.0.113.8:8000', '12');
      await press(t, 'Send');
      await t.pumpAndSettle();
      expect(
        find.text('Enter the local IP shown in Mana Reader.'),
        findsOneWidget,
      );
      expect(find.textContaining('eight-digit transfer code'), findsOneWidget);
      await press(t, 'Cancel');
      await t.pumpAndSettle();
      expect(result, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('sender includes multi-GiB books in the transfer', (t) async {
    final result = <String>{};
    await open(t, [
      DesktopFile('archive.zip', (3 << 30) + 1, 1, 'test'),
    ], result);
    expect(find.textContaining('3.22 GB'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(find.text('Send'), findsOneWidget);
    await press(t, 'Cancel');
    await t.pumpAndSettle();
    expect(result, isEmpty);
  });

  testWidgets(
    'wrong address and redirect only receive an empty GET on each attempt',
    (t) async {
      final requests = <String>[];
      final headers = <String>[];
      final bodies = <String>[];
      var redirect = false;
      final server = (await t.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          requests.add('${request.method} ${request.uri}');
          headers.add(request.headers.toString().toLowerCase());
          bodies.add(await utf8.decodeStream(request));
          if (redirect && request.uri.path == '/') {
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set('Location', '/another');
          } else {
            request.response.headers.contentType = ContentType.html;
            request.response.write('<title>Mana Reader</title><p>Welcome</p>');
          }
          await request.response.close();
        });
        return server;
      }))!;
      addTearDown(() => server.close(force: true));
      final books = [book('one.txt', 'One'), book('two.txt', 'Two')];
      manager.resolve(books.first, labels, match: catalog);
      final completed = <String>{};
      await open(t, books, completed);
      await enter(t, 'http://127.0.0.1:${server.port}', '01234567');
      await press(t, 'Send');
      await until(t, 'Retry unsent');
      expect(find.textContaining('Couldn’t find Mana Reader'), findsOneWidget);
      redirect = true;
      await press(t, 'Retry unsent');
      await until(t, 'Retry unsent');
      expect(requests, ['GET /', 'GET /']);
      expect(bodies, ['', '']);
      for (final value in headers) {
        expect(value, isNot(contains('01234567')));
        expect(value, isNot(contains('one.txt')));
        expect(value, isNot(contains('x-code')));
        expect(value, isNot(contains('x-file')));
        expect(value, isNot(contains('x-series')));
        expect(value, isNot(contains('x-issue')));
        expect(value, isNot(contains('x-mana-catalog')));
      }
      expect(find.textContaining('2 still to send'), findsOneWidget);
      await press(t, 'Close');
      await t.pumpAndSettle();
      expect(completed, isEmpty);
    },
  );

  testWidgets(
    'Send checks private setup and routes a mixed selection on retry',
    (t) async {
      final url = (await t.runAsync(
        () => receiver.start(InternetAddress.loopbackIPv4),
      ))!;
      final first = book('Marked.txt', 'local private work');
      final second = book('General.txt', 'public work');
      manager.setPrivacy([first.path], private: true);
      final result = <String>{};
      await open(t, [first, second], result);
      await enter(t, url, receiver.code);
      await press(t, 'Send');
      await until(t, 'Retry unsent');
      expect(find.textContaining('set up Private library'), findsOneWidget);
      expect(shelf.books, isEmpty);
      await t.runAsync(() => PrivateAccess(shelf.root).create('980218'));
      await press(t, 'Retry unsent');
      await until(t, 'Done');
      await press(t, 'Done');
      await t.pumpAndSettle();
      expect(result, {first.stamp, second.stamp});
      expect(shelf.books.single.name, second.filename);
      expect(shelf.loadPrivateLibrary().books.single.name, first.filename);
    },
  );

  testWidgets('a legacy Reader upload page is checked once for two books', (
    t,
  ) async {
    final requests = <String>[];
    final server = (await t.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests.add('${request.method} ${await utf8.decodeStream(request)}');
        if (request.method == 'GET') {
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            '<title>Mana Reader</title><input id=pin inputmode=numeric>'
            '<input type=file multiple id=books>'
            "<script>const headers = {'X-Code':pin,'X-File':filename}</script>",
          );
        } else {
          request.response.write('Added book');
        }
        await request.response.close();
      });
      return server;
    }))!;
    addTearDown(() => server.close(force: true));
    final books = [book('one.txt', 'One'), book('two.txt', 'Two')];
    final completed = <String>{};
    await open(t, books, completed);
    await enter(t, 'http://127.0.0.1:${server.port}', '01234567');
    await press(t, 'Send');
    await until(t, 'Done');
    expect(requests, ['GET ', 'POST One', 'POST Two']);
    await press(t, 'Done');
    await t.pumpAndSettle();
    expect(completed, {books.first.stamp, books.last.stamp});
  });

  testWidgets(
    'mixed batch shows per-book results and retries only the failure',
    (t) async {
      final uploads = <String>[];
      final server = (await t.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          final response = request.response;
          if (request.method == 'GET') {
            response.headers.set('X-Mana-Receiver', '1');
          } else {
            final body = await utf8.decodeStream(request);
            uploads.add(body);
            if (body == 'two' && uploads.length == 2) {
              response.statusCode = 400;
              response.headers.set('X-Mana-Error', 'size');
            } else {
              response.write(
                body == 'three' ? 'Already in library' : 'Added $body',
              );
            }
          }
          await response.close();
        });
        return server;
      }))!;
      addTearDown(() => server.close(force: true));
      final books = [
        for (final name in ['one', 'two', 'three']) book('$name.txt', name),
      ];
      manager.resolve(books.first, labels, match: catalog);
      final result = <String>{};
      await open(t, books, result);
      await enter(t, 'http://127.0.0.1:${server.port}', '01234567');
      await press(t, 'Send');
      await until(t, 'Retry unsent');
      expect(find.text('Transfer complete'), findsNothing);
      expect(find.text('Transfer incomplete'), findsOneWidget);
      expect(
        find.text('1 sent · 1 already in library · 1 failed'),
        findsOneWidget,
      );
      expect(find.textContaining('rejected this file size'), findsOneWidget);
      expect(find.textContaining('skipped for 1 book'), findsOneWidget);
      await press(t, 'Review transfer results');
      await t.pumpAndSettle();
      expect(find.text('Sent'), findsOneWidget);
      expect(find.text('Already in library'), findsOneWidget);
      expect(find.text('Catalog details unavailable'), findsOneWidget);
      await press(t, 'Back');
      await t.pumpAndSettle();
      await press(t, 'Retry unsent');
      await until(t, 'Done');
      expect(uploads, ['one', 'two', 'three', 'two']);
      expect(find.text('2 sent · 1 already in library'), findsOneWidget);
      expect(find.textContaining('skipped for 1 book'), findsOneWidget);
      expect(find.text('Retry unsent'), findsNothing);
      await press(t, 'Done');
      await t.pumpAndSettle();
      expect(result, books.map((f) => f.stamp).toSet());
    },
  );

  testWidgets(
    'unrecognized POST reply stops the batch and keeps both choices',
    (t) async {
      final requests = <String>[];
      final server = (await t.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          requests.add(request.method);
          await request.drain<void>();
          if (request.method == 'GET') {
            request.response.headers.set('X-Mana-Receiver', '1');
          }
          request.response.write('<html>Welcome</html>');
          await request.response.close();
        });
        return server;
      }))!;
      addTearDown(() => server.close(force: true));
      final books = [book('one.txt', 'One'), book('two.txt', 'Two')];
      final completed = <String>{};
      await open(t, books, completed);
      await enter(t, 'http://127.0.0.1:${server.port}', '01234567');
      await press(t, 'Send');
      await until(t, 'Retry unsent');
      expect(requests, ['GET', 'POST']);
      expect(find.textContaining('2 still to send'), findsOneWidget);
      await press(t, 'Close');
      await t.pumpAndSettle();
      expect(completed, isEmpty);
    },
  );

  testWidgets('retry only missing books and keep delivered stamps after Back', (
    t,
  ) async {
    final url = (await t.runAsync(
      () => receiver.start(InternetAddress.loopbackIPv4),
    ))!;
    final first = book('test1.txt', 'Hello');
    final second = book('test2.txt', 'World');
    final hidden = File(second.path).renameSync('${second.path}.hidden');
    final result = <String>{};
    await open(t, [first, second], result);
    await enter(t, url, receiver.code);
    await press(t, 'Send');
    await until(t, 'Retry unsent');
    expect(receiver.added, 1);
    expect(find.textContaining('1 failed'), findsOneWidget);
    hidden.renameSync(second.path);
    await press(t, 'Retry unsent');
    await until(t, 'Done');
    expect(receiver.duplicates, 0);
    expect(receiver.added, 2);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(result, {first.stamp, second.stamp});
  });

  testWidgets(
    'wrong code retry sends exported bytes with original labels and stamp',
    (t) async {
      final url = (await t.runAsync(
        () => receiver.start(InternetAddress.loopbackIPv4),
      ))!;
      final source = book('original.txt', 'original bytes');
      final copy = book('tablet.txt', 'tablet bytes');
      manager.resolve(source, labels, match: catalog);
      final result = <String>{};
      await open(t, [copy], result, original: source);
      await press(t, 'tablet.txt');
      await t.pumpAndSettle();
      expect(find.textContaining('anilist.co · Drama'), findsOneWidget);
      await press(t, 'Back');
      await t.pumpAndSettle();
      await enter(
        t,
        url,
        receiver.code == '00000000' ? '11111111' : '00000000',
      );
      await press(t, 'Send');
      await until(t, 'Retry unsent');
      expect(
        t
            .widget<TextFormField>(find.byType(TextFormField).first)
            .controller!
            .text,
        url,
      );
      expect(
        t
            .widget<TextFormField>(find.byType(TextFormField).last)
            .controller!
            .text,
        isEmpty,
      );
      await t.enterText(find.byType(TextFormField).last, receiver.code);
      await press(t, 'Retry unsent');
      await until(t, 'Done');
      await press(t, 'Done');
      await t.pumpAndSettle();
      expect(result, {source.stamp});
      final received = shelf.books.single;
      expect(received.name, copy.filename);
      expect(received.series, labels.series);
      expect(received.labels(BookLabelKind.genre), catalog.genres);
      expect(File(received.path).readAsStringSync(), 'tablet bytes');
      expect(File(source.path).readAsStringSync(), 'original bytes');
    },
  );
}
