import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/chatgpt_librarian.dart';
import 'package:pointycastle/export.dart' as pc;

String _base(List<int> value) => base64Url.encode(value).replaceAll('=', '');
String _part(Object value) => _base(utf8.encode(jsonEncode(value)));

// Locally signed, synthetic identities and a real browser callback on loopback.
// No external connections or accounts are required.
void main() {
  late Directory root;
  late ChatGptLibrarian app;
  late pc.AsymmetricKeyPair<pc.RSAPublicKey, pc.RSAPrivateKey> keys;
  late Map<String, String> params;
  late Map<String, dynamic> claims;
  late List<http.Request> sent;
  late bool corrupt, declined, noScope, incomplete, refuseRevocation;
  late String id;
  late int expires, inferenceStatus;

  setUpAll(() {
    final random = pc.FortunaRandom()
      ..seed(pc.KeyParameter(Uint8List.fromList(List.generate(32, (i) => i))));
    final generator = pc.RSAKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 8),
          random,
        ),
      );
    keys = generator.generateKeyPair();
  });

  Future<int> callback(Map<String, String> fields) async {
    final uri = Uri.parse(params['redirect_uri']!);
    expect(uri.host, '127.0.0.1');
    expect(uri.path, '/auth/callback');
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(uri.replace(queryParameters: fields));
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> open(Uri url) async {
    expect(url.origin, 'https://auth.openai.com');
    expect(url.path, '/api/accounts/authorize');
    params = url.queryParameters;
    expect(await callback({'state': 'wrong', 'code': 'ignored'}), 400);
    expect(
      await callback({
        'state': params['state']!,
        if (declined) 'error': 'access_denied' else 'code': 'test-code',
        if (params['client_id'] == 'dynamic_agent_client') 'client_id': id,
      }),
      200,
    );
    return true;
  }

  Future<http.Response> api(http.Request request) async {
    sent.add(request);
    http.Response json(Object body) => http.Response(jsonEncode(body), 200);
    switch (request.url.path) {
      case '/api/accounts/oauth/token':
        final signer = pc.Signer('SHA-256/RSA')
          ..init(
            true,
            pc.PrivateKeyParameter<pc.RSAPrivateKey>(keys.privateKey),
          );
        final header = _part({'kid': 'k', 'alg': 'RS256'});
        final payload = _part({
          'iss': 'https://auth.openai.com',
          'aud': id,
          'nonce': params['nonce'],
          'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600,
          'sub': 'synthetic-user',
          ...claims,
        });
        final content = '$header.$payload';
        final signature =
            (signer.generateSignature(ascii.encode(content)) as pc.RSASignature)
                .bytes;
        if (corrupt) signature[7] ^= 1;
        final refresh = request.bodyFields['grant_type'] == 'refresh_token';
        return json({
          'id_token': '$content.${_base(signature)}',
          'access_token': refresh ? 'rotated-access' : 'test-access',
          'refresh_token': refresh ? 'rotated-refresh' : 'test-refresh',
          'token_type': 'Bearer',
          'expires_in': expires,
          'scope': noScope
              ? 'openid email'
              : 'openid email profile offline_access resource.invoke chatgpt.tokens.use.direct',
        });
      case '/.well-known/jwks.json':
        final n = keys.publicKey.modulus!;
        final bytes = (n.bitLength + 7) ~/ 8;
        return json({
          'keys': [
            {
              'kid': 'k',
              'kty': 'RSA',
              'alg': 'RS256',
              'use': 'sig',
              'e': 'AQAB',
              'n': _base(
                List.generate(
                  bytes,
                  (i) => (n >> ((bytes - 1 - i) * 8)).toUnsigned(8).toInt(),
                ),
              ),
            },
          ],
        });
      case '/v1/models':
        return json({
          'models': [
            {'slug': 'hidden', 'visibility': 'hide'},
            {'slug': 'test-mini', 'visibility': 'list'},
          ],
        });
      case '/v1/responses':
        final events = [
          {'type': 'response.output_text.delta', 'delta': '['},
          {'type': 'response.output_text.delta', 'delta': ']'},
          if (!incomplete) {'type': 'response.completed'},
        ];
        return http.Response(
          events.map((event) => 'data: ${jsonEncode(event)}\n\n').join(),
          inferenceStatus,
        );
      case '/api/accounts/oauth/revoke':
        return http.Response('', refuseRevocation ? 500 : 200);
      default:
        throw StateError('Unknown URL');
    }
  }

  ChatGptLibrarian create() =>
      ChatGptLibrarian(root, client: MockClient(api), openBrowser: open);
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-siwc-');
    sent = [];
    id = 'oaiapp_first';
    claims = {};
    expires = 3600;
    inferenceStatus = 200;
    corrupt = declined = noScope = incomplete = refuseRevocation = false;
    app = create();
  });

  tearDown(() {
    app.close();
    root.deleteSync(recursive: true);
  });

  test(
    'PKCE, validated profiles, plan-only inference and explicit sign-out',
    () async {
      await app.signIn();
      expect(params['client_id'], 'dynamic_agent_client');
      expect(params['agent_name_hint'], 'Mana Server');
      expect(params['ext_agent_host_id'], startsWith('urn:uuid:'));
      expect(params['code_challenge_method'], 'S256');
      final fields = sent.first.bodyFields;
      expect(fields['client_id'], id);
      expect(fields['redirect_uri'], params['redirect_uri']);
      expect(fields['code'], 'test-code');
      expect(
        params['code_challenge'],
        _base(sha256.convert(ascii.encode(fields['code_verifier']!)).bytes),
      );
      expect(app.account, 'Account 1');
      expect(app.showWelcome, isTrue);
      expect(sent, hasLength(2));
      expect(await app.suggest('Test comic №1'), '[]');
      expect(sent.every((r) => !r.followRedirects), isTrue);
      expect(sent.last.url.toString(), 'https://api.openai.com/v1/responses');
      expect(sent.last.headers['Authorization'], 'Bearer test-access');
      final body = jsonDecode(utf8.decode(sent.last.bodyBytes));
      expect(body['input'].single['content'], 'Test comic №1');
      expect(body['store'], isFalse);
      expect(body['stream'], isTrue);
      expect(body['model'], 'test-mini');
      expect(body.containsKey('max_output_tokens'), isFalse);
      await app.disconnect();
      expect(app.connected, isFalse);
      expect(sent.last.bodyFields['token'], 'test-refresh');
      final saved = (root.listSync().single as File).readAsStringSync();
      for (final secret in [
        'test-access',
        'test-refresh',
        'test-code',
        'id_token',
        'synthetic-user',
        'Test comic',
      ]) {
        expect(saved, isNot(contains(secret)));
      }
      final original = params;
      app.close();
      app = create();
      expect(app.connected, isFalse);
      await app.signIn(account: app.accounts.single);
      expect(app.showWelcome, isFalse);
      expect(params['agent_name_hint'], isNull);
      expect(params['client_id'], id);
      expect(params['ext_agent_host_id'], original['ext_agent_host_id']);
      expect(params['state'], isNot(original['state']));
      expect(params['nonce'], isNot(original['nonce']));
    },
  );

  test('a denied callback never exchanges a code', () async {
    declined = true;
    await expectLater(app.signIn(), throwsFormatException);
    expect(sent, isEmpty);
    expect(app.connected, isFalse);
  });

  test('only verified identity with explicit plan scope can infer', () async {
    for (final bad in [
      {'nonce': 'invalid'},
      {'aud': 'invalid'},
      {'iss': 'invalid'},
      {'exp': 1},
    ]) {
      claims = bad;
      await expectLater(app.signIn(), throwsFormatException);
      expect(app.connected, isFalse);
    }
    claims = {};
    corrupt = true;
    await expectLater(app.signIn(), throwsFormatException);
    expect(app.accounts, isEmpty);
    corrupt = false;
    noScope = true;
    await expectLater(app.signIn(), throwsFormatException);
    await expectLater(app.suggest('private'), throwsFormatException);
    expect(sent.any((r) => r.url.host == 'api.openai.com'), isFalse);
    noScope = false;
    await app.signIn(account: app.accounts.single);
    expect(params['prompt'], 'consent');
    expect(app.showWelcome, isTrue);
    inferenceStatus = 403;
    await expectLater(
      app.suggest('test'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('workspace'),
        ),
      ),
    );
    expect(app.connected, isTrue);
  });

  test(
    'returning identity must match, separate registrations remain distinct',
    () async {
      await app.signIn();
      await app.disconnect();
      claims = {'sub': 'different'};
      await expectLater(
        app.signIn(account: 'Account 1'),
        throwsFormatException,
      );
      expect(app.connected, isFalse);
      id = 'oaiapp_second';
      await app.signIn();
      expect(app.account, 'Account 2');
      expect(app.accounts, hasLength(2));
    },
  );

  test('expires, rotates credentials and drops incomplete responses', () async {
    expires = 30;
    await app.signIn();
    expires = 3600;
    incomplete = true;
    await expectLater(app.suggest('test'), throwsFormatException);
    expect(sent.last.headers['Authorization'], 'Bearer rotated-access');
    inferenceStatus = 429;
    await expectLater(
      app.suggest('test'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Manage usage'),
        ),
      ),
    );
    await app.disconnect();
    expect(sent.last.bodyFields['token'], 'rotated-refresh');
  });

  test('failed remote revocation still disconnects locally', () async {
    await app.signIn();
    refuseRevocation = true;
    await expectLater(app.disconnect(), throwsFormatException);
    expect(app.connected, isFalse);
    await expectLater(app.suggest('test'), throwsFormatException);
  });

  test('can cancel a pending browser sign-in', () async {
    final opened = Completer<void>();
    app.close();
    app = ChatGptLibrarian(
      root,
      client: MockClient(api),
      openBrowser: (_) async {
        opened.complete();
        return true;
      },
    );
    final canceled = expectLater(app.signIn(), throwsFormatException);
    await opened.future;
    await app.disconnect();
    await canceled.timeout(const Duration(seconds: 3));
    expect(app.connected, isFalse);
    expect(sent, isEmpty);
  });
}
