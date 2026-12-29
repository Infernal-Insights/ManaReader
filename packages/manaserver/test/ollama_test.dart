import 'dart:io';

import 'package:manaserver/ollama.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late Ollama ollama;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    ollama = Ollama('http://127.0.0.1:${server.port}');
  });

  tearDown(() => server.close(force: true));

  test('probes only the local model list and accepts a fresh volume', () async {
    var requests = 0;
    server.listen((req) async {
      expect(req.method, 'GET');
      expect(req.uri.toString(), '/api/tags');
      expect(req.headers.value(HttpHeaders.authorizationHeader), isNull);
      expect(await req.isEmpty, isTrue);
      req.response.write(
        requests++ == 0 ? '{"models":[]}' : '{"models":[{"name":"local"}]}',
      );
      await req.response.close();
    });
    expect(await ollama.modelCount(), 0);
    expect(await ollama.modelCount(), 1);
    expect(requests, 2);
  });

  test(
    'rejects redirects, HTTP errors, malformed replies and a stopped service',
    () async {
      var requests = 0;
      server.listen((req) async {
        final response = req.response;
        switch (requests++) {
          case 0:
            response.statusCode = HttpStatus.found;
            response.headers.set('Location', '/other');
          case 1:
            response.statusCode = HttpStatus.serviceUnavailable;
            response.write('{"models":[]}');
          case 2:
            response.write('not JSON');
          default:
            response.write('{"models":"wrong type"}');
        }
        await response.close();
      });
      for (var i = 0; i < 4; i++) {
        expect(await ollama.modelCount(), isNull);
        expect(requests, i + 1);
      }
      await server.close(force: true);
      expect(await ollama.modelCount(), isNull);
    },
  );
}
