import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mana_core/wifi_pairing.dart';
import 'package:path/path.dart' as p;
import 'package:qr/qr.dart';

import 'connections.dart';
import 'library.dart';
import 'server.dart';
import 'sharing.dart';

const webPort = 49737;
const _idle = Duration(minutes: 30);
final _random = Random.secure();
String _randomString(int size, String alphabet) => List.generate(
  size,
  (_) => alphabet[_random.nextInt(alphabet.length)],
).join();
int _now() => DateTime.now().millisecondsSinceEpoch;

class _Session {
  _Session(this.host, this.connections, this.id, this.label);
  final int id;
  final String label;
  final HeadlessShelf host;
  final Connections connections;
  final created = _now();
  int last = _now();
  Future<Pairing?>? invitation;
  List<String>? qr;
  bool get expired =>
      _now() - last >= _idle.inMilliseconds ||
      _now() - created >= const Duration(hours: 8).inMilliseconds;
  bool get owns => host.owns(invitation);
  void cancel() {
    if (owns) host.cancel(invitation);
    invitation = null;
    qr = null;
  }

  void close() {
    cancel();
    connections.close();
  }
}

class _Failure implements Exception {
  const _Failure(this.code, this.message);
  final int code;
  final String message;
}

/// HTTPS only. Never share cookies, credentials or pairing approvals with
/// reader clients. A console login is issued over the local Unix socket.
class WebConsole {
  WebConsole._(
    this.host,
    this.assets,
    this.advertisedPort,
    this.address,
    this._connect,
    this.ollamaModels,
    this.certificatePin,
  );
  final String? certificatePin;
  final Connections Function(HeadlessShelf) _connect;
  final Future<int?> Function() ollamaModels;
  final HeadlessShelf host;
  final Directory assets;
  final int advertisedPort;
  final String? address;
  late final HttpServer _http;
  late final Timer _sweeper;
  int get port => _http.port;
  final _sessions = <String, _Session>{};
  int _expiry = 0, _tries = 0, _requests = 0;
  String? _code;
  int _nextId = 0, _issue = 0;
  int? _issuer;
  bool _closed = false;
  Future<void> _covers = Future.value();
  static const files = {
    '/': 'index.html',
    '/app.css': 'app.css',
    '/app.js': 'app.js',
    '/mark.png': 'manaserver.png',
    '/sans.ttf': 'dm-sans.ttf',
    '/title.ttf': 'fraunces.ttf',
  };

  static Future<WebConsole> start(
    HeadlessShelf host, {
    required Directory assets,
    required Future<int?> Function() ollamaModels,
    int port = webPort,
    InternetAddress? bind,
    String? advertise,
    int? readerPort,
    SecurityContext? tls,
    Connections Function(HeadlessShelf) connections = Connections.new,
  }) async {
    final identity = tls == null ? host.webIdentity() : null;
    final web = WebConsole._(
      host,
      assets,
      readerPort ?? host.port,
      advertise,
      connections,
      ollamaModels,
      identity?.pin,
    );
    web._http = await HttpServer.bindSecure(
      bind ?? InternetAddress.loopbackIPv4,
      port,
      tls ?? identity!.context,
    );
    web._http.idleTimeout = const Duration(seconds: 30);
    web._http.listen(web._handle, onError: (Object _) {});
    web._sweeper = Timer.periodic(
      const Duration(seconds: 20),
      (_) => web._sweep(),
    );
    return web;
  }

  String issueCode({int? issuer}) {
    _issue++;
    _issuer = issuer;
    _expiry = _now() + const Duration(minutes: 5).inMilliseconds;
    _tries = 0;
    return _code = _randomString(12, '23456789ABCDEFGHJKLMNPQRSTUVWXYZ');
  }

  void _end(_Session session) {
    if (session.id == _issuer) _code = null;
    session.close();
  }

  void _sweep() {
    if (_now() >= _expiry) _code = null;
    _sessions.removeWhere((_, session) {
      if (!session.expired) return false;
      _end(session);
      return true;
    });
  }

  void lock() {
    _code = null;
    for (final s in _sessions.values) {
      s.close();
    }
    _sessions.clear();
  }

