import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/claude_batch.dart';
import 'package:mana_reader/organizer.dart';

const example = [
  {'id': 0, 'series': '星の漫画', 'issue': 'Vol. 2.5'},
  {'id': 1, 'series': 'Waves', 'issue': ''},
];

class _Loopback extends HttpOverrides {}

Future<(int, String)> _send(
  ClaudeBatch batch, {
  String path = '/batch',
  String? body,
  String? token,
  String? host,
  String? origin,
}) => HttpOverrides.runWithHttpOverrides(() async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final parts = batch.code.split('.');
    final request = await client.openUrl(
      body == null ? 'GET' : 'POST',
      Uri.http('127.0.0.1:${parts.first}', path),
    );
    request.headers.set('Authorization', 'Bearer ${token ?? parts.last}');
    if (host != null) request.headers.set('Host', host);
    if (origin != null) request.headers.set('Origin', origin);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(body));
    }
    final response = await request.close();
    return (response.statusCode, await utf8.decoder.bind(response).join());
  } finally {
    client.close(force: true);
  }
}, _Loopback());

bool _hasNode() {
  try {
    return Process.runSync('node', ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

Future<void> _checkReleased(int port) async {
  // Test directly that the port was released without sending the old code
  // to whichever application next starts listening at this address.
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  await socket.close();
}

void main() {
  final prompt = makePrompt(defaultPrompt, ['星の漫画 v02.5.cbz', 'Waves.epub']);

  test('Only the authorized loopback client can read a Claude batch', () async {
    final batch = await ClaudeBatch.open(prompt, example.length);
    addTearDown(batch.close);
    final other = await ClaudeBatch.open('Different selection', 1);
    addTearDown(other.close);
    expect(batch.code, matches(RegExp(r'^4952[0-9]\.[0-9a-f]{64}$')));
    expect(batch.instructions, contains(batch.code));
    expect(batch.instructions, isNot(contains('Waves')));
    expect((await _send(batch, token: other.code.split('.').last)).$1, 403);
    expect((await _send(batch, origin: 'https://example.org')).$1, 403);
    expect((await _send(batch, host: 'example.org')).$1, 403);
    expect((await _send(batch, path: '/files')).$1, 404);
    expect(
      (await _send(batch, path: '/suggestions', body: jsonEncode(example))).$1,
      404,
    );
    final (status, text) = await _send(batch);
    expect(status, 200);
    expect(jsonDecode(text), {'prompt': prompt});
  });

  test(
    'Invalid or incomplete suggestions leave the batch open for a retry',
    () async {
      final batch = await ClaudeBatch.open(prompt, example.length);
      addTearDown(batch.close);
      final port = int.parse(batch.code.split('.').first);
      expect((await _send(batch)).$1, 200);
      // The server can close the connection early for oversized uploads.
      try {
        final (status, _) = await _send(
          batch,
          path: '/suggestions',
          body: ' ' * 33000,
        );
        expect(status, anyOf(400, 413));
      } on HttpException catch (error) {
        expect(error.message, contains('Connection closed'));
      }
      for (final invalid in [
        'not JSON',
        jsonEncode([example.first]),
        jsonEncode([example.first, example.first]),
        jsonEncode([
          example.first,
          {...example.last, 'id': 2},
        ]),
        jsonEncode([
          example.first,
          {...example.last, 'approve': true},
        ]),
      ]) {
        final (status, body) = await _send(
          batch,
          path: '/suggestions',
          body: invalid,
        );
        expect(status, 400);
        expect(body, isEmpty);
      }
      final data = jsonEncode(example);
      expect((await _send(batch, path: '/suggestions', body: data)).$1, 200);
      expect(await batch.reply, data);
      await _checkReleased(port);
    },
  );

  test(
    'Expiry and cancellation release the listener and never produce a reply',
    () async {
      final expired = await ClaudeBatch.open(
        prompt,
        example.length,
        duration: const Duration(milliseconds: 50),
      );
      addTearDown(expired.close);
      final port = int.parse(expired.code.split('.').first);
      expect(await expired.reply.timeout(const Duration(seconds: 3)), isNull);
      await _checkReleased(port);
      final cancelled = await ClaudeBatch.open(prompt, example.length);
      cancelled.close();
      cancelled.close();
      expect(await cancelled.reply, isNull);
      await expectLater(ClaudeBatch.open(prompt, 0), throwsFormatException);
      await expectLater(
        ClaudeBatch.open(prompt, batchSize + 1),
        throwsFormatException,
      );
      await expectLater(
        ClaudeBatch.open('星' * 17000, 1),
        throwsFormatException,
      );
    },
  );

  test(
    'Desktop extension returns a real MCP batch to the Dart listener',
    () async {
      final batch = await ClaudeBatch.open(prompt, example.length);
      addTearDown(batch.close);
      final child = await Process.start('node', [
        'claude_extension/server.cjs',
      ]);
      addTearDown(() {
        child.kill();
      });
      final replies = StreamIterator(
        child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      addTearDown(replies.cancel);
      var nextId = 0;
      Future<dynamic> send(String method, Map<String, dynamic> params) async {
        final id = ++nextId;
        child.stdin.writeln(
          jsonEncode({
            'jsonrpc': '2.0',
            'method': method,
            'id': id,
            'params': params,
          }),
        );
        await child.stdin.flush();
        expect(
          await replies.moveNext().timeout(const Duration(seconds: 8)),
          isTrue,
        );
        final response = jsonDecode(replies.current);
        expect(response['id'], id);
        expect(response['error'], isNull);
        expect(response['result']['isError'], isNot(true));
        return response['result'];
      }

      final init = await send('initialize', {
        'protocolVersion': '2025-11-25',
        'capabilities': {},
        'clientInfo': {'name': 'test', 'version': '1'},
      });
      expect(init['serverInfo']['name'], 'manaserver');
      child.stdin.writeln(
        jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
      );
      final result = await send('tools/call', {
        'name': 'get_manaserver_batch',
        'arguments': {'code': batch.code},
      });
      expect(result['content'][0]['text'], contains(prompt));
      expect(result['content'][0]['text'], isNot(contains(batch.code)));
      await send('tools/call', {
        'name': 'submit_manaserver_suggestions',
        'arguments': {'code': batch.code, 'suggestions': example},
      });
      expect(jsonDecode((await batch.reply)!), example);
      await child.stdin.close();
      expect(await child.exitCode.timeout(const Duration(seconds: 4)), 0);
    },
    skip: !_hasNode(),
  );
}
