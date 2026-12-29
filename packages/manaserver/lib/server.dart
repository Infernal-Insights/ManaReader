import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mana_core/reading_state.dart';
import 'package:mana_core/wifi_identity.dart';
import 'package:path/path.dart' as p;

import 'package:mana_core/wifi_pairing.dart';
import 'library.dart';
import 'sharing.dart';
export 'package:mana_core/wifi_pairing.dart' show shelfPort;

const _timeout = Duration(seconds: 15);

class Pairing {
  Pairing._(this._cert, String server, this.name)
    : id = certificatePin(_cert),
      code = pairingComparison(server, certificatePin(_cert));
  final String _cert, id, code;
  final String? name;
  final _decision = Completer<bool>();
}

class _Status implements Exception {
  const _Status(this.code);
  final int code;
}

bool _local(InternetAddress address) {
  final bytes = address.rawAddress;
  return address.isLoopback ||
      address.isLinkLocal ||
      (bytes.length == 4 &&
          (bytes[0] == 10 ||
              bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
              bytes[0] == 192 && bytes[1] == 168));
}

Future<Json> _body(HttpRequest request, int max) async {
  if (request.contentLength > max) throw const _Status(413);
  final data = <int>[];
  await for (final part in request.timeout(_timeout)) {
    if (data.length + part.length > max) throw const _Status(413);
    data.addAll(part);
  }
  final json = jsonDecode(utf8.decode(data));
  if (json is! Json) throw const _Status(400);
  return json;
}

void _reply(HttpResponse response, Json value) {
  final data = utf8.encode(jsonEncode(value));
  if (data.length > 32 << 20) throw const _Status(413);
  response.headers.contentType = ContentType.json;
  response.contentLength = data.length;
  response.add(data);
}

/// The reader service and both admin consoles share one library index.
/// Each approved reader proves possession of its paired TLS identity.
class HeadlessShelf {
  HeadlessShelf._(this._sources, this._data)
    : sharing = Sharing(File(p.join(_data, 'sharing.json')));

  final String _data;
  final Map<String, String> _sources;
  final Sharing sharing;
  int? lastScan;
  bool get scanning => _scanning != null;
  String? _number;
  int? pairingDeadline;
  Pairing? get pending => _pending;
  bool get inviting => _invitation != null;
  bool owns(Future<Pairing?>? request) =>
      request != null && identical(request, _invitation?.future);
  final _lastSeen = <String, int>{};
  List<Json> get devices => [
    for (final id in _peers.keys)
      {
        'id': id,
        'name': sharing.name(id),
        'private': sharing.sendsPrivate(id),
        'privateFolders': sharing.privateFolders(id),
        'paused': sharing.isPaused(id),
        'lastSeen': _lastSeen[id],
      },
  ];
  static String _folderName(String raw) {
    final name = validName(raw);
    if (name != raw ||
        name.startsWith('.') ||
        name.endsWith('.') ||
        utf8.encode(name).length > 200 ||
        RegExp(r'[/\\:*?"<>|\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
      throw const FormatException('Invalid folder name.');
    }
    return name;
  }

  Directory destination(bool private, [String? folder, String? mount]) {
    final root = mount ?? (private ? 'private-downloads' : 'downloads');
    if (root != 'downloads' && root != 'private-downloads') {
      throw const FormatException('Use a managed download folder.');
    }
    final key = folder == null ? root : '$root/${_folderName(folder)}';
    final path = folder == null
        ? _sources[root]!
        : p.join(_sources[root]!, folder);
    final dir = Directory(path);
    if (sharing.folders[key]?['scope'] != (private ? 'private' : 'public') ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !p.equals(dir.resolveSymbolicLinksSync(), path)) {
      throw const FormatException('Download folder unavailable.');
    }
    return dir;
  }

  Future<void> createDestination(bool private, String raw) async {
    final name = _folderName(raw.trim());
    final parent = destination(private);
    final path = p.join(parent.path, name);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException('Folder already exists.');
    }
    Directory(path).createSync();
    if (scanning) await scan();
    await scan();
  }