  String _browserName(String agent) {
    // Only retain the browser family and platform in memory.
    final browser = agent.contains('Edg/')
        ? 'Edge'
        : agent.contains('Firefox/') || agent.contains('FxiOS/')
        ? 'Firefox'
        : agent.contains('Chrome/') || agent.contains('CriOS/')
        ? 'Chrome'
        : agent.contains('Safari/')
        ? 'Safari'
        : 'Browser';
    final platform = agent.contains('Windows')
        ? 'Windows'
        : agent.contains('iPad')
        ? 'iPad'
        : agent.contains('iPhone')
        ? 'iPhone'
        : agent.contains('Android')
        ? 'Android'
        : agent.contains('Macintosh')
        ? 'Mac'
        : agent.contains('Linux')
        ? 'Linux'
        : null;
    return platform == null ? browser : '$browser · $platform';
  }

  String _login(String code, String agent) {
    _sweep();
    if (_code == null ||
        _code != code.replaceAll(RegExp(r'[\s-]'), '').toUpperCase()) {
      if (++_tries >= 5) _code = null;
      throw const _Failure(
        401,
        'Code unavailable or expired. Request a new sign-in code.',
      );
    }
    _code = null;
    if (_sessions.length >= 8) _end(_sessions.remove(_sessions.keys.first)!);
    final token = base64Url.encode(
      List.generate(32, (_) => _random.nextInt(256)),
    );
    _sessions[token] = _Session(
      host,
      _connect(host),
      ++_nextId,
      _browserName(agent),
    );
    return token;
  }

  String? _endpoint(HttpRequest req) {
    final name = address ?? req.requestedUri.host;
    try {
      final uri = localAddress('$name:$advertisedPort');
      if (!InternetAddress(uri.host).isLoopback) return uri.authority;
    } on FormatException {
      /* A DNS name requires the manual IP address. */
    }
    return null;
  }

  Json _pairing(_Session session) {
    if (!session.owns) return {'active': false, 'busy': host.inviting};
    final request = host.pending;
    return {
      'active': true,
      'seconds': max(0, ((host.pairingDeadline! - _now()) / 1000).ceil()),
      if (request != null)
        'request': {
          'id': request.id,
          'name': request.name,
          if (request.name == null) 'comparison': request.code,
        },
    };
  }

  Json _status(_Session s, HttpRequest req) {
    final library = host.sharing;
    return {
      'public': library.visible.length,
      'private': library.hidden.length,
      'total': library.all.length,
      'skipped': host.skipped,
      'scanning': host.scanning,
      'revision': library.revision,
      'lastScan': host.lastScan,
      'devices': host.devices,
      'openPairing': host.openPairing,
      'browsers': [
        for (final browser in _sessions.values)
          {
            'id': browser.id,
            'label': browser.label,
            'current': browser == s,
            'created': browser.created,
            'last': browser.last,
          },
      ],
      'connections': s.connections.status,
      'import': s.connections.progress,
      'endpoint': _endpoint(req),
      'readerPort': advertisedPort,
      'folders': library.folders.values.toList(),
    };
  }

  Json _books(Json args) {
    final query = (args['search'] as String? ?? '').trim().toLowerCase();
    final folder = args['folder'] as String?;
    final scope = args['scope'] as String?;
    final page = args['page'] as int? ?? 0;
    if (page < 0 || page > 1000000) throw const FormatException();
    final series = args['series'] as String?;
    final group = args['group'] == true && series == null;
    final items = <Volume>[];
    final groups = <String, ({Volume cover, int count, bool matches})>{};
    // Apply access and folder filters before grouping. Public counts and
    // covers never include a private volume from the same series.
    for (final book in host.sharing.all.values) {
      if (folder != null &&
          book.folder != folder &&
          !book.folder.startsWith('$folder/')) {
        continue;
      }
      if (scope != null &&
          host.sharing.folders[book.folder]!['scope'] != scope) {
        continue;
      }
      if (series != null && book.seriesKey != series) continue;
      final matches =
          query.isEmpty ||
          book.searchName.contains(query) ||
          book.searchSeries.contains(query);
      if (group) {
        final current = groups[book.seriesKey];
        groups[book.seriesKey] = (
          cover: current == null || (!current.cover.preview && book.preview)
              ? book
              : current.cover,
          count: (current?.count ?? 0) + 1,
          matches: matches || current?.matches == true,
        );
      } else if (matches) {
        items.add(book);
      }
    }
    if (group) {
      items.addAll(groups.values.where((g) => g.matches).map((g) => g.cover));
    }
    return {
      'count': items.length,
      'items': [
        for (final b in items.skip(page * 36).take(36))
          {
            ...b.row(null),
            'folder': b.folder,
            'scope': host.sharing.folders[b.folder]!['scope'],
            'preview': b.preview,
            if (group) ...{
              'seriesKey': b.seriesKey,
              'volumes': groups[b.seriesKey]!.count,
            },
          },
      ],
    };
  }

