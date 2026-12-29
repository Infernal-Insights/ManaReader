import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:manaserver/connections.dart';
import 'package:manaserver/library.dart';
import 'package:manaserver/server.dart';
import 'package:manaserver/web.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root, data, books;
  late HeadlessShelf host;
  late HttpClient client;
  late WebConsole web;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('manaserver-web-');
    data = root.createTempSync('state');
    books = root.createTempSync('books');
    host = await HeadlessShelf.start(library: books, data: data, port: 0);
    web = await WebConsole.start(
      host,
      assets: Directory('web'),
      ollamaModels: () async => 0,
      port: 0,
      advertise: '192.168.1.20',
      readerPort: 49738,
    );
    client = HttpClient(context: SecurityContext());
    client.findProxy = (_) => 'DIRECT';
    client.badCertificateCallback = (cert, address, port) =>
        address == '127.0.0.1' &&
        port == web.port &&
        sha256.convert(cert.der).toString() == web.certificatePin;
  });
  tearDown(() async {
    client.close(force: true);
    await web.close();
    await host.close();
    await root.delete(recursive: true);
  });

  Future<Json> api(
    String action, {
    String? token,
    Json args = const {},
    int status = 200,
    String? origin,
    bool header = true,
  }) async {
    final url = Uri.https('127.0.0.1:${web.port}', '/api/$action');
    final req = await client.postUrl(url);
    req.headers.contentType = ContentType.json;
    if (token != null) req.headers.set('Authorization', 'Bearer $token');
    if (header) req.headers.set('X-ManaServer', '1');
    req.headers.set('Origin', origin ?? url.origin);
    final bytes = utf8.encode(jsonEncode(args));
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(const Duration(seconds: 10));
    expect(res.statusCode, status, reason: action);
    expect(res.headers.value('cache-control'), 'no-store');
    expect(res.headers.value('set-cookie'), isNull);
    return jsonDecode(await utf8.decoder.bind(res).join()) as Json;
  }

  Future<String> login([String? input]) async {
    final result = await api('login', args: {'code': input ?? web.issueCode()});
    return result['token'];
  }

  test(
    'only a signed-in administrator can change the current pairing mode',
    () async {
      final token = await login();
      final before = await api('status', token: token);
      expect(before['openPairing'], isFalse);
      final args = {'enabled': true, 'revision': before['revision']};
      await api('openPairing', args: args, status: 401);
      expect(host.openPairing, isFalse);
      await api('pair', token: token);
      final opened = await api('openPairing', args: args, token: token);
      expect(opened['openPairing'], isTrue);
      expect(host.inviting, isFalse);
      final fresh = await api(
        'session',
        token: token,
        args: {'devices': true, 'revision': before['revision']},
      );
      expect(fresh['openPairing'], isTrue);
      expect(
        await api(
          'session',
          token: token,
          args: {'devices': true, 'revision': fresh['revision']},
        ),
        isEmpty,
      );
      await api('pair', token: token, status: 409);
      await api('status', status: 401);
      await api('openPairing', args: args, token: token, status: 409);
      final closed = await api(
        'openPairing',
        token: token,
        args: {'enabled': false, 'revision': opened['revision']},
      );
      expect(closed['openPairing'], isFalse);
      expect((await api('pair', token: token))['active'], true);
    },
  );

  void noStoredSecrets(List<String> values) {
    for (final file in data.listSync(recursive: true).whereType<File>()) {
      final contents = file.readAsStringSync();
      for (final value in values) {
        expect(contents.contains(value), isFalse);
      }
    }
  }

  test(
    'Ollama status is admin-only and distinguishes zero models from downtime',
    () async {
      await api('ollama', status: 401);
      expect(await api('ollama', token: await login()), {'models': 0});
      await web.close();
      web = await WebConsole.start(
        host,
        assets: Directory('web'),
        port: 0,
        ollamaModels: () async => null,
      );
      expect(await api('ollama', token: await login()), {'models': null});
    },
  );

  test('the web certificate is independent and survives restarts', () async {
    final readerPin = host.pin, pin = web.certificatePin;
    expect(pin, isNotNull);
    expect(pin, isNot(readerPin));
    final token = await login();
    await web.close();
    web = await WebConsole.start(
      host,
      assets: Directory('web'),
      port: 0,
      ollamaModels: () async => null,
    );
    expect(web.certificatePin, pin);
    expect(host.pin, readerPin);
    await api('status', token: token, status: 401);
    expect((await api('status', token: await login()))['total'], 0);
  });

  test('sign-in is one use, limited, origin checked and revocable', () async {
    await api('status', status: 401);
    final first = web.issueCode();
    await api(
      'login',
      args: {'code': first},
      origin: 'https://unrelated.invalid',
      status: 403,
    );
    await api('login', args: {'code': first}, header: false, status: 403);
    final token = await login(first.toLowerCase());
    await api('login', args: {'code': first}, status: 401);
    final limited = web.issueCode();
    for (var i = 0; i < 5; i++) {
      await api('login', args: {'code': 'incorrect'}, status: 401);
    }
    await api('login', args: {'code': limited}, status: 401);
    expect((await api('status', token: token))['total'], 0);
    final code = (await api('link', token: token))['code'] as String;
    final second = await login(code);
    await api('logout', token: token);
    await api('status', token: token, status: 401);
    await api('status', token: second);
    web.lock();
    await api('status', token: second, status: 401);
    noStoredSecrets([first, token, code, second]);
  });

  test(
    'owners can cancel links and sign out another browser without exposing its token',
    () async {
      final first = await login(), second = await login();
      final result = await api('status', token: first);
      final browsers = result['browsers'] as List;
      expect(browsers, hasLength(2));
      expect(jsonEncode(result), isNot(contains(second)));
      final other = browsers.singleWhere((b) => !b['current'])['id'];
      final link = await api('link', token: second);
      await api('cancelLink', token: first, args: {'issue': link['issue']});
      expect(
        (await api(
          'linkStatus',
          token: second,
          args: {'issue': link['issue']},
        ))['seconds'],
        greaterThan(0),
      );
      await api('cancelLink', token: second, args: {'issue': link['issue']});
      await api('login', args: {'code': link['code']}, status: 401);
      final outstanding = await api('link', token: second);
      await api('endBrowser', token: first, args: {'id': other});
      await api('status', token: second, status: 401);
      await api('login', args: {'code': outstanding['code']}, status: 401);
      expect((await api('status', token: first))['browsers'], hasLength(1));
      final own = await api('link', token: first);
      await api('logout', token: first);
      await api('login', args: {'code': own['code']}, status: 401);
    },
  );

  test('only the initiating browser can manage an invitation', () async {
    final first = await login(), other = await login();
    final pairing = await api('pair', token: first);
    expect(pairing['endpoint'], '192.168.1.20:49738');
    final qr = pairing['qr'] as List;
    expect(qr.length, greaterThan(20));
    expect(qr, everyElement(hasLength(qr.length)));
    expect((await api('pending', token: other))['busy'], true);
    await api('pair', token: other, status: 409);
    await api('cancel', token: other);
    expect(host.inviting, true);
    await api(
      'approve',
      token: other,
      args: {'id': 'none', 'name': 'Other'},
      status: 409,
    );
    await api('logout', token: first);
    expect(host.inviting, false);
    await api('pair', token: other);
    web.lock();
    expect(host.inviting, false);
    noStoredSecrets([first, other, ...qr.cast<String>()]);
  });

  test(
    'admin sees private books, rejects traversal and stale access changes',
    () async {
      final token = await login();
      for (final name in ['../escape', r'..\other', '.hidden', 'a/b']) {
        await api(
          'createFolder',
          token: token,
          args: {'name': name, 'private': true},
          status: 409,
        );
      }
      final result = await api(
        'createFolder',
        token: token,
        args: {'name': 'Trips', 'private': true},
      );
      final path = 'private-downloads/Trips';
      expect(
        (result['folders'] as List).singleWhere(
          (f) => f['path'] == path,
        )['scope'],
        'private',
      );
      await api(
        'createFolder',
        token: token,
        args: {'name': 'Trips', 'private': true},
        status: 409,
      );
      File(
        p.join(host.destination(true, 'Trips').path, 'Map.txt'),
      ).writeAsStringSync('fixture');
      final scanned = await api('scan', token: token);
      expect(scanned['private'], 1);
      expect(host.count, 0);
      expect(
        (await api('books', token: token, args: {'scope': 'public'}))['count'],
        0,
      );
      expect(
        (await api(
          'books',
          token: token,
          args: {'scope': 'private', 'search': 'map'},
        ))['count'],
        1,
      );
      await api(
        'folder',
        token: token,
        args: {'path': path, 'scope': 'paused', 'revision': result['revision']},
        status: 409,
      );
      await api(
        'folder',
        token: token,
        args: {
          'path': path,
          'scope': 'public',
          'revision': scanned['revision'],
        },
        status: 400,
      );
      await api(
        'folder',
        token: token,
        args: {
          'path': path,
          'scope': 'paused',
          'revision': scanned['revision'],
        },
      );
      expect(() => host.destination(true, 'Trips'), throwsFormatException);
      expect(host.sharing.hidden, isEmpty);
      expect(books.listSync(), isEmpty);
    },
  );

  test(
    'Komga downloads into a private folder without overwrites or stored secrets',
    () async {
      const secret = 'test-key-for-a-mock';
      final sources = Connections(
        host,
        makeClient: (feed) => MockClient((req) async {
          expect(feed, false);
          expect(req.headers['X-API-Key'], secret);
          expect(req.followRedirects, false);
          if (req.url.path == '/api/v1/books/list') {
            return http.Response(
              jsonEncode({
                'content': [
                  {'id': 'leaf', 'name': 'Leaf.txt'},
                ],
                'last': true,
              }),
              200,
            );
          }
          expect(req.url.path, '/api/v1/books/leaf/file');
          return http.Response('fixture', 200);
        }),
      );
      addTearDown(sources.close);
      await host.createDestination(true, 'Travel');
      Future<Json> run(String action, [Json args = const {}]) =>
          sources.run({'kind': 'komga', 'action': action, ...args});
      final listing = await run('connect', {
        'address': 'https://example.org',
        'password': secret,
      });
      expect(listing['count'], 1);
      expect(jsonEncode(listing), isNot(contains(secret)));
      final args = {
        'index': 0,
        'version': listing['version'],
        'private': true,
        'folder': 'Travel',
      };
      final denied = throwsA(isA<Notice>());
      await expectLater(run('download', {...args, 'version': 0}), denied);
      await expectLater(
        run('download', {...args, 'folder': '../books'}),
        denied,
      );
      await run('download', args);
      expect(host.sharing.hidden.values.single.file.filename, 'Leaf.txt');
      expect(host.count, 0);
      expect(books.listSync(), isEmpty);
      await expectLater(run('download', args), denied);
      await run('disconnect');
      await expectLater(run('view'), denied);
      noStoredSecrets([secret]);
    },
  );

  test('WebDAV ignores other origins and qBittorrent is read only', () async {
    const cookie = 'SID=mock-session';
    final sources = Connections(
      host,
      makeClient: (_) => MockClient((req) async {
        if (req.method == 'PROPFIND') {
          return http.Response(
            '<multistatus><response><href>/dav/One.cbz</href></response>'
            '<response><href>https://other.example/Two.cbz</href></response></multistatus>',
            207,
          );
        }
        if (req.url.path == '/api/v2/auth/login') {
          return http.Response(
            'Ok.',
            200,
            headers: {'set-cookie': '$cookie; HttpOnly'},
          );
        }
        expect(req.url.queryParameters['filter'], 'completed');
        expect(req.headers['Cookie'], cookie);
        return http.Response(
          '[{"name":"Done","progress":1},{"name":"Part","progress":0.5}]',
          200,
        );
      }),
    );
    addTearDown(sources.close);
    final dav = await sources.run({
      'action': 'connect',
      'kind': 'webdav',
      'address': 'https://example.org/dav/',
    });
    expect(dav['count'], 1);
    expect(dav['items'][0]['name'], 'One.cbz');
    const kind = 'qbittorrent';
    final qb = await sources.run({
      'action': 'connect',
      'kind': kind,
      'address': 'https://example.org',
      'username': 'mock-user',
      'password': 'mock-password',
    });
    expect(qb['count'], 1);
    expect(qb['items'][0]['name'], 'Done');
    await expectLater(
      sources.run({
        'kind': kind,
        'action': 'download',
        'version': qb['version'],
        'index': 0,
        'private': false,
      }),
      throwsA(isA<Notice>()),
    );
    sources.close();
    expect(sources.status, isEmpty);
    noStoredSecrets([cookie, 'mock-password']);
  });

  test(
    'series grouping respects folder and privacy filters before picking a cover',
    () async {
      final token = await login();
      for (final path in [
        'Series v10.cbz',
        'Series v2.cbz',
        'Series v3.txt',
        'Next.txt',
        'extra/Series v1.cbz',
      ]) {
        File(p.join(books.path, path))
          ..createSync(recursive: true)
          ..writeAsStringSync('fixture');
      }
      await host.scan();
      host.sharing.setFolder('books/extra', 'private');
      Future<Json> list(Json options) =>
          api('books', token: token, args: {'scope': 'public', ...options});
      final all = await list({'group': true});
      expect(all['count'], 2);
      final group = (all['items'] as List).last;
      expect(group['name'], 'Series v2.cbz');
      expect(group['volumes'], 3);
      final single = await list({'group': true, 'search': 'v10'});
      expect(single['count'], 1);
      expect(single['items'][0]['volumes'], 3);
      final rows = await list({'series': group['seriesKey']});
      expect(
        [for (final row in rows['items']) row['name']],
        ['Series v2.cbz', 'Series v3.txt', 'Series v10.cbz'],
      );
      final hidden = await list({
        'group': true,
        'scope': 'private',
        'folder': 'books/extra',
      });
      expect(hidden['items'][0]['volumes'], 1);
      expect(hidden['items'][0]['name'], 'Series v1.cbz');
      expect(
        (await list({
          'group': true,
          'scope': 'public',
          'folder': 'books/extra',
        }))['count'],
        0,
      );
    },
  );

  test('OPDS and RSS list supported public books and ignore local links', () async {
    final sources = Connections(
      host,
      makeClient: (feed) => MockClient((req) async {
        expect(feed, true);
        expect(req.url.host, 'catalog.example.org');
        expect(req.followRedirects, false);
        expect(req.headers.containsKey('Authorization'), false);
        final body = switch (req.url.path) {
          '/opds' =>
            '<feed><entry><title>One</title>'
                '<link rel="http://opds-spec.org/acquisition/open-access" type="text/plain" href="/one"/>'
                '</entry><entry><title>Skip</title>'
                '<link rel="http://opds-spec.org/acquisition" href="https://127.0.0.1/two.txt"/>'
                '</entry></feed>',
          '/rss' =>
            '<rss><channel><item><title>Story</title>'
                '<enclosure url="/story.txt"/></item></channel></rss>',
          '/one' => 'synthetic fixture',
          _ => throw StateError('Unexpected request'),
        };
        return http.Response(body, 200);
      }),
    );
    addTearDown(sources.close);
    final catalog = await sources.run({
      'kind': 'opds',
      'action': 'connect',
      'address': 'https://catalog.example.org/opds',
    });
    expect(catalog['count'], 1);
    expect(catalog['items'][0]['name'], 'One.txt');
    await sources.run({
      'kind': 'opds',
      'action': 'download',
      'version': catalog['version'],
      'index': 0,
      'private': false,
    });
    expect(host.sharing.visible.values.single.file.filename, 'One.txt');
    final feed = await sources.run({
      'kind': 'feed',
      'action': 'connect',
      'address': 'https://catalog.example.org/rss',
    });
    expect(feed['items'][0]['name'], 'Story.txt');
    expect(host.sharing.hidden, isEmpty);
    for (final pair in [
      ('feed', 'https://127.0.0.1/feed'),
      ('opds', 'http://catalog.example.org/opds'),
      ('sftp', 'sftp://server.example.org/downloads'),
      ('webdav', 'https://user:password@server.example.org'),
    ]) {
      await expectLater(
        sources.run({'kind': pair.$1, 'action': 'connect', 'address': pair.$2}),
        throwsA(isA<Notice>()),
      );
    }
  });

  test(
    'a paused destination prevents publishing an in-flight transfer',
    () async {
      final sources = Connections(
        host,
        makeClient: (_) => MockClient((req) async {
          if (req.method == 'PROPFIND') {
            return http.Response(
              '<multistatus><response><href>/dav/Note.txt</href></response></multistatus>',
              207,
            );
          }
          host.sharing.setFolder('downloads', 'paused');
          return http.Response('synthetic fixture', 200);
        }),
      );
      addTearDown(sources.close);
      final listing = await sources.run({
        'kind': 'webdav',
        'action': 'connect',
        'address': 'https://dav.example.org/dav/',
      });
      await expectLater(
        sources.run({
          'kind': 'webdav',
          'action': 'download',
          'version': listing['version'],
          'index': 0,
          'private': false,
        }),
        throwsA(isA<Notice>()),
      );
      expect(Directory(p.join(data.path, 'downloads')).listSync(), isEmpty);
      expect(host.count, 0);
    },
  );

  test(
    'queued imports stay private, skip existing files and discard cancelled staging',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      final clients = Connections(
        host,
        makeClient: (_) => MockClient((req) async {
          if (req.method == 'PROPFIND') {
            final rows = [
              for (final file in ['A', 'B', 'C'])
                '<response><href>/dav/$file.txt</href></response>',
            ].join();
            return http.Response('<multistatus>$rows</multistatus>', 207);
          }
          if (req.url.path.endsWith('C.txt')) {
            started.complete();
            await release.future;
          }
          return http.Response('fixture', 200);
        }),
      );
      addTearDown(clients.close);
      final listing = await clients.run({
        'kind': 'webdav',
        'action': 'connect',
        'address': 'https://dav.example.org/dav/',
      });
      await host.createDestination(false, 'Later');
      host.sharing.setFolder('downloads/Later', 'private');
      Future<Json> start(List<int> indices, {String mount = 'downloads'}) =>
          clients.run({
            'kind': 'webdav',
            'action': 'enqueue',
            'version': listing['version'],
            'private': true,
            'mount': mount,
            'folder': 'Later',
            'indices': indices,
          });
      Future<void> finish() async {
        for (var i = 0; i < 200 && clients.progress!['running'] == true; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(clients.progress!['running'], false);
      }

      final denied = throwsA(isA<Notice>());
      await expectLater(start([1, 1]), denied);
      await expectLater(start([1], mount: 'books'), denied);
      final dir = host.destination(true, 'Later', 'downloads');
      File(p.join(dir.path, 'A.txt')).writeAsStringSync('original');
      await start([0, 1]);
      await finish();
      expect(
        [for (final row in clients.progress!['items']) row['status']],
        ['failed', 'saved'],
      );
      expect(File(p.join(dir.path, 'A.txt')).readAsStringSync(), 'original');
      expect(host.sharing.hidden.length, 2);
      expect(host.count, 0);
      final second = await start([2, 1]);
      await started.future.timeout(const Duration(seconds: 5));
      await expectLater(start([0]), denied);
      clients.stopImport(second['id']);
      release.complete();
      await finish();
      expect(
        [for (final row in clients.progress!['items']) row['status']],
        ['cancelled', 'cancelled'],
      );
      expect(dir.listSync(), hasLength(2));
      clients.stopImport(second['id']);
      expect(clients.progress, isNull);
    },
  );

  test('making a private folder public needs fresh confirmation', () async {
    final token = await login();
    host.sharing.setFolder('books', 'private');
    final args = {
      'path': 'books',
      'scope': 'public',
      'revision': host.sharing.revision,
    };
    await api('folder', token: token, args: args, status: 409);
    expect(host.sharing.folders['books']!['scope'], 'private');
    await api('folder', token: token, args: {...args, 'confirmPublic': true});
    expect(host.sharing.folders['books']!['scope'], 'public');
    await api(
      'folder',
      token: token,
      args: {...args, 'confirmPublic': true},
      status: 409,
    );
  });
}
