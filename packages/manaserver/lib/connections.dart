import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:mana_core/comic_feed.dart';
import 'package:mana_core/formats.dart';
import 'package:mana_core/remote.dart';
import 'package:path/path.dart' as p;

import 'library.dart';
import 'server.dart';

/// Only these locally authored errors are shown in the browser. Server errors
/// may contain private URLs, headers and credentials.
class Notice implements Exception {
  const Notice(this.text);
  final String text;
}

const _wait = Duration(seconds: 25);
const _maxPage = 4 << 20;

class _Client extends http.BaseClient {
  _Client(bool feed) {
    final client = HttpClient()..connectionTimeout = _wait;
    client.findProxy = (_) => 'DIRECT';
    if (feed) {
      client.connectionFactory = (uri, _, _) async {
        if (!isPublicFeedUri(uri)) throw const FormatException();
        final ips = await InternetAddress.lookup(uri.host).timeout(_wait);
        final ip = ips.where(isPublicFeedAddress).firstOrNull;
        if (ip == null) throw const FormatException();
        return SecureSocket.startConnect(ip, uri.port);
      };
    }
    _client = IOClient(client);
  }
  late final IOClient _client;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Komga and DAV listings use POST and PROPFIND. Book bytes stream separately.
    final response = await _client.send(request).timeout(_wait);
    if (request.method == 'GET') return response;
    return http.StreamedResponse(
      _bounded(response.stream, _maxPage),
      response.statusCode,
      headers: response.headers,
      contentLength: response.contentLength,
    );
  }

  @override
  void close() => _client.close();
}

Stream<List<int>> _bounded(Stream<List<int>> bytes, int remaining) async* {
  await for (final part in bytes.timeout(_wait)) {
    remaining -= part.length;
    if (remaining < 0) {
      throw const Notice('This response exceeds the size limit.');
    }
    yield part;
  }
}

class _Source {
  _Source(this.kind, this.uri, this.client);
  final String kind;
  final Uri uri;
  final http.Client client;
  RemoteClient? remote;
  String? cookie;
  bool closed = false;
  int version = 0;
  List<Item> items = [];
  List<({String name, String path})> trail = [];
  String? next;
  bool get feed => kind == 'feed' || kind == 'opds';
  bool get torrents => kind == 'qbittorrent';
  Json get view => {
    'kind': kind,
    'host': uri.host,
    'count': items.length,
    'trail': trail.map((e) => e.name).toList(),
    'next': next != null,
    'version': version,
    'items': [
      for (final item in items) {'name': item.name, 'folder': item.folder},
    ],
  };

  void close() {
    if (closed) return;
    closed = true;
    cookie = null;
    client.close();
    remote?.close().ignore();
  }

  Future<http.StreamedResponse> get(
    Uri address, {
    Map<String, String>? form,
  }) async {
    if (feed && !isPublicFeedUri(address)) throw const FormatException();
    final request = http.Request(form == null ? 'GET' : 'POST', address)
      ..followRedirects = false;
    if (torrents) {
      request.headers['Referer'] = '${address.origin}/';
      if (cookie != null) request.headers['Cookie'] = cookie!;
      if (form != null) request.bodyFields = form;
    }
    final res = await client.send(request).timeout(_wait);
    if (res.statusCode != 200) {
      res.stream.listen(null).cancel().ignore();
      throw const Notice(
        'The service declined the request. Check its URL and account.',
      );
    }
    return res;
  }

