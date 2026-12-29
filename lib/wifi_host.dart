part of 'wifi_sync.dart';

class PairRequest {
  PairRequest(this.cert, String pc)
    : id = _pin(cert),
      code = _compare(pc, _pin(cert));
  final String cert, id, code;
  final reply = Completer<bool>();
}

// Older readers rejected the entire response for even one overlong label.
// Keep their display labels within bounds. The PC title and file never change.
String _displayLabel(String value, int max) {
  final clean = value.replaceAll(RegExp(r'[\x00-\x1f]'), ' ');
  if (clean.length <= max) return clean;
  var end = max - 1;
  if (clean.codeUnitAt(end - 1) >= 0xd800 &&
      clean.codeUnitAt(end - 1) <= 0xdbff) {
    end--;
  }
  return '${clean.substring(0, end)}…';
}

class _Source {
  _Source(
    this.file,
    this.book,
    this.folder,
    this.label, {
    this.onlyForDelivery = false,
  });
  final bool onlyForDelivery;
  final DesktopFile file;
  final Book? book;
  final String? folder;
  final Labels label;
  late final id = _hash(file.stamp);
  JsonMap listing(
    String? knownDigest,
    JsonMap? saved, {
    required bool modern,
    int? ticket,
  }) => {
    if (modern && ticket != null) 'ticket': ticket,
    if (modern && onlyForDelivery) 'deliveryOnly': true,
    if (book?.data['translations'] case final Map notes
        when modern && notes.isNotEmpty)
      'notesRev': _hash(jsonEncode(notes)),
    if (book != null && !book!.linked)
      'digest': p.basename(book!.dir.path)
    else
      'digest': ?knownDigest,
    if (book == null && saved != null) 'rev': revisionOf(saved),
    'id': id,
    'size': file.size,
    'name': book?.name ?? file.filename,
    'series': _displayLabel(label.series, modern ? 1024 : 300),
    'issue': _displayLabel(label.issue, modern ? 512 : 100),
    if (book != null && book!.indexed) 'rev': revisionOf(readingState(book!)),
  };
  bool unchanged() {
    final stat = FileStat.statSync(file.path);
    return stat.type == FileSystemEntityType.file &&
        stat.size == file.size &&
        stat.modified.millisecondsSinceEpoch == file.modified;
  }
}

Future<String> _computeDigest(String path) =>
    Isolate.run(() => _digestFile(path));
