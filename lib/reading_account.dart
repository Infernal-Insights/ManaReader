import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'services.dart';

typedef ListStatus = ({int score, int chapters, int volumes});
int? catalogId(Catalog provider, Object? link) {
  if (link is! String || provider == Catalog.dex) return null;
  final prefix = provider == Catalog.aniList
      ? 'https://anilist.co/manga/'
      : 'https://myanimelist.net/manga/';
  if (!link.startsWith(prefix)) return null;
  final digits = link.substring(prefix.length);
  return RegExp(r'^[1-9]\d{0,9}$').hasMatch(digits)
      ? int.tryParse(digits)
      : null;
}

String _nonce() {
  final rng = Random.secure();
  return base64UrlEncode(List.generate(48, (_) => rng.nextInt(256)));
}

/// A connection lasts only for this desktop session.
class ReadingAccount extends ChangeNotifier {
  ReadingAccount(
    this.provider, {
    http.Client? client,
    this.callbackPort = 49738,
  }) : client = client ?? http.Client();
  final Catalog provider;
  final http.Client client;
  bool get ani => provider == Catalog.aniList;
  String get appId => ani
      ? const String.fromEnvironment('ANILIST_CLIENT_ID')
      : const String.fromEnvironment('MAL_CLIENT_ID');
  final int callbackPort;
  String get callback =>
      'http://127.0.0.1:${_server?.port ?? callbackPort}/${ani ? "anilist" : "mal"}';
  String _token = '';
  String get token => _token;
  String user = '';
  bool get connected => user.isNotEmpty && _token.isNotEmpty;
  bool waiting = false, _disposed = false;
  int _session = 0;
  Completer<String>? _result;
  HttpServer? _server;
  bool get available => ani || provider == Catalog.mal && !storeBuild;

  void disconnect() {
    _session++;
    _token = user = '';
    if (_result case final value? when !value.isCompleted) value.complete('');
    _server?.close(force: true);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    disconnect();
    client.close();
    super.dispose();
  }