  Uri api(String path) => Uri.parse(
    "${uri.toString().replaceFirst(RegExp(r'/$'), '')}/api/v2/$path",
  );
  Future<void> connect(String user, String password, String fingerprint) async {
    if (uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !uri.hasAuthority ||
        (kind == 'sftp' ? uri.scheme != 'sftp' : uri.scheme != 'https') ||
        (!feed && uri.hasQuery)) {
      throw const Notice(
        'Use a secure server URL without embedded credentials.',
      );
    }
    if (torrents) {
      if (user.isNotEmpty || password.isNotEmpty) {
        final res = await get(
          api('auth/login'),
          form: {'username': user, 'password': password},
        );
        final reply = await utf8.decoder
            .bind(_bounded(res.stream, 1024))
            .join();
        cookie = res.headers['set-cookie']?.split(';').first;
        if (reply.trim() != 'Ok.' || cookie == null) {
          throw const Notice('Check your qBittorrent credentials.');
        }
      }
    } else if (!feed) {
      if (kind == 'sftp' &&
          !RegExp(r'^SHA256:[a-zA-Z0-9+/]{43}$').hasMatch(fingerprint)) {
        throw const Notice(
          'Enter the SHA256 host fingerprint from your SFTP administrator.',
        );
      }
      remote = RemoteClient(
        Server.values.byName(kind),
        uri,
        user,
        password,
        client: client,
      );
      await remote!
          .connect((shown) async => shown.split('\n').last == fingerprint)
          .timeout(_wait);
    }
    await browse([(name: 'Home', path: remote?.root ?? uri.toString())]);
  }

  Future<void> browse(List<({String name, String path})> directory) async {
    final path = directory.last.path;
    List<Item> entries;
    String? more;
    if (feed) {
      final address = Uri.parse(path);
      final res = await get(address);
      final text = await utf8.decoder
          .bind(_bounded(res.stream, 2 << 20))
          .join();
      final result = parseComicFeed(text, address);
      more = result.next?.toString();
      entries = [];
      for (final entry in result.entries) {
        if (entry.enclosure != null) {
          final ext =
              entry.suffix ??
              p.posix.extension(entry.enclosure!.pathSegments.lastOrNull ?? '');
          if (!bookExtensions.contains(ext.toLowerCase())) continue;
          final name = entry.title.toLowerCase().endsWith(ext.toLowerCase())
              ? entry.title
              : entry.title + ext;
          entries.add((
            name: name,
            path: entry.enclosure.toString(),
            folder: false,
          ));
        } else if (entry.catalog != null) {
          entries.add((
            name: entry.title,
            path: entry.catalog.toString(),
            folder: true,
          ));
        }
      }
    } else if (torrents) {
      final res = await get(
        api(
          'torrents/info',
        ).replace(queryParameters: {'filter': 'completed', 'limit': '200'}),
      );
      final list =
          jsonDecode(
                await utf8.decoder.bind(_bounded(res.stream, _maxPage)).join(),
              )
              as List;
      entries = [
        for (final item in list)
          if (item['progress'] == 1 &&
              item['state'] != 'missingFiles' &&
              item['state'] != 'error')
            (name: item['name'] as String, path: '', folder: false),
      ];
    } else {
      entries = await remote!.list(path).timeout(_wait);
      if (remote!.more) more = (int.parse(path) + 1).toString();
    }
    if (closed) throw const Notice('This connection has closed.');
    if (entries.length > 5000) {
      throw const Notice('Open a smaller folder with up to 5,000 entries.');
    }
    items = entries;
    trail = directory;
    next = more;
    version++;
  }

  Stream<List<int>> read(Item item) async* {
    if (remote != null) {
      yield* remote!.read(item);
    } else if (feed) {
      final res = await get(Uri.parse(item.path));
      if (res.headers['content-type']?.contains('text/html') == true &&
          !{'.html', '.htm'}.contains(p.extension(item.name).toLowerCase())) {
        res.stream.listen(null).cancel().ignore();
        throw const Notice('The feed returned a web page instead of a book.');
      }
      yield* res.stream;
    }
  }
}

// An import is bound to one listing and lives only for its browser session.
// Completed batches retain display names and results, never source URLs.
class _Batch {
  _Batch(this.id, this.kind, this.destination, List<Item> items)
    : rows = [
        for (final item in items)
          <String, dynamic>{'name': item.name, 'status': 'pending', 'bytes': 0},
      ];
  final int id;
  final String kind, destination;
  final List<Json> rows;
  bool running = true, stopping = false;
  String? notice;
  Json get status => {
    'id': id,
    'kind': kind,
    'destination': destination,
    'running': running,
    'stopping': stopping,
    'items': rows,
    if (notice != null) 'notice': notice,
  };
}

