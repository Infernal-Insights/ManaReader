// Browser smoke test. All listeners are loopback-only, and the code is sent
// to the child over stdin instead of a command line or a file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:manaserver/connections.dart';
import 'package:manaserver/server.dart';
import 'package:manaserver/web.dart';
import 'package:mana_core/wifi_identity.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final temp = Directory.systemTemp.createTempSync('mana-web-smoke-');
  final root = Directory(p.join(temp.path, 'books'))..createSync();
  final sub = Directory(p.join(root.path, 'Stories', 'Leaf'))
    ..createSync(recursive: true);
  final state = temp.createTempSync('data');
  final assets = temp.createTempSync('web');
  final project = File.fromUri(Platform.script).parent.parent.parent.parent;
  for (final name in WebConsole.files.values) {
    final path = switch (p.extension(name)) {
      '.ttf' => p.join('assets', 'fonts'),
      '.png' => 'assets',
      _ => p.join('packages', 'manaserver', 'web'),
    };
    File(p.join(project.path, path, name)).copySync(p.join(assets.path, name));
  }
  final logo = File(p.join(assets.path, 'manaserver.png')).readAsBytesSync();
  final fixture = Archive()
    ..addFile(ArchiveFile('cover.png', logo.length, logo));
  final bytes = ZipEncoder().encode(fixture);
  for (final number in [10, 2]) {
    File(p.join(sub.path, 'Birch & Ash v$number.cbz')).writeAsBytesSync(bytes);
  }
  final hidden = temp.createTempSync('private');
  File(p.join(hidden.path, 'Cedar.txt')).writeAsStringSync('smoke');
  final host = await HeadlessShelf.start(
    library: root,
    privateLibrary: hidden,
    data: state,
    port: 0,
  );
  final web = await WebConsole.start(
    host,
    assets: assets,
    ollamaModels: () async => 0,
    port: 0,
    advertise: '192.168.1.10',
    connections: (shelf) => Connections(
      shelf,
      makeClient: (_) => MockClient((req) async {
        if (req.url.host == 'dav.example.org' &&
            req.headers.containsKey('Authorization')) {
          if (req.method == 'PROPFIND' && req.url.path == '/archive/') {
            return http.Response(
              '<multistatus><response><href>/archive/Journal.txt</href></response>'
              '<response><href>/archive/Journal%20v2.txt</href></response></multistatus>',
              207,
            );
          }
          if (req.method == 'GET' &&
              req.url.path.startsWith('/archive/Journal')) {
            await Future<void>.delayed(const Duration(milliseconds: 650));
            return http.Response('smoke', 200);
          }
        }
        return http.Response('', 403);
      }),
    ),
  );
  final process = await Process.start('node', [
    p.join(project.path, 'tool', 'test-headless-web.cjs'),
  ]);
  final errors = stderr.addStream(process.stderr);
  final output = stdout.addStream(process.stdout);
  process.stdin.writeln(
    jsonEncode({
      'url': 'https://127.0.0.1:${web.port}',
      'code': web.issueCode(),
      'pin': host.pin,
      'reader': 'https://127.0.0.1:${host.port}',
      'cert': jsonDecode(generateWifiIdentity())['cert'],
    }),
  );
  await process.stdin.close();
  try {
    exitCode = await process.exitCode.timeout(
      const Duration(minutes: 2),
      onTimeout: () {
        process.kill();
        return 1;
      },
    );
    await Future.wait([errors, output]);
  } finally {
    await web.close();
    await host.close();
    await temp.delete(recursive: true);
  }
}
