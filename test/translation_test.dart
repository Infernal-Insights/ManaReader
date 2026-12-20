import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:mana_reader/local_librarian.dart';
import 'mock_translation.dart';

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'translation checks the installed local model before submitting a page',
    () async {
      var cloud = true;
      var uploads = 0;
      final ai = MockTranslation(
        client: MockClient((req) async {
          expect(req.url.host, '127.0.0.1');
          if (req.url.path == '/api/tags') {
            return http.Response(
              jsonEncode({
                'models': [
                  {
                    'name': LocalLibrarian.translationModel,
                    'digest': LocalLibrarian.translationDigest,
                    if (cloud) 'remote_host': 'example.com',
                  },
                ],
              }),
              200,
            );
          }
          uploads++;
          final body = jsonDecode(req.body);
          expect(body['keep_alive'], 0);
          expect(body['images'], isNull);
          expect(body['prompt'], endsWith('hello'));
          return http.Response('{"response":"Hello!"}', 200);
        }),
      );
      addTearDown(ai.close);
      await expectLater(ai.translateJapanese('hello'), throwsFormatException);
      expect(uploads, 0);
      cloud = false;
      expect(await ai.translateJapanese('hello'), 'Hello!');
      expect(uploads, 1);
    },
  );
  if (!Platform.isWindows) {
    test(
      'unsupported platforms reject translation before contacting Ollama',
      () async {
        final model = LocalLibrarian(
          client: MockClient((_) async => fail('Unexpected model request')),
        );
        addTearDown(model.close);
        await expectLater(
          model.translateJapanese('hello'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'platform',
              'Translation runs on Windows only.',
            ),
          ),
        );
      },
    );
  }
  if (const bool.fromEnvironment('MANA_TRANSLATE_CPU')) {
    test(
      'TranslateGemma CPU smoke with a synthetic Japanese line',
      () async {
        final ai = LocalLibrarian(
          client: IOClient(
            _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
          ),
        );
        addTearDown(ai.close);
        final timer = Stopwatch()..start();
        final reply = await ai.translateJapanese('明日、駅で会いましょう。', cpu: true);
        // ignore: avoid_print
        print(
          'CPU time ${timer.elapsedMilliseconds} ms. Sample output: $reply',
        );
        expect(reply.toLowerCase(), contains('tomorrow'));
        expect(reply.toLowerCase(), contains('station'));
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