Future<String> _digestFile(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();

class ShelfHost extends WifiNode {
  ShelfHost(
    Shelf shelf,
    this.manager, {
    WifiIdentity? identity,
    bool network = true,
    this.port = shelfPort,
  }) : super(shelf, network, identity);
  final Manager manager;
  final int port;
  HttpServer? _server;
  SecurityContext? _context;
  BonsoirBroadcast? _broadcast;
  _LanProbe? _lan;
  Timer? _timer;
  PairRequest? pending;
  bool starting = false;
  final addresses = <String>[];
  final seen = <String, DateTime>{};
  bool get pairing => _timer?.isActive == true;
  bool get active => _server != null;
  int? get boundPort => _server?.port;
  bool get enabled => settings['enabled'] == true;
  bool get openPairing => settings['openPairing'] == true;
  bool get _acceptingOpen => openPairing && enabled && active && !closed;
  Map get devices => settings.putIfAbsent('peers', () => <String, dynamic>{});
  String get label => 'Mana Server ${shortId(identity!.pin)}';
  final _indexes = <String, Map<String, _Source>>{};
  final _privateIndexes = <String, Map<String, _Source>>{};
  final _hashes = <String, String>{};
  final _listing = <String>{};
  final _requests = <HttpRequest>{};
  final _trusted = <String>{};

  @override
  Future<void> start() async {
    try {
      restore();
      if (enabled && (openPairing || devices.isNotEmpty)) await _listen();
    } catch (_) {
      changed('Couldn’t restore Wi-Fi sync. Check device storage.');
    }
  }

  void _trust(String cert) {
    if (_trusted.contains(cert)) return;
    final bytes = utf8.encode(cert);
    _context!.setTrustedCertificatesBytes(bytes);
    _context!.setClientAuthoritiesBytes(bytes);
    _trusted.add(cert);
  }

  Future<void> _listen() async {
    if (starting || active || closed) return;
    starting = true;
    changed('Starting Wi-Fi sync…');
    try {
      identity ??= await WifiIdentity.load(create: devices.isEmpty);
      if (closed) return;
      _context = identity!.context();
      _trusted.clear();
      for (final peer in devices.values) {
        _trust(peer['cert']);
      }
      final bind = network
          ? InternetAddress.anyIPv4
          : InternetAddress.loopbackIPv4;
      Future<HttpServer> listen(int value) => HttpServer.bindSecure(
        bind,
        value,
        _context!,
        requestClientCertificate: true,
      );
      try {
        _server = await listen(port);
      } on SocketException {
        await _stop();
        record(
          'Wi-Fi port $port is busy. Close any other copy of Mana Server and try again.',
          warning: true,
        );
        return;
      }
      if (closed) {
        await _stop();
        return;
      }
      _server!.idleTimeout = const Duration(seconds: 30);
      _server!.listen(_handle, onError: (Object _) {});
      addresses.clear();
      if (network) {
        _lan = _LanProbe();
        final advertisedName = _advertisedName(identity!.pin);
        unawaited(_lan!.start(label: advertisedName, port: boundPort));
        for (final nic in await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        )) {
          for (final ip in nic.addresses) {
            try {
              addresses.add(localAddress('${ip.address}:$boundPort').authority);
            } on FormatException {
              continue;
            }
          }
        }
        if (closed) return;
        try {
          final service = BonsoirBroadcast(
            service: BonsoirService(
              name: advertisedName,
              type: _type,
              port: boundPort!,
            ),
          );
          await service.initialize();
          if (closed) return;
          _broadcast = service;
          await service.start();
        } catch (_) {
          changed(
            'On the local network. If this PC doesn’t appear, enter its address.',
          );
          return;
        }
      }
      changed('Ready on your local network');
    } catch (_) {
      await _stop();
      record(
        'Couldn’t start Wi-Fi sync. Check Windows network access and secure storage.',
        warning: true,
      );
    } finally {
      starting = false;
      changed();
    }
  }

  Future<void> setOpenPairing(bool value) async {
    if (closed || value == openPairing) return;
    final previous = enabled;
    settings['openPairing'] = value;
    settings['enabled'] = devices.isEmpty ? value : previous;
    try {
      save();
    } catch (_) {
      settings['openPairing'] = !value;
      settings['enabled'] = previous;
      rethrow;
    }
    if (value && pairing) cancelPairing();
    if (!enabled) {
      changed(
        devices.isEmpty ? 'New readers require approval.' : 'Sharing paused',
      );
      await _stop();
    } else if (active) {
      changed('Ready on your local network');
    } else {
      await _listen();
    }
  }

  Future<void> allowPairing() async {
    if (openPairing) return;
    await _listen();
    if (openPairing || !active || closed || starting) return;
    _timer?.cancel();
    _timer = Timer(const Duration(minutes: 2), cancelPairing);
    changed();
  }

  void cancelPairing() {
    _timer?.cancel();
    pending?.reply.complete(false);
    pending = null;
    if (!enabled || (!openPairing && devices.isEmpty)) unawaited(_stop());
    changed();
  }

  void approve(
    PairRequest request, {
    required bool library,
    required List<String> folders,
  }) {
    if (request != pending || !pairing || (!library && folders.isEmpty)) return;
    try {
      _trust(request.cert);
      devices[request.id] = {
        'cert': request.cert,
        'library': library,
        'folders': folders,
      };
      settings['enabled'] = true;
      save();
      request.reply.complete(true);
      _timer?.cancel();
      pending = null;
      changed('Device approved. Confirm the code on your reader.');
    } catch (_) {
      devices.remove(request.id);
      cancelPairing();
      changed('Couldn’t save the pairing. Try again.');
    }
  }

  Map _deliveries(String id) => devices[id]?['outbox'] as Map? ?? const {};
  int pendingCount(String id) => _deliveries(id).length;
  final pairedProtocol = <String, bool>{};

  // Explicit sends grant this reader access to these exact editions only.
  // Store opaque file stamps and ticket numbers, never a client-supplied path.
  void queueBooks(String id, List<DesktopFile> files) {
    if (!active || !enabled || devices[id] == null || files.isEmpty) {
      throw const FormatException('Turn on sharing in Wi-Fi sync first.');
    }
    final current = {for (final f in manager.files) f.stamp};
    final hidden = shelf.privateEntryIds();
    final outbox = Map<String, dynamic>.from(_deliveries(id));
    final ticket = DateTime.now().microsecondsSinceEpoch;
    for (final file in files) {
      if (!current.contains(file.stamp) ||
          manager.isPrivatePath(file.path) ||
          p.isWithin(shelf.root.path, file.path) ||
          hidden.contains(_hash(p.canonicalize(file.path)))) {
        throw const FormatException(
          'Only available, public files can be queued. Use a one-time transfer for private books.',
        );
      }
      outbox[_hash(file.stamp)] = ticket;
    }
    _setOutbox(id, outbox);
  }

  // Book IDs are content digests or hashes of linked paths. Retain only the
  // edition and local library ID, never the path or any extra folder grant.
  Map _libraryEntries(String id) =>
      devices[id]?['readerBooks'] as Map? ?? const {};
  Future<void> queueLibraryBooks(String id, Iterable<Book> selection) async {
    final books = selection.toSet();
    if (books.isEmpty || devices[id] == null || closed) {
      throw const FormatException(
        'Choose a paired reader and at least one book.',
      );
    }
    final peer = devices[id];
    final files = await _listFiles(
      [],
      books.map((b) => b.path).toList(),
      shelf.root.path,
    );
    if (closed || !identical(devices[id], peer)) {
      throw const FormatException('This reader is no longer paired.');
    }
    final byPath = {for (final f in files) f.path: f};
    final current = shelf.books.toSet();
    final hidden = shelf.privateEntryIds();
    final refs = Map<String, dynamic>.from(_libraryEntries(id));
    final next = Map<String, dynamic>.from(_deliveries(id));
    final ticket = DateTime.now().microsecondsSinceEpoch;
    for (final book in books) {
      final entry = p.basename(book.dir.path);
      final file = byPath[book.path];
      if (!current.contains(book) ||
          file == null ||
          manager.isPrivatePath(book.path) ||
          hidden.contains(entry) ||
          (book.linked && p.isWithin(shelf.root.path, book.path)) ||
          (!book.linked && !p.equals(book.dir.parent.path, shelf.root.path))) {
        throw const FormatException(
          'Choose available books in the main library. Private books need a one-time transfer.',
        );
      }
      final key = _hash(file.stamp);
      refs[key] = entry;
      next[key] = ticket;
    }
    _setOutbox(id, next, refs: refs);
  }

  void _setOutbox(
    String id,
    Map<String, dynamic> next, {
    Map<String, dynamic>? refs,
  }) {
    final peer = devices[id] as Map;
    final before = peer['outbox'];
    final beforeRefs = peer['readerBooks'];
    final entries = refs ?? Map<String, dynamic>.from(_libraryEntries(id));
    entries.removeWhere((key, _) => !next.containsKey(key));
    peer['readerBooks'] = entries;
    peer['outbox'] = next;
    try {
      save();
    } catch (_) {
      peer['readerBooks'] = beforeRefs;
      peer['outbox'] = before;
      rethrow;
    }
    changed();
  }

  void cancelDeliveries(String id) => _setOutbox(id, {});

  void share(String id, bool library, List<String> folders) {
    devices[id]['library'] = library;
    devices[id]['folders'] = folders;
    _indexes.remove(id);
    save();
    changed();
  }

  Future<void> forget(String id) async {
    devices.remove(id);
    _privateIndexes.remove(id);
    seen.remove(id);
    pairedProtocol.remove(id);
    _indexes.remove(id);
    if (devices.isEmpty && !openPairing) settings['enabled'] = false;
    await _stop();
    save();
    if (enabled) await _listen();
    changed('Reader forgotten.');
  }

  Future<void> enable(bool flag) async {
    settings['enabled'] = flag;
    save();
    if (flag) {
      await _listen();
    } else {
      await _stop();
      changed('Sharing paused');
    }
  }

  Future<void> _stop() async {
    _timer?.cancel();
    pending?.reply.complete(false);
    pending = null;
    final old = _server;
    _server = null;
    _lan?.close();
    _lan = null;
    final service = _broadcast;
    _broadcast = null;
    _indexes.clear();
    _privateIndexes.clear();
    await old?.close(force: true);
    try {
      await service?.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    super.dispose();
    unawaited(_stop());
  }

  Future<void> _join(HttpRequest req) async {
    if (!_acceptingOpen) throw const _Status(403);
    final reader = openReader(await _readJson(req, 4096));
    // The owner can close pairing while a request body is in flight.
    if (!_acceptingOpen) throw const _Status(403);
    if (!devices.containsKey(reader.id)) {
      _trust(reader.cert);
      devices[reader.id] = {
        'cert': reader.cert,
        'name': reader.name,
        'library': true,
        'folders': manager.visibleRoots.toList(),
      };
      try {
        save();
      } catch (_) {
        devices.remove(reader.id);
        rethrow;
      }
      changed('Mana Reader ${shortId(reader.id)} paired on this network.');
    }
    // A retry must never replace a reader's existing access selections.
    _reply(req, {'ok': true, 'openPairing': true});
  }

  Future<void> _pair(HttpRequest req) async {
    if (!pairing || pending != null) throw const _Status(403);
    final body = await _readJson(req, 4096);
    final cert = body['cert'];
    if (cert is! String || !pairing || pending != null) {
      throw const _Status(400);
    }
    final request = PairRequest(cert, identity!.pin);
    SecurityContext().setTrustedCertificatesBytes(utf8.encode(cert));
    pending = request;
    changed();
    if (!await request.reply.future) throw const _Status(403);
    _reply(req, {'ok': true});
  }

  bool _allowed(String key, _Source source) {
    final peer = devices[key];
    final f = source.file;
    final book = source.book;
    if (!enabled ||
        peer == null ||
        manager.isPrivatePath(f.path) ||
        (book != null && !shelf.books.contains(book))) {
      return false;
    }
    if (book != null &&
        Directory(
          p.join(shelf.privateRoot.path, p.basename(book.dir.path)),
        ).existsSync()) {
      return false;
    }
    if (source.onlyForDelivery) {
      if (_libraryEntries(key).containsKey(source.id)) {
        return book != null &&
            _deliveries(key).containsKey(source.id) &&
            _libraryEntries(key)[source.id] == p.basename(book.dir.path);
      }
      return _deliveries(key).containsKey(source.id) &&
          manager.files.any((item) => item.stamp == f.stamp) &&
          !Directory(
            p.join(shelf.privateRoot.path, _hash(p.canonicalize(f.path))),
          ).existsSync();
    }
    if (source.folder == null) return peer['library'] == true && book != null;
    return manager.visibleRoots.contains(source.folder) &&
        (peer['folders'] as List).contains(source.folder) &&
        p.isWithin(source.folder!, f.path) &&
        !Directory(
          p.join(shelf.privateRoot.path, _hash(p.canonicalize(f.path))),
        ).existsSync();
  }

  Future<void> _catalog(HttpRequest req, String key) async {
    if (!_listing.add(key)) throw const _Status(409);
    try {
      final peer = devices[key];
      final folders = manager.visibleRoots
          .where((f) => (peer['folders'] as List).contains(f))
          .toList();
      final modern = req.uri.queryParameters['catalog'] == '2';
      final refs = modern ? _libraryEntries(key) : const {};
      final requested = refs.values.toSet();
      final paths = [
        for (final b in shelf.books)
          if (peer['library'] == true ||
              requested.contains(p.basename(b.dir.path)))
            b.path,
      ];
      final root = shelf.root.path;
      final files = await _listFiles(folders, paths, root);
      if (closed || devices[key] != peer || !enabled) throw const _Status(403);
      final hidden = shelf.privateEntryIds();
      final byPath = {for (final book in shelf.books) book.path: book};
      final entries = <String, _Source>{};
      for (final f in files) {
        if (manager.isPrivatePath(f.path)) continue;
        final book = byPath[f.path];
        if (book != null && hidden.contains(p.basename(book.dir.path))) {
          continue;
        }
        final restricted = f.origin.isEmpty && peer['library'] != true;
        if (f.origin.isEmpty &&
            (book == null ||
                restricted &&
                    (!modern ||
                        _libraryEntries(key)[_hash(f.stamp)] !=
                            p.basename(book.dir.path)))) {
          continue;
        }
        if (f.origin.isNotEmpty &&
            (p.isWithin(root, f.path) ||
                !manager.visibleRoots.contains(f.origin) ||
                !(peer['folders'] as List).contains(f.origin) ||
                hidden.contains(_hash(p.canonicalize(f.path))))) {
          continue;
        }
        final source = _Source(
          f,
          book,
          f.origin.isEmpty ? null : f.origin,
          book == null
              ? manager.label(f)
              : (series: book.series, issue: book.issue),
          onlyForDelivery: restricted,
        );
        entries[source.id] = source;
      }
      pairedProtocol[key] = modern;
      var outbox = _deliveries(key);
      if (modern && outbox.isNotEmpty) {
        // If a queued title has since been marked private, do not resume its
        // old delivery when the user later makes it public again.
        final privateIds = manager.privateFiles
            .map((f) => _hash(f.stamp))
            .toSet();
        // A removed, replaced or hidden library entry revokes its grant.
        for (final id in refs.keys) {
          if (!entries.containsKey(id) &&
              identical(refs, _libraryEntries(key))) {
            privateIds.add(id as String);
          }
        }
        if (privateIds.any(outbox.containsKey)) {
          final remaining = Map<String, dynamic>.from(outbox)
            ..removeWhere((id, _) => privateIds.contains(id));
          _setOutbox(key, remaining);
          outbox = remaining;
        }
        for (final f in manager.files) {
          final id = _hash(f.stamp);
          if (!outbox.containsKey(id) ||
              entries.containsKey(id) ||
              _libraryEntries(key).containsKey(id) ||
              manager.isPrivatePath(f.path) ||
              p.isWithin(root, f.path) ||
              hidden.contains(_hash(p.canonicalize(f.path)))) {
            continue;
          }
          final item = _Source(
            f,
            byPath[f.path],
            null,
            manager.label(f),
            onlyForDelivery: true,
          );
          if (item.unchanged()) entries[id] = item;
        }
      }
      // Collapse only verified copies if the preferred source is also
      // authorized for this reader. A scoped share or a queued delivery
      // must never disappear just because another copy exists on this PC.
      if (manager.repeated.isNotEmpty) {
        final visible = entries.values
            .where((s) => !s.onlyForDelivery)
            .map((s) => s.file.stamp)
            .toSet();
        entries.removeWhere((id, s) {
          final keep = manager.repeated[s.file.stamp];
          return keep != null &&
              visible.contains(keep.stamp) &&
              !s.onlyForDelivery &&
              !outbox.containsKey(id) &&
              s.book == null;
        });
      }
      _indexes[key] = entries;
      final states = settings['positions'] as Map?;
      final rows = <JsonMap>[];
      var skipped = 0;
      for (final item in entries.values) {
        try {
          final row = item.listing(
            _hashes[item.id],
            states?[item.id],
            modern: modern,
            ticket: outbox[item.id],
          );
          // Also protect older readers which validate the list as a whole.
          RemoteTitle(row);
          rows.add(row);
        } on FormatException {
          skipped++;
        } on TypeError {
          skipped++;
        }
      }
      final first = !seen.containsKey(key);
      seen[key] = DateTime.now();
      if (first) {
        record('Mana Reader ${shortId(key)} connected');
      } else {
        changed('Connected to Mana Reader');
      }
      _reply(req, {
        'books': rows,
        'skipped': skipped,
        if (modern) 'privateDelivery': true,
        if (modern && req.uri.queryParameters['layouts'] == '1')
          'layouts': _sharedLayouts(entries.values),
      });
    } finally {
      _listing.remove(key);
    }
  }

  // Keep network streams and UI listeners out of the worker's closure.
  static Future<List<DesktopFile>> _listFiles(
    List<String> folders,
    List<String> paths,
    String root,
  ) => Isolate.run(() => _collect(folders, paths, root));

  static List<DesktopFile> _collect(
    List<String> folders,
    List<String> paths,
    String root,
  ) {
    final files = folders.isEmpty
        ? <DesktopFile>[]
        : discover(folders, exclude: root).files;
    for (final path in paths) {
      final stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.file && stat.size > 0) {
        files.add(
          DesktopFile(
            path,
            stat.size,
            stat.modified.millisecondsSinceEpoch,
            '',
          ),
        );
      }
    }
    return files;
  }

  void _reply(HttpRequest req, JsonMap data) {
    req.response.headers.contentType = ContentType.json;
    req.response.add(utf8.encode(jsonEncode(data)));
  }

  Future<void> _handle(HttpRequest req) async {
    var streaming = false;
    try {
      if (_requests.length >= 8) throw const _Status(429);
      _requests.add(req);
      final address = req.connectionInfo!.remoteAddress;
      localAddress(address.address);
      final path = req.uri.path;
      if (path == '/pair-ready' && req.method == 'GET') {
        req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        _reply(req, {
          'open': pairing && pending == null,
          'openPairing': _acceptingOpen,
        });
        return;
      }
      if (path == '/pair-open' && req.method == 'POST') return await _join(req);
      if (path == '/pair' && req.method == 'POST') return await _pair(req);
      final cert = req.certificate;
      if (cert == null || !enabled) throw const _Status(403);
      final key = sha256.convert(cert.der).toString();
      if (!devices.containsKey(key)) throw const _Status(403);
      if (path == '/books' && req.method == 'GET') {
        return await _catalog(req, key);
      }
      if (path == '/private-books' && req.method == 'GET') {
        return await _privateCatalog(req, key);
      }
      final hidden = path == '/private-file' || path == '/private-info';
      final source = (hidden
          ? _privateIndexes
          : _indexes)[key]?[req.uri.queryParameters['id']];
      bool granted(_Source item) =>
          hidden ? _privateAllowed(key, item) : _allowed(key, item);
      if (source == null || !granted(source) || !source.unchanged()) {
        throw const _Status(404);
      }
      final file = source.file;
      final book = source.book;
      if (path == '/private-info' && req.method == 'GET') {
        final digest = _hashes[source.id] ??= await _computeDigest(file.path);
        if (!granted(source) || !source.unchanged()) throw const _Status(409);
        _reply(req, {'digest': digest});
        return;
      }
      if (path == '/layout' && req.method == 'POST') {
        return await _acceptLayout(req, key, source);
      }
      if (path == '/received' && req.method == 'POST') {
        final receipt = await _readJson(req, 1024);
        final next = Map<String, dynamic>.from(_deliveries(key));
        if (!_allowed(key, source) ||
            !next.containsKey(source.id) ||
            next[source.id] != receipt['ticket'] ||
            _hashes[source.id] == null ||
            _hashes[source.id] != receipt['digest']) {
          throw const _Status(409);
        }
        next.remove(source.id);
        _setOutbox(key, next);
        if (source.onlyForDelivery) _indexes[key]?.remove(source.id);
        record('Delivery confirmed by Mana Reader ${shortId(key)}');
        _reply(req, {'ok': true});
        return;
      }
      if ((path == '/file' || path == '/private-file') && req.method == 'GET') {
        final offset =
            int.tryParse(req.uri.queryParameters['offset'] ?? '') ?? -1;
        if (offset < 0 || offset >= file.size) throw const _Status(416);
        streaming = true;
        if (offset > 0) req.response.statusCode = 206;
        req.response.contentLength = file.size - offset;
        req.response.headers.contentType = ContentType.binary;
        var check = 0;
        await req.response.addStream(
          File(file.path).openRead(offset, file.size).map((chunk) {
            if (check <= 0) {
              if (!granted(source) || !source.unchanged()) {
                throw const _Status(409);
              }
              check = 1 << 20;
            }
            check -= chunk.length;
            return chunk;
          }),
        );
        if (enabled && devices.containsKey(key)) {
          record('Sent a book to Mana Reader ${shortId(key)}');
        }
        return;
      }
      if (path != '/state') throw const _Status(404);
      if (book?.reading == true) throw const _Status(409);
      if (book != null && !book.indexed) await book.prepare();
      final id = source.id;
      final digest = _hashes[id] ??= await _computeDigest(file.path);
      final update = req.method == 'POST'
          ? await _readJson(req, 512 * 1024)
          : null;
      if (!_allowed(key, source) ||
          !source.unchanged() ||
          book?.reading == true) {
        throw const _Status(409);
      }
      // Watched files can be shared before being opened in Windows Reader.
      // Remember their position separately until a matching book is linked.
      final states =
          settings.putIfAbsent('positions', () => <String, dynamic>{}) as Map;
      JsonMap? state = states[id];
      if (book != null) {
        if (state != null &&
            book.touched == 0 &&
            state['count'] == book.count) {
          applyReading(book, state);
          refreshLibrary?.call();
        }
        if (states.remove(id) != null) save();
        state = readingState(book);
      }
      if (update != null) {
        if (update['digest'] != digest ||
            update['base'] != (state == null ? null : revisionOf(state))) {
          throw const _Status(409);
        }
        final next = checkedReading(
          update['state'],
          book?.count ?? state?['count'] ?? update['state']['count'],
        );
        if (book != null) {
          applyReading(book, next);
          refreshLibrary?.call();
        } else {
          states[id] = next;
          save();
        }
        state = next;
      }
      _reply(req, {
        'digest': digest,
        'state': state,
        if (req.method == 'GET' &&
            req.uri.queryParameters['notes'] == '1' &&
            book != null)
          'translations': ?book.data['translations'],
        'metadata': encodeTransferCatalog(manager.matches[file.stamp]),
      });
    } on _Status catch (e) {
      if (!streaming) req.response.statusCode = e.code;
      if (streaming) {
        record(
          'Transfer paused. Check sharing and the source file.',
          warning: true,
        );
      }
    } catch (_) {
      if (!streaming) req.response.statusCode = 400;
      if (streaming) {
        record(
          'Transfer interrupted. Reconnect the reader to resume.',
          warning: true,
        );
      }
    } finally {
      _requests.remove(req);
      try {
        await req.response.close();
      } catch (_) {}
    }
  }
}

class _Status implements Exception {
  const _Status(this.code);
  final int code;
}