  Future<Map> _request(
    Uri uri, {
    String? bearer,
    Map<String, dynamic>? body,
    Map<String, String>? fields,
    bool patch = false,
  }) async {
    if (!available) throw const FormatException('Unavailable in this build.');
    final session = _session;
    final req = http.Request(
      patch
          ? 'PATCH'
          : body != null || fields != null
          ? 'POST'
          : 'GET',
      uri,
    )..followRedirects = false;
    if (bearer != null) req.headers['Authorization'] = 'Bearer $bearer';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    if (fields != null) req.bodyFields = fields;
    final response = await client
        .send(req)
        .timeout(const Duration(seconds: 18));
    final bytes = await response.stream
        .timeout(const Duration(seconds: 18))
        .fold<List<int>>([], (list, chunk) {
          if (list.length + chunk.length > 256 * 1024) {
            throw const FormatException('Unexpected response size.');
          }
          return list..addAll(chunk);
        });
    if (_disposed || session != _session) {
      throw const FormatException('Session closed.');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      disconnect();
      throw const FormatException(
        'Access expired or was denied. Sign in again.',
      );
    }
    if (response.statusCode == 429) {
      throw const FormatException('Request limit reached. Try later.');
    }
    if (response.statusCode != 200) {
      throw const FormatException(
        'The service could not complete the request.',
      );
    }
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map || data['errors'] != null) {
      throw const FormatException('The service could not confirm the result.');
    }
    return data;
  }

  Future<Map> _graph(
    String query,
    Map<String, dynamic> vars,
    String access,
  ) async =>
      (await _request(
            Uri.https('graphql.anilist.co', '/'),
            bearer: access,
            body: {'query': query, 'variables': vars},
          ))['data']
          as Map;

  Future<void> connect(String value) async {
    final access = value.trim();
    if (!RegExp(r'^[A-Za-z0-9._~+/=-]{8,8192}$').hasMatch(access)) {
      throw const FormatException('Enter a valid access token.');
    }
    final session = _session;
    final profile = ani
        ? (await _graph('query { Viewer { name } }', {}, access))['Viewer']
        : await _request(
            Uri.https('api.myanimelist.net', '/v2/users/@me'),
            bearer: access,
          );
    if (session != _session ||
        _disposed ||
        profile is! Map ||
        profile['name'] is! String ||
        (profile['name'] as String).trim().isEmpty) {
      throw const FormatException('Couldn’t verify your account.');
    }
    _session++;
    _token = access;
    user = profile['name'];
    notifyListeners();
  }

  Future<void> signIn(String id, {Future<bool> Function(Uri)? open}) async {
    if (!available || waiting || connected) return;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id)) {
      throw const FormatException(
        'A registered desktop client ID is required.',
      );
    }
    waiting = true;
    final session = _session;
    final state = _nonce(), verifier = _nonce();
    final result = _result = Completer<String>();
    notifyListeners();
    try {
      final server = _server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        callbackPort,
      );
      if (session != _session) return;
      final redirect = Uri.parse(callback);
      server.listen((req) async {
        final response = req.response;
        response.headers.set('Cache-Control', 'no-store');
        response.headers.set('Referrer-Policy', 'no-referrer');
        response.headers.set(
          'Content-Security-Policy',
          "default-src 'none'; script-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'",
        );
        try {
          if (req.headers.host != '127.0.0.1' ||
              req.uri.path != redirect.path ||
              session != _session ||
              result.isCompleted) {
            response.statusCode = 404;
            return;
          }
          var fields = req.uri.queryParameters;
          if (ani && req.method == 'GET') {
            response.headers.contentType = ContentType.html;
            response.write(
              '''<!doctype html><meta charset="utf-8"><title>Mana Server</title>
<p>Connecting to Mana Server…</p><script>
const v=location.hash.slice(1);history.replaceState(null,"",location.pathname);
fetch(location.pathname,{method:"POST",body:v}).then(r=>r.text()).then(t=>document.querySelector("p").textContent=t);
</script>''',
            );
            return;
          }
          if (ani) {
            if (req.method != 'POST' ||
                req.headers.value('origin') != redirect.origin ||
                req.contentLength < 1 ||
                req.contentLength > 16384) {
              response.statusCode = 400;
              return;
            }
            fields = Uri.splitQueryString(
              await utf8.decoder
                  .bind(req)
                  .join()
                  .timeout(const Duration(seconds: 10)),
            );
          } else if (req.method != 'GET') {
            response.statusCode = 400;
            return;
          }
          if (fields['state'] != state || result.isCompleted) {
            response.statusCode = 400;
            response.write(
              'The session did not match. Return to Mana Server and retry.',
            );
            return;
          }
          final value = fields[ani ? 'access_token' : 'code'] ?? '';
          response.write(
            'Return to Mana Server to check your account. You can close this tab.',
          );
          await response.close();
          if (!result.isCompleted) result.complete(value);
        } catch (_) {
          if (!response.headers.chunkedTransferEncoding) {
            response.statusCode = 400;
          }
        } finally {
          await response.close().catchError((_) {});
        }
      });
      final url = Uri.https(
        ani ? 'anilist.co' : 'myanimelist.net',
        ani ? '/api/v2/oauth/authorize' : '/v1/oauth2/authorize',
        {
          'client_id': id,
          'state': state,
          'response_type': ani ? 'token' : 'code',
          if (!ani) ...{
            'redirect_uri': callback,
            'code_challenge': verifier,
            'code_challenge_method': 'plain',
          },
        },
      );
      final launched =
          await (open?.call(url) ??
              launchUrl(url, mode: LaunchMode.externalApplication));
      if (!launched) throw const FormatException('Couldn’t open the browser.');
      final code = await result.future.timeout(const Duration(minutes: 3));
      if (_disposed || session != _session) return;
      if (code.isEmpty) throw const FormatException('Sign-in was cancelled.');
      final access = ani
          ? code
          : (await _request(
              Uri.https('myanimelist.net', '/v1/oauth2/token'),
              fields: {
                'client_id': id,
                'code': code,
                'code_verifier': verifier,
                'grant_type': 'authorization_code',
                'redirect_uri': callback,
              },
            ))['access_token'];
      if (session == _session) await connect(access);
    } finally {
      await _server?.close(force: true);
      _server = null;
      _result = null;
      waiting = false;
      if (!_disposed) notifyListeners();
    }
  }

  static const _fields = 'score(format:POINT_100) progress progressVolumes';
  ListStatus _parse(Map row) {
    int number(dynamic n, int max) {
      if (n == null) return 0;
      if (n is! num || n < 0 || n > max || n.round() != n) {
        throw const FormatException('Invalid list data.');
      }
      return n.round();
    }

    return (
      score: number(row['score'], ani ? 100 : 10) * (ani ? 1 : 10),
      chapters: number(row[ani ? 'progress' : 'num_chapters_read'], 1000000),
      volumes: number(
        row[ani ? 'progressVolumes' : 'num_volumes_read'],
        1000000,
      ),
    );
  }

  Future<ListStatus?> read(int id) async {
    if (!connected || id < 1) throw const FormatException('Sign in first.');
    final result = ani
        ? (await _graph(
            r'query($id:Int!){Media(id:$id,type:MANGA){mediaListEntry{score(format:POINT_100) progress progressVolumes}}}',
            {'id': id},
            token,
          ))['Media']
        : await _request(
            Uri.https('api.myanimelist.net', '/v2/manga/$id', {
              'fields': 'my_list_status',
            }),
            bearer: token,
          );
    if (result is! Map) {
      throw const FormatException('This series is unavailable.');
    }
    final row = result[ani ? 'mediaListEntry' : 'my_list_status'];
    return row == null ? null : _parse(row);
  }

  Future<ListStatus> publish(
    int id,
    ListStatus? before, {
    int? stars,
    int? chapters,
    int? volumes,
  }) async {
    if (!connected ||
        id < 1 ||
        (stars == null && chapters == null && volumes == null) ||
        stars != null && (stars < 1 || stars > 5) ||
        chapters != null &&
            (chapters < 1 || chapters <= (before?.chapters ?? 0)) ||
        volumes != null && (volumes < 1 || volumes <= (before?.volumes ?? 0))) {
      throw const FormatException('Select a rating or new progress.');
    }
    final session = _session;
    if (await read(id) != before || session != _session) {
      throw const FormatException('The reading list changed. Compare again.');
    }
    if (ani) {
      final vars = {
        'mediaId': id,
        if (stars != null) 'scoreRaw': stars * 20,
        'progress': ?chapters,
        'progressVolumes': ?volumes,
      };
      final defs = vars.keys.map((k) => '\$$k:Int!').join(',');
      final args = vars.keys.map((k) => '$k:\$$k').join(',');
      final data = await _graph(
        'mutation($defs){SaveMediaListEntry($args){$_fields}}',
        vars,
        token,
      );
      return _parse(data['SaveMediaListEntry']);
    }
    final data = await _request(
      Uri.https('api.myanimelist.net', '/v2/manga/$id/my_list_status'),
      patch: true,
      bearer: token,
      fields: {
        if (stars != null) 'score': '${stars * 2}',
        if (chapters != null) 'num_chapters_read': '$chapters',
        if (volumes != null) 'num_volumes_read': '$volumes',
      },
    );
    return _parse(data);
  }
}
