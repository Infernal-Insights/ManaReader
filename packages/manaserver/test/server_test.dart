import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mana_core/wifi_identity.dart';
import 'package:manaserver/admin.dart';
import 'package:manaserver/server.dart';
import 'package:manaserver/web.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

typedef Json = Map<String, dynamic>;

void main() {
  late Directory root, books, data;
  late HeadlessShelf server;
  late HttpClient anonymous;
  late Json identity;
  setUpAll(() => identity = jsonDecode(generateWifiIdentity()) as Json);
  HttpClient client({bool paired = false}) {
    final context = SecurityContext();
    if (paired) {
      context.useCertificateChainBytes(utf8.encode(identity['cert']));
      context.usePrivateKeyBytes(utf8.encode(identity['key']));
    }
    final client = HttpClient(context: context);
    client.findProxy = (_) => 'DIRECT';
    client.badCertificateCallback = (cert, host, port) =>
        host == '127.0.0.1' &&
        port == server.port &&
        sha256.convert(cert.der).toString() == server.pin;
    addTearDown(() => client.close(force: true));
    return client;
  }

  Future<({int code, String text})> call(
    HttpClient client,
    String path, [
    Json? body,
  ]) async {
    final request = await client.openUrl(
      body == null ? 'GET' : 'POST',
      Uri.parse('https://127.0.0.1:${server.port}$path'),
    );
    if (body != null) request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close().timeout(const Duration(seconds: 10));
    return (
      code: response.statusCode,
      text: await utf8.decoder.bind(response).join(),
    );
  }

  Future<HttpClient> pair() async {
    final invitation = server.invite();
    final reply = call(anonymous, '/pair', {'cert': identity['cert']});
    final pending = (await invitation)!;
    expect(server.approve(pending), isTrue);
    expect((await reply).code, 200);
    return client(paired: true);
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('manaserver-host-');
    books = root.createTempSync('public-');
    data = root.createTempSync('data-');
    server = await HeadlessShelf.start(library: books, data: data, port: 0);
    anonymous = client();
  });
  tearDown(() async {
    await server.close();
    await root.delete(recursive: true);
  });

  test(
    'Open pairing persists, keeps TLS and preserves reader permissions',
    () async {
      final body = {'cert': identity['cert'], 'name': 'Tablet'};
      expect(server.openPairing, isFalse);
      expect((await call(anonymous, '/pair-open', body)).code, 403);
      final pending = server.invite();
      server.setOpenPairing(true);
      expect(await pending, isNull);
      expect(() => server.invite(), throwsStateError);
      await server.close();
      server = await HeadlessShelf.start(library: books, data: data, port: 0);
      anonymous = client();
      expect(server.openPairing, isTrue);
      final status = jsonDecode((await call(anonymous, '/pair-ready')).text);
      expect(status['openPairing'], isTrue);
      expect(status['open'], isFalse);
      expect((await call(anonymous, '/pair', body)).code, 403);
      for (final bad in [
        {...body, 'cert': 'bad'},
        {...body, 'name': 'Bad\nname'},
        {...body, 'number': 'stale'},
        {...body, 'name': 'x' * 81},
      ]) {
        expect((await call(anonymous, '/pair-open', bad)).code, 400);
      }
      expect(server.devices, isEmpty);
      expect(
        (await call(anonymous, '/pair-open', {...body, 'private': true})).code,
        200,
      );
      expect(server.devices.single['name'], 'Tablet');
      expect(server.devices.single['private'], isFalse);
      expect((await call(anonymous, '/books')).code, 403);
      final reader = client(paired: true);
      expect((await call(reader, '/books')).code, 200);
      expect((await call(reader, '/private-books')).code, 403);
      final id = server.peers.single;
      server.sharing.update(id, label: 'Renamed', paused: true);
      expect((await call(anonymous, '/pair-open', body)).code, 403);
      expect((await call(reader, '/books')).code, 403);
      server.sharing.update(id, label: 'Renamed', private: true);
      expect((await call(anonymous, '/pair-open', body)).code, 200);
      expect(server.devices.single['name'], 'Renamed');
      expect(server.devices.single['private'], isTrue);
      expect(server.forget(id), isTrue);
      expect((await call(reader, '/books')).code, 403);
      expect((await call(anonymous, '/pair-open', body)).code, 200);
      expect((await call(reader, '/private-books')).code, 403);
      server.setOpenPairing(false);
      expect((await call(anonymous, '/pair-open', body)).code, 403);
      expect((await call(reader, '/books')).code, 200);
    },
  );

  test(
    'closed by default, rejected, expired and cancelled requests grant nothing',
    () async {
      expect(server.count, 0);
      expect((await call(anonymous, '/books')).code, 403);
      expect(
        (await call(anonymous, '/pair', {'cert': identity['cert']})).code,
        403,
      );
      expect(
        await server.invite(duration: const Duration(milliseconds: 15)),
        isNull,
      );
      final invitation = server.invite();
      expect((await call(anonymous, '/pair', {'cert': 'invalid'})).code, 400);
      final reply = call(anonymous, '/pair', {'cert': identity['cert']});
      final request = (await invitation)!;
      server.cancel();
      expect((await reply).code, 403);
      expect(server.approve(request), isFalse);
      expect(server.peers, isEmpty);
      expect(File(p.join(data.path, 'readers.json')).existsSync(), isFalse);
    },
  );

  test(
    'explicit public mount only, dot folders excluded and changed files rejected before rescanning',
    () async {
      final dir = books.createTempSync('nested-');
      final source = File(p.join(dir.path, 'Harbor v01.txt'))
        ..writeAsStringSync('title');
      File(p.join(books.path, '.hidden.cbz')).writeAsStringSync('ignored');
      final hidden = Directory(p.join(books.path, '.private'))..createSync();
      File(p.join(hidden.path, 'private.txt')).writeAsStringSync('ignored');
      if (!Platform.isWindows) {
        Link(p.join(books.path, 'linked.txt')).createSync(source.path);
        Link(p.join(books.path, 'traverse')).createSync(data.path);
      }
      await server.scan();
      expect(server.count, 1);
      final peer = await pair();
      final response = (await call(peer, '/books')).text;
      expect(response, isNot(contains(dir.path)));
      expect(response, isNot(contains('.hidden')));
      final id = jsonDecode(response)['books'].single['id'];
      expect(
        (await call(peer, '/file?id=../identity.json&offset=0')).code,
        404,
      );
      expect((await call(peer, '/private-books')).code, 403);
      expect((await call(peer, '/file?id=$id&offset=5')).code, 416);
      expect(await call(peer, '/file?id=$id&offset=2'), (
        code: 206,
        text: 'tle',
      ));
      source.writeAsStringSync('edited by the user');
      expect((await call(peer, '/state?id=$id')).code, 409);
      expect((await call(peer, '/file?id=$id&offset=0')).code, 409);
      await server.scan();
      expect((await call(peer, '/file?id=$id&offset=0')).code, 404);
      expect(server.forget(server.peers.single), isTrue);
      expect((await call(peer, '/books')).code, 403);
    },
  );

  test(
    'only checked reading fields persist and stale updates cannot overwrite progress',
    () async {
      File(p.join(books.path, 'A.txt')).writeAsStringSync('Test book.');
      await server.scan();
      final peer = await pair();
      final id = jsonDecode(
        (await call(peer, '/books')).text,
      )['books'].single['id'];
      final statePath = '/state?id=$id';
      final digest = jsonDecode((await call(peer, statePath)).text)['digest'];
      final state = {
        'count': 5,
        'index': 2,
        'opened': 14,
        'stars': 4,
        'favorite': true,
        'done': false,
        'unrelated': 'omit this',
      };
      final update = {'state': state, 'base': null, 'digest': digest};
      expect(
        (await call(peer, statePath, {
          ...update,
          'state': {...state, 'index': 90},
        })).code,
        400,
      );
      expect((await call(peer, statePath, update)).code, 200);
      expect((await call(peer, statePath, update)).code, 409);
      final stored = File(
        p.join(data.path, 'reading', '$digest.json'),
      ).readAsStringSync();
      expect(stored, isNot(contains('omit this')));
      expect(jsonDecode(stored)['index'], 2);
    },
  );

  test(
    'folder privacy is inherited and revokes every public route immediately',
    () async {
      final folder = Directory(p.join(books.path, 'personal', 'comics'))
        ..createSync(recursive: true);
      File(p.join(folder.path, 'Notes.txt')).writeAsStringSync('private');
      await server.scan();
      final reader = await pair();
      final id = jsonDecode(
        (await call(reader, '/books')).text,
      )['books'].single['id'];
      server.sharing.setFolder('books/personal', 'private');
      expect(server.count, 0);
      expect((await call(reader, '/books')).text, isNot(contains('Notes')));
      expect((await call(reader, '/private-books')).code, 403);
      for (final path in ['state', 'thumbnail', 'file']) {
        expect((await call(reader, '/$path?id=$id&offset=0')).code, 404);
      }
      expect(
        () => server.sharing.setFolder('books/personal/comics', 'public'),
        throwsFormatException,
      );
      final key = server.peers.single;
      server.sharing.update(key, label: 'Tablet', private: true);
      expect(
        (await call(reader, '/private-books')).text,
        contains('Notes.txt'),
      );
      expect((await call(reader, '/private-info?id=$id')).code, 200);
      expect(
        (await call(reader, '/private-file?id=$id&offset=2')).text,
        'ivate',
      );
      expect((await call(reader, '/file?id=$id&offset=0')).code, 404);
      server.sharing.setFolder('books', 'paused');
      expect((await call(reader, '/private-file?id=$id&offset=0')).code, 404);
      server.sharing.setFolder('books', 'public');
      expect(server.sharing.hidden, hasLength(1));
      server.sharing.update(key, label: 'Tablet');
      expect((await call(reader, '/private-info?id=$id')).code, 403);
      await server.close();
      server = await HeadlessShelf.start(library: books, data: data, port: 0);
      expect(server.count, 0);
      expect(server.sharing.hidden, hasLength(1));
      expect(server.sharing.name(key), 'Tablet');
      expect(server.sharing.sendsPrivate(key), isFalse);
      server.sharing.setFolder('books/personal', 'public');
      expect(server.count, 1);
      server.sharing.update(key, label: 'Tablet', paused: true);
      expect((await call(client(paired: true), '/books')).code, 403);
    },
  );

  test(
    'private delivery grants apply to whole branches and survive a restart',
    () async {
      void add(String path, String title) {
        final dir = Directory(p.join(books.path, path))
          ..createSync(recursive: true);
        File(p.join(dir.path, title)).writeAsStringSync('fixture');
      }

      add(p.join('Share', 'Volumes'), 'One.txt');
      add('Shared', 'Two.txt');
      await server.scan();
      final reader = await pair();
      final id = server.peers.single;
      server.sharing.setFolder('books', 'private');
      final one = server.sharing.hidden.values
          .firstWhere((b) => b.file.filename == 'One.txt')
          .id;
      final two = server.sharing.hidden.values
          .firstWhere((b) => b.file.filename == 'Two.txt')
          .id;
      void restrict(List<String> paths) => server.sharing.update(
        id,
        label: 'Guest',
        private: true,
        privateFolders: paths,
      );
      expect(() => restrict([]), throwsFormatException);
      expect(() => restrict(['books/unknown']), throwsFormatException);
      restrict(['books/Share']);
      final list = await call(reader, '/private-books');
      expect(list.text, contains('One.txt'));
      expect(list.text, isNot(contains('Two.txt')));
      expect((await call(reader, '/private-info?id=$one')).code, 200);
      expect((await call(reader, '/private-info?id=$two')).code, 404);
      expect((await call(reader, '/private-file?id=$two&offset=0')).code, 404);
      server.sharing.setFolder('books/Share', 'paused');
      expect((await call(reader, '/private-file?id=$one&offset=0')).code, 404);
      server.sharing.setFolder('books/Share', 'private');
      await server.close();
      server = await HeadlessShelf.start(library: books, data: data, port: 0);
      final restored = client(paired: true);
      expect((await call(restored, '/private-info?id=$one')).code, 200);
      expect((await call(restored, '/private-info?id=$two')).code, 404);
      restrict(['books/Shared']);
      expect((await call(restored, '/private-info?id=$one')).code, 404);
      expect((await call(restored, '/private-info?id=$two')).code, 200);
      server.sharing.setFolder('books', 'public');
      server.sharing.setFolder('books/Shared', 'private');
      expect((await call(restored, '/private-info?id=$two')).code, 200);
      server.sharing.update(id, label: 'Guest');
      expect((await call(restored, '/private-books')).code, 403);
    },
  );

  test(
    'overlapping state and books are refused before writing a key',
    () async {
      final nested = books.createTempSync('bad-');
      await expectLater(
        HeadlessShelf.start(library: books, data: nested, port: 0),
        throwsFormatException,
      );
      expect(nested.listSync(), isEmpty);
    },
  );

  test(
    'local CLI health, closed admin connection, pairing and revocation',
    () async {
      // Use an ephemeral loopback socket on Windows. Production binds only a Unix socket.
      final address = Platform.isWindows
          ? InternetAddress.loopbackIPv4
          : InternetAddress(
              p.join(root.path, 'ctl'),
              type: InternetAddressType.unix,
            );
      final listener = await ServerSocket.bind(address, 0);
      int? models = 0;
      final web = await WebConsole.start(
        server,
        assets: Directory('web'),
        port: 0,
        ollamaModels: () async => models,
      );
      addTearDown(web.close);
      listener.listen(
        (socket) => unawaited(serveAdmin(socket, server, web: web)),
      );
      addTearDown(listener.close);
      final port = Platform.isWindows ? listener.port : 0;
      Future<Socket> open(String line) async {
        final socket = await Socket.connect(address, port);
        socket.writeln(line);
        return socket;
      }

      Future<String> run(String line) async {
        final socket = await open(line);
        try {
          return await utf8.decoder.bind(socket).join();
        } finally {
          socket.destroy();
        }
      }

      expect(await run('health'), contains('0 books'));
      expect(
        await run('status'),
        contains('Ollama connected. Local models: 0.'),
      );
      models = null;
      expect(await run('health'), startsWith('ERROR Ollama unavailable.'));
      models = 2;
      expect(await run('health'), startsWith('Mana Server'));
      expect(await run('status'), contains('Local models: 2.'));
      expect(await run('pairing open'), contains('Open pairing enabled'));
      expect(await run('status'), contains('Pairing: Open'));
      expect(await run('pair'), contains('Open pairing is on'));
      expect(await run('pairing approval'), contains('require approval'));
      expect(server.openPairing, isFalse);
      final first = await open('pair');
      await first.first;
      first.destroy();
      for (int i = 0; i < 100 && server.pairing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(server.pairing, isFalse);
      final socket = await open('pair');
      final lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );
      expect(await lines.moveNext(), isTrue);
      expect(lines.current, startsWith('Waiting'));
      final reply = call(anonymous, '/pair', {'cert': identity['cert']});
      expect(await lines.moveNext(), isTrue);
      expect(lines.current, startsWith('COMPARE '));
      socket.writeln('approve');
      expect(await lines.moveNext(), isTrue);
      expect(lines.current, startsWith('Paired '));
      expect((await reply).code, 200);
      await lines.cancel();
      socket.destroy();
      final id = server.peers.single;
      expect(await run('status'), contains(id));
      expect(await run('forget $id'), contains('removed'));
      expect(server.peers, isEmpty);
    },
  );
}