  late final HttpServer _http;
  late final SecurityContext _tls;
  late final String pin;
  final _trusted = <String>{};
  final _peers = <String, String>{};
  final _positions = <String, Json>{};
  Map<String, Volume> get _books => sharing.visible;
  Future<void>? _scanning;
  Future<void> _artwork = Future.value();
  Timer? _interval, _window;
  Completer<Pairing?>? _invitation;
  Pairing? _pending;
  int _requests = 0;
  bool _closed = false;
  int skipped = 0;
  int get port => _http.port;
  int get count => _books.length;
  List<String> get peers => _peers.keys.toList();
  String get summary =>
      '$count ${count == 1 ? "book" : "books"}, $skipped skipped, '
      '${_peers.length} ${_peers.length == 1 ? "reader" : "readers"}';
  bool get pairing => _window?.isActive == true && _pending == null;
  bool get openPairing => sharing.openPairing;

  void setOpenPairing(bool value) {
    if (_closed) throw StateError('Server closed.');
    sharing.setOpenPairing(value);
    if (value) cancel();
  }

  File get _devices => File(p.join(_data, 'readers.json'));
  File _progress(String digest) =>
      File(p.join(_data, 'reading', '$digest.json'));

  static Future<HeadlessShelf> start({
    required Directory library,
    required Directory data,
    Directory? privateLibrary,
    InternetAddress? address,
    int port = shelfPort,
    Duration interval = const Duration(minutes: 15),
  }) async {
    final root = library.resolveSymbolicLinksSync();
    final state = data.resolveSymbolicLinksSync();
    if (FileSystemEntity.identicalSync(root, state) ||
        p.equals(root, state) ||
        p.isWithin(root, state) ||
        p.isWithin(state, root)) {
      throw const FormatException(
        'Keep data and books in separate directories.',
      );
    }
    final sources = <String, String>{'books': root};
    if (privateLibrary != null) {
      final path = privateLibrary.resolveSymbolicLinksSync();
      for (final other in [state, root]) {
        if (FileSystemEntity.identicalSync(path, other) ||
            p.equals(path, other) ||
            p.isWithin(path, other) ||
            p.isWithin(other, path)) {
          throw const FormatException(
            'Keep private, public and data mounts separate.',
          );
        }
      }
      sources['private'] = path;
    }
    for (final name in ['downloads', 'private-downloads']) {
      final path = p.join(state, name);
      final dir = Directory(path)..createSync();
      if (!p.equals(dir.resolveSymbolicLinksSync(), path)) {
        throw const FormatException();
      }
      sources[name] = path;
    }
    final host = HeadlessShelf._(sources, state);
    host._initialize();
    await host.scan();
    host._http = await HttpServer.bindSecure(
      address ?? InternetAddress.loopbackIPv4,
      port,
      host._tls,
      requestClientCertificate: true,
    );
    host._http.idleTimeout = const Duration(seconds: 30);
    host._http.listen(host._handle, onError: (Object _) {});
    if (interval > Duration.zero) {
      host._interval = Timer.periodic(interval, (_) {
        unawaited(
          host.scan().catchError((Object _) {
            stderr.writeln('Scan failed. Check the books mount.');
          }),
        );
      });
    }
    return host;
  }

  void _initialize() {
    final identity = File(p.join(_data, 'identity.json'));
    if (!identity.existsSync()) {
      if (_devices.existsSync()) {
        throw const FormatException(
          'Restore the original server identity before starting.',
        );
      }
      saveJson(identity, jsonDecode(generateWifiIdentity()) as Json);
    }
    final saved = jsonDecode(identity.readAsStringSync()) as Json;
    pin = certificatePin(saved['cert']);
    _tls = _context(saved);
    if (_devices.existsSync()) {
      for (final row
          in (jsonDecode(_devices.readAsStringSync()) as Json).entries) {
        if (certificatePin(row.value) != row.key) throw const FormatException();
        _trust(row.key, row.value);
        _peers[row.key] = row.value;
      }
    }
    Directory(p.join(_data, 'reading')).createSync();
  }

  static SecurityContext _context(Json saved) => SecurityContext()
    ..useCertificateChainBytes(utf8.encode(saved['cert']))
    ..usePrivateKeyBytes(utf8.encode(saved['key']));