  Future<Json> _action(
    String action,
    _Session s,
    HttpRequest req,
    Json args,
  ) async {
    switch (action) {
      case 'status':
        return _status(s, req);
      case 'ollama':
        return {'models': await ollamaModels()};
      case 'books':
        return _books(args);
      case 'scan':
        await host.scan();
      case 'createFolder':
        try {
          await host.createDestination(
            args['private'] as bool,
            args['name'] as String,
          );
        } on FormatException {
          throw const Notice(
            'Choose a new folder name and an active download location.',
          );
        }
      case 'folder':
        if (args['revision'] != host.sharing.revision) {
          throw const Notice(
            'The library changed. Refresh before changing access.',
          );
        }
        final path = args['path'] as String;
        final node = host.sharing.folders[path];
        if (node?['inherited'] == 'public' &&
            node?['scope'] != 'public' &&
            args['scope'] == 'public' &&
            args['confirmPublic'] != true) {
          throw const Notice(
            'Confirm the change before sharing this folder publicly.',
          );
        }
        host.sharing.setFolder(path, args['scope'] as String);
      case 'device':
        final id = args['id'] as String;
        if (!host.peers.contains(id) ||
            args['revision'] != host.sharing.revision) {
          throw const Notice('Refresh this reader before editing it.');
        }
        final private = args['private'] as bool;
        final all = args['allPrivate'] == true;
        final paths = (args['privateFolders'] as List?)?.cast<String>();
        if (private && !all && (paths == null || paths.isEmpty)) {
          throw const Notice(
            'Choose private folders or explicitly allow all private books.',
          );
        }
        host.sharing.update(
          id,
          label: validName(args['name']),
          private: private,
          privateFolders: all ? null : paths,
          paused: args['paused'] as bool,
        );
      case 'forget':
        if (args['revision'] != host.sharing.revision) {
          throw const Notice('The reader changed. Refresh before removing it.');
        }
        if (!host.forget(args['id'] as String)) {
          throw const Notice('This reader is no longer paired.');
        }
      case 'openPairing':
        if (args['revision'] != host.sharing.revision ||
            args['enabled'] is! bool) {
          throw const Notice('Refresh Devices before changing pairing.');
        }
        host.setOpenPairing(args['enabled'] as bool);
      case 'pair':
        if (host.openPairing) {
          throw const Notice('Open pairing is on. Connect from Mana Reader.');
        }
        if (host.inviting) {
          throw const Notice('Another pairing window is already open.');
        }
        final address = _endpoint(req);
        final number = address == null ? null : _randomString(32, '0123456789');
        if (address != null && number != null) {
          final code = QrImage(
            QrCode.fromData(
              data: wifiPairingQr(address, host.pin, number),
              errorCorrectLevel: QrErrorCorrectLevel.M,
            ),
          );
          s.qr = List.generate(
            code.moduleCount,
            (y) => List.generate(
              code.moduleCount,
              (x) => code.isDark(y, x) ? '1' : '0',
            ).join(),
          );
        }
        s.invitation = host.invite(number: number);
        return {..._pairing(s), 'qr': s.qr, 'endpoint': address};
      case 'pending':
        return _pairing(s);
      case 'cancel':
        s.cancel();
      case 'approve':
        final pending = host.pending;
        if (!s.owns ||
            pending == null ||
            pending.id != args['id'] ||
            !host.approve(pending, name: validName(args['name']))) {
          throw const Notice('This pairing request is no longer active.');
        }
        s.cancel();
      case 'stopImport':
        s.connections.stopImport(args['id'] as int);
        return {'import': s.connections.progress};
      case 'connection':
        return s.connections.run(args);
      case 'link':
        return {
          'code': issueCode(issuer: s.id),
          'issue': _issue,
          'seconds': 300,
        };
      case 'linkStatus':
      case 'cancelLink':
        final active =
            _issuer == s.id && _issue == args['issue'] && _code != null;
        if (active && action == 'cancelLink') _code = null;
        return {
          'seconds': active && _code != null
              ? max(0, ((_expiry - _now()) / 1000).ceil())
              : 0,
        };
      case 'endBrowser':
        final entry = _sessions.entries
            .where((e) => e.value.id == args['id'])
            .firstOrNull;
        if (entry == null || entry.value == s) {
          throw const Notice('Choose another active browser.');
        }
        _end(_sessions.remove(entry.key)!);
      default:
        throw const _Failure(404, 'Unknown action.');
    }
    return _status(s, req);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    _requests++;
    void json(Object value) {
      final bytes = utf8.encode(jsonEncode(value));
      res.headers.contentType = ContentType.json;
      res.contentLength = bytes.length;
      res.add(bytes);
    }

    try {
      res.headers
        ..set('Cache-Control', 'no-store')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Referrer-Policy', 'no-referrer')
        ..set('X-Frame-Options', 'DENY')
        ..set(
          'Content-Security-Policy',
          "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'",
        );
      if (_closed || _requests > 24) {
        throw const _Failure(429, 'Try again shortly.');
      }
      final ip = req.connectionInfo!.remoteAddress;
      if (ip.type != InternetAddressType.IPv4) {
        throw const _Failure(403, 'Local network required.');
      }
      localAddress(ip.address);
      final path = req.uri.path;
      final file = files[path];
      if (req.method == 'GET' && file != null) {
        final type = switch (p.extension(file)) {
          '.png' => 'image/png',
          '.css' => 'text/css',
          '.js' => 'text/javascript',
          '.ttf' => 'font/ttf',
          _ => 'text/html; charset=utf-8',
        };
        final bytes = await File(p.join(assets.path, file)).readAsBytes();
        res.headers.contentType = ContentType.parse(type);
        res.contentLength = bytes.length;
        res.add(bytes);
        return;
      }
      if (req.method != 'POST' ||
          !path.startsWith('/api/') ||
          req.uri.hasQuery) {
        throw const _Failure(404, 'Unknown request.');
      }
      final origin = req.headers.value('Origin');
      if ((origin != null && origin != req.requestedUri.origin) ||
          !const {
            null,
            'same-origin',
          }.contains(req.headers.value('Sec-Fetch-Site')) ||
          req.headers.contentType?.mimeType != 'application/json' ||
          (req.headers.value('X-ManaServer') != '1' &&
              req.headers.value('X-ManaShelf') != '1')) {
        throw const _Failure(403, 'Open Mana Server directly.');
      }
      if (req.contentLength < 0 || req.contentLength > 16384) {
        throw const _Failure(413, 'Request too large.');
      }
      final action = path.substring(5);
      final raw = await utf8.decoder
          .bind(req.timeout(const Duration(seconds: 10)))
          .join();
      final args = jsonDecode(raw) as Json;
      if (action == 'login') {
        json({
          'token': _login(
            args['code'] as String,
            req.headers.value('User-Agent') ?? '',
          ),
        });
        return;
      }
      final auth = req.headers.value('Authorization') ?? '';
      final token = auth.startsWith('Bearer ') ? auth.substring(7) : '';
      _sweep();
      final s = _sessions[token];
      if (s == null) throw const _Failure(401, 'Sign in again to continue.');
      if (action == 'imports') {
        json({'import': s.connections.progress});
        return;
      }
      if (action == 'session') {
        // Keep the Devices view current without extending an idle session.
        final refresh =
            args['devices'] == true &&
            args['revision'] != host.sharing.revision;
        json(refresh ? _status(s, req) : {});
        return;
      }
      s.last = _now();
      if (action == 'logout') {
        _sessions.remove(token);
        _end(s);
        json({});
      } else if (action == 'cover') {
        final book = host.sharing.all[args['id']];
        if (book == null || !book.available()) {
          throw const _Failure(404, 'No cover.');
        }
        final next = _covers.then((_) => comicThumbnail(book.file.path));
        _covers = next.then<void>((_) {}, onError: (Object _) {});
        final Uint8List? bytes = await next;
        if (bytes == null ||
            !book.available() ||
            _sessions[token] != s ||
            !host.sharing.all.containsKey(book.id)) {
          throw const _Failure(404, 'No cover.');
        }
        res.headers.contentType = ContentType('image', 'png');
        res.contentLength = bytes.length;
        res.add(bytes);
      } else {
        final result = await _action(action, s, req, args);
        if (_sessions[token] != s) throw const _Failure(401, 'Session closed.');
        json(result);
      }
    } catch (e) {
      try {
        res.statusCode = switch (e) {
          _Failure() => e.code,
          Notice() => 409,
          FileSystemException() => 503,
          _ => 400,
        };
        json({
          'error': switch (e) {
            _Failure() => e.message,
            Notice() => e.text,
            FileSystemException() =>
              'Check storage access and available space.',
            _ => 'Check the supplied values and try again.',
          },
        });
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
      _requests--;
    }
  }

  Future<void> close() async {
    _closed = true;
    _sweeper.cancel();
    lock();
    await _http.close(force: true);
  }
}