/// A session owns all of its live service clients. The browser can select only
/// entries in the last server-side listing, never arbitrary download paths.
class Connections {
  Connections(this.host, {this.makeClient});
  final HeadlessShelf host;
  final http.Client Function(bool feed)? makeClient;
  final _clients = <String, _Source>{};
  final _opening = <_Source>{};
  final _busy = <String>{};
  int _serial = 0;
  _Batch? _batch;
  Json? get progress => _batch?.status;
  void stopImport(int id) {
    final batch = _batch;
    if (batch == null || batch.id != id) {
      throw const Notice('This import is no longer active.');
    }
    if (batch.running) {
      batch.stopping = true;
    } else {
      _batch = null;
    }
  }

  bool _closed = false;
  static const kinds = {
    'komga',
    'webdav',
    'sftp',
    'feed',
    'opds',
    'qbittorrent',
  };
  List<Json> get status => [
    for (final s in _clients.values) {'kind': s.kind, 'host': s.uri.host},
  ];

  void close() {
    _closed = true;
    _batch?.stopping = true;
    for (final c in [..._clients.values, ..._opening]) {
      c.close();
    }
    _clients.clear();
    _opening.clear();
  }

  Future<Json> run(Json args) async {
    final kind = args['kind'] as String;
    final op = args['action'] as String;
    if (_closed || !kinds.contains(kind)) throw const FormatException();
    final batch = _batch;
    if (batch != null &&
        batch.running &&
        (op == 'enqueue' ||
            op == 'download' ||
            kind == batch.kind && op != 'view')) {
      throw const Notice(
        'An import is in progress. Wait for it to finish or stop it in Connections.',
      );
    }
    if (!_busy.add(kind)) {
      throw const Notice('Wait for the current operation to finish.');
    }
    try {
      if (op == 'disconnect') {
        _clients.remove(kind)?.close();
        return {};
      }
      if (op == 'connect') {
        final uri = Uri.parse((args['address'] as String).trim());
        final source = _Source(
          kind,
          uri,
          (makeClient ?? _Client.new)(kind == 'feed' || kind == 'opds'),
        );
        _opening.add(source);
        try {
          await source.connect(
            args['username'] ?? '',
            args['password'] ?? '',
            args['fingerprint'] ?? '',
          );
          if (_closed) throw const Notice('Sign in again.');
          _clients.remove(kind)?.close();
          _clients[kind] = source;
          return source.view;
        } catch (_) {
          source.close();
          rethrow;
        } finally {
          _opening.remove(source);
        }
      }
      final source = _clients[kind];
      if (source == null) {
        throw const Notice('Reconnect to this service first.');
      }
      if (op == 'view') return source.view;
      if (args['version'] != source.version) {
        throw const Notice('Refresh this listing first.');
      }
      final trail = source.trail;
      switch (op) {
        case 'refresh':
          await source.browse(trail);
        case 'back':
          await source.browse(trail.sublist(0, trail.length - 1));
        case 'next':
          await source.browse([
            ...trail,
            (name: 'Next page', path: source.next!),
          ]);
        case 'open':
          final item = source.items[args['index']];
          if (!item.folder || trail.length >= 64) throw const FormatException();
          await source.browse([...trail, (name: item.name, path: item.path)]);
        case 'enqueue':
          final ids = (args['indices'] as List).cast<int>();
          if (source.torrents ||
              ids.isEmpty ||
              ids.length > 50 ||
              ids.toSet().length != ids.length) {
            throw const Notice(
              'Select up to 50 different books from this listing.',
            );
          }
          final items = [for (final i in ids) source.items[i]];
          if (items.any((item) => item.folder)) throw const FormatException();
          final private = args['private'] as bool;
          final folder = args['folder'] as String?;
          final mount = args['mount'] as String;
          _destination(private, folder, mount);
          final job = _Batch(
            ++_serial,
            kind,
            folder == null ? mount : '$mount/$folder',
            items,
          );
          _batch = job;
          unawaited(_transfer(job, source, items, private, folder, mount));
          return job.status;
        case 'download':
          final item = source.items[args['index']];
          if (source.torrents || item.folder) throw const FormatException();
          await _save(
            source,
            item,
            args['private'] as bool,
            args['folder'] as String?,
          );
        default:
          throw const FormatException();
      }
      return source.view;
    } on Notice {
      rethrow;
    } catch (_) {
      throw const Notice(
        'Could not complete the request. Check the address, certificate, permissions and account.',
      );
    } finally {
      _busy.remove(kind);
    }
  }