  // Keep the administrator certificate independent. An upgraded reader
  // identity may be pinned by devices but rejected by a browser.
  ({SecurityContext context, String pin}) webIdentity() {
    final file = File(p.join(_data, 'web-identity.json'));
    if (!file.existsSync()) {
      saveJson(file, jsonDecode(generateWifiIdentity()) as Json);
    }
    final saved = jsonDecode(file.readAsStringSync()) as Json;
    return (context: _context(saved), pin: certificatePin(saved['cert']));
  }

  void _trust(String id, String pem) {
    if (_trusted.contains(id)) return;
    final cert = utf8.encode(pem);
    _tls.setTrustedCertificatesBytes(cert);
    _tls.setClientAuthoritiesBytes(cert);
    _trusted.add(id);
  }

  Future<void> scan() =>
      _scanning ??= _scan().whenComplete(() => _scanning = null);

  Future<void> _scan() async {
    final result = await scanLibrary(_sources);
    if (_closed) return;
    sharing.index(result);
    lastScan = DateTime.now().millisecondsSinceEpoch;
    skipped = result.skipped;
  }

  Future<Pairing?> invite({
    Duration duration = const Duration(minutes: 2),
    String? number,
  }) {
    if (_closed || openPairing || _invitation != null) {
      throw StateError('Pairing unavailable.');
    }
    _number = number;
    pairingDeadline = DateTime.now().add(duration).millisecondsSinceEpoch;
    _window = Timer(duration, cancel);
    return (_invitation = Completer<Pairing?>()).future;
  }

  void cancel([Future<Pairing?>? invitation]) {
    if (invitation != null && !identical(invitation, _invitation?.future)) {
      return;
    }
    _window?.cancel();
    _number = null;
    pairingDeadline = null;
    final request = _invitation;
    if (request != null && !request.isCompleted) request.complete(null);
    _invitation = null;
    _pending?._decision.complete(false);
    _pending = null;
  }

  bool approve(Pairing request, {String? name}) {
    if (_closed || !identical(_pending, request) || _window?.isActive != true) {
      return false;
    }
    _register(
      request.id,
      request._cert,
      name ??
          request.name ??
          'Reader ${request.id.substring(0, 6).toUpperCase()}',
    );
    _pending = null;
    request._decision.complete(true);
    cancel();
    return true;
  }

  void _register(String id, String cert, String name) {
    // Pairing again cannot reset a pause or change any existing grants.
    if (_peers.containsKey(id)) return;
    _trust(id, cert);
    sharing.update(id, label: name);
    saveJson(_devices, {..._peers, id: cert});
    _peers[id] = cert;
  }

  Future<void> _join(HttpRequest request) async {
    if (!openPairing) throw const _Status(403);
    final reader = openReader(await _body(request, 4096));
    if (_closed || !openPairing || sharing.isPaused(reader.id)) {
      throw const _Status(403);
    }
    _register(reader.id, reader.cert, reader.name);
    _reply(request.response, {'ok': true, 'openPairing': true});
  }

  bool forget(String id) {
    if (!_peers.containsKey(id)) return false;
    saveJson(_devices, {..._peers}..remove(id));
    _peers.remove(id);
    _lastSeen.remove(id);
    sharing.update(id);
    return true;
  }

  Future<void> _pair(HttpRequest request) async {
    if (!pairing) throw const _Status(403);
    final ticket = _invitation;
    final body = await _body(request, 4096);
    final cert = body['cert'];
    if (!pairing || !identical(ticket, _invitation) || cert is! String) {
      throw const _Status(403);
    }
    String? name;
    if (body.containsKey('number')) {
      if (_number == null || body['number'] != _number) {
        throw const _Status(403);
      }
      name = validName(body['name']);
    }
    final pending = Pairing._(cert, pin, name);
    SecurityContext().setTrustedCertificatesBytes(utf8.encode(cert));
    _pending = pending;
    ticket!.complete(pending);
    if (!await pending._decision.future) throw const _Status(403);
    _reply(request.response, {'ok': true});
  }

  Json? _position(String digest) {
    final saved = _positions[digest];
    if (saved != null) return saved;
    final file = _progress(digest);
    if (!file.existsSync()) return null;
    final value = jsonDecode(file.readAsStringSync()) as Json;
    return _positions[digest] = checkedReading(value, value['count']);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    _requests++;
    try {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (_requests > 8) throw const _Status(429);
      final address = request.connectionInfo?.remoteAddress;
      if (address == null || !_local(address) || _closed) {
        throw const _Status(403);
      }
      final path = request.uri.path;
      final get = request.method == 'GET';
      final post = request.method == 'POST';
      if (get && path == '/pair-ready') {
        _reply(response, {'open': pairing, 'openPairing': openPairing});
        return;
      }
      if (post && path == '/pair-open') return await _join(request);
      if (post && path == '/pair') return await _pair(request);
      final cert = request.certificate;
      if (cert == null) throw const _Status(403);
      final peer = sha256.convert(cert.der).toString();
      bool allowed() => _peers.containsKey(peer) && !sharing.isPaused(peer);
      if (!allowed()) throw const _Status(403);
      _lastSeen[peer] = DateTime.now().millisecondsSinceEpoch;
      final private =
          path == '/private-books' ||
          path == '/private-info' ||
          path == '/private-file';
      if (private && !sharing.sendsPrivate(peer)) throw const _Status(403);
      if (get && path == '/private-books') {
        _reply(response, {
          'books': [
            for (final b in sharing.hidden.values)
              if (sharing.canDeliver(peer, b)) b.row(null),
          ],
          'skipped': 0,
        });
        return;
      }
      if (get && path == '/books') {
        _reply(response, {
          'books': [
            for (final book in _books.values)
              book.row(book.digest == null ? null : _position(book.digest!)),
          ],
          'skipped': skipped,
          'thumbnails': true,
          'privateDelivery': true,
        });
        return;
      }
      final query = request.uri.queryParameters;
      final index = private ? sharing.hidden : _books;
      final book = index[query['id']];
      if (book == null || private && !sharing.canDeliver(peer, book)) {
        throw const _Status(404);
      }
      void check() {
        if (!allowed() ||
            (private && !sharing.canDeliver(peer, book)) ||
            !index.containsKey(book.id) ||
            !book.available()) {
          throw const _Status(409);
        }
      }

      check();
      if (get && path == '/thumbnail') {
        final future = _artwork.then((_) {
          check();
          return comicThumbnail(book.file.path);
        });
        _artwork = future.then<void>((_) {}, onError: (Object _) {});
        final png = await future;
        check();
        if (png == null) throw const _Status(404);
        response.headers.contentType = ContentType('image', 'png');
        response.contentLength = png.length;
        response.add(png);
        return;
      }
      if (get && path == '/private-info') {
        final digest = await book.fingerprint();
        check();
        _reply(response, {'digest': digest});
        return;
      }
      if (get && (path == '/file' || path == '/private-file')) {
        final start = int.tryParse(query['offset'] ?? '') ?? -1;
        if (start < 0 || start >= book.file.size) throw const _Status(416);
        if (start > 0) response.statusCode = HttpStatus.partialContent;
        response.headers.contentType = ContentType.binary;
        response.contentLength = book.file.size - start;
        var budget = 0;
        await response.addStream(
          File(book.file.path).openRead(start, book.file.size).map((bytes) {
            if (budget <= 0) {
              check();
              budget = 1 << 20;
            }
            budget -= bytes.length;
            return bytes;
          }),
        );
        return;
      }
      if (path != '/state' || !get && !post) throw const _Status(404);
      final digest = await book.fingerprint();
      final update = post ? await _body(request, 512 * 1024) : null;
      check();
      var state = _position(digest);
      if (update != null) {
        if (update['digest'] != digest ||
            update['base'] != (state == null ? null : revisionOf(state))) {
          throw const _Status(409);
        }
        final next = update['state'];
        if (next is! Json || next['count'] is! int) throw const _Status(400);
        state = checkedReading(next, state?['count'] ?? next['count']);
        saveJson(_progress(digest), state);
        _positions[digest] = state;
      }
      _reply(response, {'digest': digest, 'state': state});
    } catch (e) {
      try {
        response.statusCode = switch (e) {
          _Status() => e.code,
          FormatException() => 400,
          TimeoutException() => 408,
          FileSystemException() => 409,
          _ => 500,
        };
      } catch (_) {
        // A stream already started. Closing it short fails the reader's size check.
      }
    } finally {
      try {
        await response.close();
      } catch (_) {}
      _requests--;
    }
  }

  Future<void> close() async {
    _closed = true;
    _interval?.cancel();
    cancel();
    _peers.clear();
    await _http.close(force: true);
  }
}