  Future<void> _transfer(
    _Batch batch,
    _Source source,
    List<Item> items,
    bool private,
    String? folder,
    String mount,
  ) async {
    var saved = false;
    try {
      for (var i = 0; i < items.length; i++) {
        final row = batch.rows[i];
        if (batch.stopping || _closed) {
          row['status'] = 'cancelled';
          continue;
        }
        row['status'] = 'downloading';
        try {
          await _save(
            source,
            items[i],
            private,
            folder,
            mount: mount,
            batch: batch,
            row: row,
          );
          saved = true;
          row['status'] = 'saved';
        } catch (error) {
          row['status'] = batch.stopping ? 'cancelled' : 'failed';
          if (!batch.stopping) {
            row['error'] = error is Notice
                ? error.text
                : 'Check storage, permissions and the source connection.';
          }
        }
      }
      if (saved) {
        if (host.scanning) await host.scan();
        await host.scan();
      }
    } catch (_) {
      batch.notice =
          'Saved files are on disk. Scan the library again to update it.';
    } finally {
      batch.running = false;
    }
  }

  Directory _destination(bool private, String? folder, String? mount) {
    try {
      return host.destination(private, folder, mount);
    } on FormatException {
      throw const Notice(
        'Check folder access and choose an active download folder.',
      );
    }
  }

  static final _writing = <String>{};
  Future<void> _save(
    _Source source,
    Item item,
    bool private,
    String? folder, {
    String? mount,
    _Batch? batch,
    Json? row,
  }) async {
    final dir = _destination(private, folder, mount);
    final name = item.name
        .replaceAll(
          RegExp(r'[\x00-\x1f/\\:*?"<>|\x7f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        )
        .trim();
    if (!supported(name) ||
        name.startsWith('.') ||
        utf8.encode(name).length > 240) {
      throw const Notice('Choose a supported book with a shorter filename.');
    }
    final target = p.join(dir.path, name);
    if (!_writing.add(target)) {
      throw const Notice('This file is already downloading.');
    }
    Directory? staging;
    try {
      void check() {
        if (_closed || source.closed || batch?.stopping == true) {
          throw const Notice('The connection closed.');
        }
        if (FileSystemEntity.typeSync(target, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const Notice(
            'That filename already exists in the destination.',
          );
        }
      }

      check();
      staging = await dir.createTemp('.incoming-');
      final file = File(p.join(staging.path, 'part'));
      final sink = file.openWrite();
      try {
        await sink.addStream(
          _bounded(source.read(item), 2 << 30).map((part) {
            if (_closed || source.closed || batch?.stopping == true) {
              throw const Notice('Import stopped.');
            }
            if (row != null) row['bytes'] += part.length;
            return part;
          }),
        );
      } finally {
        await sink.close();
      }
      if (file.lengthSync() == 0) {
        throw const Notice('The server returned an empty file.');
      }
      check();
      _destination(
        private,
        folder,
        mount,
      ); // Access may have changed during a long download.
      file.renameSync(target);
      if (batch == null) {
        if (host.scanning) await host.scan();
        await host.scan();
      }
    } finally {
      _writing.remove(target);
      if (staging != null && staging.existsSync()) {
        staging.deleteSync(recursive: true);
      }
    }
  }
}
