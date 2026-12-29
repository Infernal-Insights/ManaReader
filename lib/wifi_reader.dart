part of 'wifi_sync.dart';

final _validId = RegExp(r'^[0-9a-f]{64}$');

class RemoteTitle {
  RemoteTitle(JsonMap data)
    : id = data['id'],
      name = data['name'],
      size = data['size'],
      series = data['series'],
      issue = data['issue'],
      deliveryOnly = data['deliveryOnly'] == true,
      ticket = data['ticket'],
      notesRevision = data['notesRev'],
      digest = data['digest'],
      revision = data['rev'] {
    if (!_validId.hasMatch(id) ||
        size <= 0 ||
        !supported(name) ||
        name.length > 512 ||
        name.contains(RegExp(r'[/\\]')) ||
        series.length > 1024 ||
        issue.length > 512 ||
        (digest != null && !_validId.hasMatch(digest!)) ||
        (ticket != null && ticket! <= 0) ||
        (notesRevision != null && !_validId.hasMatch(notesRevision!)) ||
        RegExp(r'[\x00-\x1f]').hasMatch(name + series + issue)) {
      throw const FormatException();
    }
  }
  final String id, name, series, issue;
  final int size;
  final int? ticket;
  final bool deliveryOnly;
  final String? revision, digest, notesRevision;
  String get title => series.trim().isEmpty ? name : '$series $issue'.trim();
  late final collection = keyFor(series).isEmpty ? id : _hash(keyFor(series));
  late final searchable = '$series $issue $name'.toLowerCase();
}

// Parse independently so one unsupported file cannot hide the library.
class RemoteCatalog {
  RemoteCatalog.fromJson(JsonMap data) {
    layouts = data['layouts'] as JsonMap?;
    supportsPrivate = data['privateDelivery'] == true;
    final rows = data['books'];
    if (rows is! List) throw const FormatException('Invalid library response');
    if (data['skipped'] case final int count) skipped = count;
    final seen = <String>{};
    for (final row in rows) {
      if (row is! JsonMap) {
        skipped++;
        continue;
      }
      try {
        final item = RemoteTitle(row);
        if (seen.add(item.id)) books.add(item);
      } on FormatException {
        skipped++;
      } on TypeError {
        skipped++;
      }
    }
    books.sort((a, b) {
      final series = compareNatural(
        a.series.toLowerCase(),
        b.series.toLowerCase(),
      );
      if (series != 0) return series;
      final issue = compareNatural(a.issue, b.issue);
      return issue != 0 ? issue : compareNatural(a.name, b.name);
    });
  }
  late final JsonMap? layouts;
  late final bool supportsPrivate;
  final books = <RemoteTitle>[];
  int skipped = 0;
}

class _Connection {
  _Connection(this.uri, this.pin, SecurityContext ctx, HttpOverrides? overrides)
    : client = overrides?.createHttpClient(ctx) ?? HttpClient(context: ctx) {
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 5);
    client.badCertificateCallback = (cert, host, port) =>
        host == uri.host &&
        port == uri.port &&
        sha256.convert(cert.der).toString() == pin;
  }
  final Uri uri;
  final String pin;
  final HttpClient client;

  Future<HttpClientResponse> request(
    String path, {
    JsonMap? data,
    Map<String, String>? params,
    Duration wait = _timeout,
  }) async {
    final req = await client
        .openUrl(
          data == null ? 'GET' : 'POST',
          uri.replace(path: path, queryParameters: params),
        )
        .timeout(_timeout);
    req.followRedirects = false;
    if (data != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(data)));
    }
    final response = await req.close().timeout(wait);
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>().timeout(_timeout);
      throw _Status(response.statusCode);
    }
    return response;
  }

  Future<JsonMap> state(String id, [JsonMap? update]) async => _readJson(
    await request(
      '/state',
      params: {'id': id, if (update == null) 'notes': '1'},
      data: update,
      wait: const Duration(minutes: 10),
    ),
    2 * 1024 * 1024,
  );
  void close() => client.close(force: true);
}

class ReaderLink extends WifiNode with WidgetsBindingObserver {
  ReaderLink(
    Shelf shelf, {
    WifiIdentity? identity,
    bool network = true,
    this.overrides,
  }) : super(shelf, network, identity);
  final HttpOverrides? overrides;
  final found = <String, String>{};
  final catalog = <RemoteTitle>[];
  int skipped = 0, catalogVersion = 0;
  String? transferring;
  bool hasCatalog = false;
  bool _delivered = false;
  final conflicts = <String, ({int pc, int reader})>{};
  final _choice = <String, bool>{};
  final layoutConflicts = <String, LayoutConflict>{};
  final _layoutChoice = <String, ({LayoutConflict value, bool usePC})>{};
  BonsoirDiscovery? _search;
  StreamSubscription? _events;
  Timer? _timer;
  Timer? _soon;
  _Connection? _current;
  bool busy = false, _foreground = true, browsing = false, _discovering = false;
  bool Function()? libraryReady;
  String? pairingCode;
  bool approved = false;
  Uri? _candidate;
  String? _candidatePin;
  int _generation = 0;
  String? get pc => settings['pc'];
  String? get endpoint => settings['address'];
  bool get automatic => settings['automatic'] != false;
  bool get all => settings['all'] == true;
  bool get nextVolume => settings['next'] == true;
  bool get removeFinished => settings['remove'] == true;
  int get limit => settings['limit'] ?? (4 << 30);
  List get series => settings.putIfAbsent('series', () => <String>[]);
  Map get _history => settings.putIfAbsent('items', () => <String, dynamic>{});
  List get _queue => settings.putIfAbsent('queue', () => <String>[]);
  bool queued(RemoteTitle item) =>
      _queue.contains(item.id) || (item.ticket != null && local(item) == null);
  bool followed(RemoteTitle item) => series.contains(item.collection);
  int get used => shelf.books.fold(
    settings['reservedBytes'] as int? ?? 0,
    (n, b) =>
        n +
        (b.data['wifiOwner'] == pc && pc != null
            ? (b.data['wifiBytes'] as int? ?? 0)
            : 0),
  );
  Map<String, Book> _copies = {};
  void _index() => _copies = {
    for (final b in shelf.books)
      if (!b.linked) p.basename(b.dir.path): b,
  };
  Book? local(RemoteTitle item) => _copies[_history[item.id]?['digest']];
  void refreshCopies() {
    _index();
  }

  bool get _ready =>
      !closed && _foreground && (browsing || (libraryReady?.call() ?? true));

  @override
  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      restore();
      if (pc != null && automatic) {
        await _resume();
      }
    } catch (_) {
      changed('Couldn’t restore the connection. Check device storage.');
    }
  }

  Future<void> _resume() async {
    if (closed || !_foreground || pc == null || !automatic) return;
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(sync()),
    );
    unawaited(discover());
    schedule();
  }

  void schedule() {
    if (pc == null || !automatic || closed) return;
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 650), () => unawaited(sync()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      unawaited(_resume());
      if (browsing) unawaited(discover());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _cancel();
      unawaited(_stopDiscovery());
    }
  }

  _LanProbe? _lan;
  void _found(String host, String name) {
    if (closed ||
        found[host] == name ||
        (found.length >= 32 && !found.containsKey(host))) {
      return;
    }
    found[host] = name;
    if (pc != null && name.startsWith('Mana Server ${shortId(pc!)}')) {
      schedule();
    }
    changed();
  }

  Future<void> discover() async {
    if (!network || closed || !_foreground || _search != null || _discovering) {
      return;
    }
    _discovering = true;
    if (_lan == null) {
      _lan = _LanProbe();
      unawaited(_lan!.start(found: _found));
    }
    try {
      final search = BonsoirDiscovery(type: _type);
      await search.initialize();
      if (closed || !_foreground || (!browsing && (pc == null || !automatic))) {
        return;
      }
      _search = search;
      _events = search.eventStream!.listen((event) async {
        final service = event.service;
        if (closed || _search != search || service == null) return;
        final name = _discoveredName(service.name);
        if (name == null) return;
        if (event is BonsoirDiscoveryServiceFoundEvent) {
          try {
            await service.resolve(search.serviceResolver);
          } catch (_) {}
        } else if (event is BonsoirDiscoveryServiceResolvedEvent ||
            event is BonsoirDiscoveryServiceUpdatedEvent) {
          for (final address in service.hostAddresses) {
            try {
              final host = localAddress('$address:${service.port}').authority;
              _found(host, name);
            } on FormatException {
              continue;
            }
          }
        } else if (event is BonsoirDiscoveryServiceLostEvent) {
          found.removeWhere((_, v) => v == name);
          changed();
        }
      }, onError: (Object _) {});
      await search.start();
    } catch (_) {
      // Keep the broadcast fallback available even when Bonjour is off.
      final events = _events;
      _events = null;
      _search = null;
      await events?.cancel();
    } finally {
      _discovering = false;
    }
  }

  Future<void> _stopDiscovery() async {
    _lan?.close();
    _lan = null;
    final search = _search;
    _search = null;
    found.clear();
    final events = _events;
    _events = null;
    await events?.cancel();
    try {
      await search?.stop();
    } catch (_) {}
  }

  void _cancel() {
    _generation++;
    _soon?.cancel();
    _timer?.cancel();
    _current?.close();
    _current = null;
    cancelPair();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
    _cancel();
    unawaited(_stopDiscovery());
  }

  void cancelPair() {
    if (pc == null) {
      _generation++;
      _current?.close();
    }
    pairingCode = null;
    approved = false;
    _candidate = null;
    _candidatePin = null;
  }

  Future<void> pair(String address, {String? deviceName}) async {
    if (busy || pc != null) return;
    busy = true;
    bool joiningOpen = false;
    final generation = ++_generation;
    changed('Contacting Mana Server…');
    try {
      final uri = localAddress(address);
      identity ??= await WifiIdentity.load(newPair: true);
      final peer = await TransferPeer.inspect(uri);
      if (generation != _generation) return;
      final connection = _current = _Connection(
        uri,
        peer.fingerprint,
        SecurityContext(),
        overrides,
      );
      try {
        final ready = await _readJson(
          await connection.request('/pair-ready'),
          1024,
        );
        if (generation != _generation) return;
        // Older servers use "open" only for the timed approval window.
        joiningOpen = ready['openPairing'] == true;
        if (!joiningOpen && ready['open'] != true) {
          changed('Choose Pair a reader in Mana Server, then try again.');
          return;
        }
      } on _Status catch (error) {
        // Older Mana Server releases do not have the readiness endpoint.
        if (error.code != 403 && error.code != 404) rethrow;
      }
      if (generation != _generation) return;
      _candidate = uri;
      _candidatePin = peer.fingerprint;
      if (joiningOpen) {
        changed('Joining open Mana Server…');
      } else {
        pairingCode = _compare(peer.fingerprint, identity!.pin);
        changed('Compare this code in Mana Server. Only approve a match.');
      }
      final result = await _readJson(
        await connection.request(
          joiningOpen ? '/pair-open' : '/pair',
          data: {
            'cert': identity!.cert,
            if (joiningOpen)
              'name': deviceName ?? 'Mana Reader ${shortId(identity!.pin)}',
          },
          wait: joiningOpen ? _timeout : const Duration(minutes: 2),
        ),
        1024,
      );
      if (generation != _generation) return;
      if (result['ok'] != true ||
          (joiningOpen && result['openPairing'] != true)) {
        throw const FormatException('Pairing was not accepted.');
      }
      approved = true;
      if (!joiningOpen) {
        changed('Approval received. Do the codes match?');
      }
    } catch (_) {
      if (generation == _generation) {
        cancelPair();
        changed(
          joiningOpen
              ? 'Couldn’t join. Check that Open pairing is on and this reader isn’t paused.'
              : 'Couldn’t pair. Choose Pair a reader in Mana Server and try again on the same Wi-Fi.',
        );
      }
    } finally {
      _current?.close();
      _current = null;
      busy = false;
      changed();
    }
    if (joiningOpen && approved && generation == _generation) {
      await confirmPair();
    }
  }

  Future<void> confirmPair() async {
    if (!approved || _candidate == null || busy) return;
    settings.addAll({'pc': _candidatePin, 'address': _candidate!.authority});
    try {
      save();
    } catch (_) {
      settings.clear();
      changed('Couldn’t remember this server. Check device storage.');
      return;
    }
    cancelPair();
    await _resume();
    await sync(manual: true);
  }

  void leavePage() {
    browsing = false;
    if (pc == null) cancelPair();
    if (pc == null || !automatic) unawaited(_stopDiscovery());
  }

  Future<void> forget() async {
    _cancel();
    await _stopDiscovery();
    if (_config.existsSync()) _config.deleteSync();
    settings.clear();
    if (network) identity = null;
    catalog.clear();
    catalogVersion = 0;
    hasCatalog = false;
    skipped = 0;
    _copies.clear();
    conflicts.clear();
    _choice.clear();
    layoutConflicts.clear();
    _layoutChoice.clear();
    await _cleanPartials();
    await _cleanPartials(
      null,
      Directory(p.join(shelf.privateRoot.path, '.wifi-incoming')),
    );
    changed('Disconnected. Downloaded books stay on this device.');
    if (browsing) unawaited(discover());
  }

  void option(String key, dynamic value) {
    if (key == 'syncLayouts' && value == false) {
      layoutConflicts.clear();
      _layoutChoice.clear();
    }
    settings[key] = value;
    save();
    if (key == 'automatic') {
      if (automatic) {
        unawaited(_resume());
      } else {
        _cancel();
        unawaited(_stopDiscovery());
      }
    } else {
      schedule();
    }
    changed();
  }

  void follow(RemoteTitle item) {
    if (!series.remove(item.collection)) series.add(item.collection);
    save();
    changed();
    schedule();
  }

  void download(RemoteTitle item) {
    if (busy) return;
    if (_queue.remove(item.id)) {
      save();
      changed();
    } else {
      unawaited(downloadBooks([item]));
    }
  }

  Future<void> downloadBooks(Iterable<RemoteTitle> items) async {
    if (pc == null || busy) return;
    final queue = _queue.toSet();
    for (final item in items) {
      if (local(item) == null) queue.add(item.id);
    }
    settings['queue'] = queue.toList();
    save();
    await sync(manual: true);
  }

  void resolve(RemoteTitle item, bool usePC) {
    _choice[item.id] = usePC;
    unawaited(sync(manual: true));
  }

  String? _addressHint;
  Future<void> tryAddress(String input) async {
    if (busy || pc == null) return;
    try {
      _addressHint = localAddress(input).authority;
      await sync(manual: true);
    } on FormatException {
      changed(
        'Server unavailable. Enter the local address shown in Mana Server.',
      );
    } finally {
      _addressHint = null;
    }
  }

  Future<(_Connection, RemoteCatalog)> _connect(int generation) async {
    identity ??= await WifiIdentity.load(create: false);
    final name = 'Mana Server ${shortId(pc!)}';
    final candidates = <String>{
      ?_addressHint,
      ?endpoint,
      ...found.keys.where((key) => found[key]!.startsWith(name)).take(5),
    };
    Object? last;
    for (final address in candidates) {
      if (generation != _generation) break;
      final connection = _current = _Connection(
        localAddress(address),
        pc!,
        identity!.context(),
        overrides,
      );
      try {
        final response = await connection.request(
          '/books',
          params: {'catalog': '2', if (syncLayouts) 'layouts': '1'},
          wait: const Duration(minutes: 2),
        );
        final result = await _readJson(response, 32 * 1024 * 1024);
        final titles = await _parseCatalog(result);
        if (generation != _generation) throw const _Status(409);
        settings['address'] = address;
        return (connection, titles);
      } catch (e) {
        last = e;
        connection.close();
      }
    }
    throw last ?? const SocketException('Unavailable');
  }

  static Future<RemoteCatalog> _parseCatalog(JsonMap json) =>
      Isolate.run(() => RemoteCatalog.fromJson(json));

  Directory get _incoming =>
      Directory(p.join(shelf.root.path, '.wifi-incoming'));
  Future<void> _cleanPartials([String? keep, Directory? folder]) async {
    final incoming = folder ?? _incoming;
    if (!await incoming.exists()) return;
    await for (final file in incoming.list(followLinks: false)) {
      final name = p.basename(file.path);
      if (file is File && _validId.hasMatch(name) && name != keep) {
        await file.delete();
      }
    }
  }

  Future<Book?> _download(
    _Connection connection,
    RemoteTitle item,
    JsonMap info,
    int generation, {
    Shelf? privateShelf,
  }) async {
    final target = privateShelf ?? shelf;
    final hidden = privateShelf != null;
    final digest = info['digest'] as String;
    if (!_validId.hasMatch(digest)) throw const FormatException();
    if (!hidden && _copies[digest] != null) return _copies[digest];
    if (!hidden &&
        Directory(p.join(shelf.privateRoot.path, digest)).existsSync()) {
      return null;
    }
    final incoming = Directory(p.join(target.root.path, '.wifi-incoming'));
    final file = File(p.join(incoming.path, digest));
    await incoming.create(recursive: true);
    var offset = await file.exists() ? await file.length() : 0;
    if (offset > item.size) {
      await file.delete();
      offset = 0;
    }
    final free = await freeBytes(shelf.root);
    final reserve = math.max(32 << 20, DeviceBudget.current.reserve);
    if (used + item.size > limit ||
        free != null && free - reserve < item.size - offset) {
      throw const _Status(507);
    }
    if (!_ready || _generation != generation) throw const _Status(409);
    await _cleanPartials(digest, incoming);
    if (offset < item.size) {
      final response = await connection.request(
        hidden ? '/private-file' : '/file',
        params: {'id': item.id, 'offset': '$offset'},
      );
      if (response.contentLength != item.size - offset ||
          (offset > 0 && response.statusCode != 206)) {
        throw const FormatException();
      }
      final out = await file.open(mode: FileMode.append);
      var previous = -1;
      try {
        await for (final bytes in response.timeout(
          const Duration(seconds: 30),
        )) {
          if (generation != _generation) throw const _Status(409);
          if (offset + bytes.length > item.size) throw const FormatException();
          await out.writeFrom(bytes);
          offset += bytes.length;
          final percent = offset * 100 ~/ item.size;
          if (previous != percent) {
            changed(
              hidden
                  ? 'Receiving book · $percent%'
                  : 'Downloading ${item.name} · $percent%',
            );
            previous = percent;
          }
        }
      } finally {
        await out.close();
      }
    }
    if (offset != item.size || !_ready || generation != _generation) {
      throw const _Status(409);
    }
    changed(hidden ? 'Verifying download…' : 'Verifying ${item.name}…');
    final owner = pc!;
    Book? equivalent;
    final added = await target.add(
      onEquivalent: (book) => equivalent = book,
      item.name,
      const Stream.empty(),
      completedDownload: file,
      expectedHash: digest,
      match: decodeTransferCatalog(info['metadata']),
      override: item.series.isEmpty
          ? null
          : (series: item.series, issue: item.issue),
      prepareRestoredBook: (b) async {
        if (generation != _generation ||
            hidden &&
                (!_ready ||
                    !receivePrivate ||
                    !PrivateAccess(shelf.root).readyForDelivery)) {
          throw const _Status(409);
        }
        b.data.addAll({'wifiOwner': owner, 'wifiBytes': item.size});
      },
    );
    if (!hidden && added != null) {
      _copies[digest] = added;
      catalogVersion++;
      refreshLibrary?.call();
    }
    return added ?? equivalent;
  }

  bool _hasProgress(JsonMap state) =>
      state['opened'] != 0 ||
      state['index'] != 0 ||
      state['done'] == true ||
      state['favorite'] == true ||
      state['stars'] != 0 ||
      state.values.whereType<List>().any((list) => list.isNotEmpty);

  Future<void> _reconcile(
    _Connection connection,
    RemoteTitle item,
    Book book,
    JsonMap info,
    int generation,
  ) async {
    if (!_ready ||
        generation != _generation ||
        book.reading ||
        !shelf.books.contains(book)) {
      return;
    }
    final digest = info['digest'];
    if (digest != p.basename(book.dir.path)) throw const FormatException();
    final record = _history[item.id] as JsonMap;
    // A tablet receives finished notes from its trusted PC. No OCR or
    // inference runs on the receiving device. Retain any device-only pages.
    if (info['translations'] case final Map notes when notes.isNotEmpty) {
      final version = _hash(jsonEncode(notes));
      if (record['notesRev'] != version) {
        book.saveTranslations({
          ...?book.data['translations'] as Map?,
          ...notes,
        });
        record['notesRev'] = version;
        refreshLibrary?.call();
      }
    }
    final base = record['rev'];
    final remote = info['state'] == null
        ? null
        : checkedReading(info['state'], book.count);
    final here = readingState(book);
    final left = revisionOf(here);
    final right = remote == null ? null : revisionOf(remote);
    final choice = _choice.remove(item.id);
    if (left != right) {
      final pull =
          remote != null &&
          (choice == true ||
              choice == null &&
                  (base == left || base == null && !_hasProgress(here)));
      final push =
          remote == null ||
          choice == false ||
          base == right ||
          base == null && !_hasProgress(remote);
      if (pull) {
        applyReading(book, remote);
        refreshLibrary?.call();
      } else if (push) {
        await connection.state(item.id, {
          'state': here,
          'base': right,
          'digest': digest,
        });
        if (generation != _generation ||
            !_ready ||
            book.reading ||
            !shelf.books.contains(book) ||
            revisionOf(readingState(book)) != left) {
          return;
        }
      } else {
        conflicts[item.id] = (
          pc: remote['index'] + 1 as int,
          reader: book.index + 1,
        );
        return;
      }
    }
    conflicts.remove(item.id);
    record['rev'] = revisionOf(readingState(book));
    record['finished'] = book.done;
    if (removeFinished &&
        book.done &&
        book.data['wifiOwner'] == pc &&
        !book.linked &&
        _ready &&
        generation == _generation &&
        !book.reading &&
        shelf.books.contains(book)) {
      await shelf.remove(book);
      _copies.remove(digest);
      catalogVersion++;
      refreshLibrary?.call();
    }
  }

  Future<void> _visit(
    _Connection connection,
    RemoteTitle item,
    int generation,
  ) async {
    if (!_ready || generation != _generation) return;
    var book = local(item);
    final record = _history[item.id];
    if (book != null &&
        item.ticket == null &&
        record?['verifiedRepack'] != null &&
        (item.digest == null || record['verifiedRepack'] == item.digest)) {
      _queue.remove(item.id);
      return;
    }
    if (book != null &&
        item.ticket == null &&
        !book.reading &&
        record?['rev'] != null &&
        (item.notesRevision == null ||
            record['notesRev'] == item.notesRevision) &&
        record['rev'] == item.revision &&
        record['rev'] == revisionOf(readingState(book)) &&
        !conflicts.containsKey(item.id) &&
        !(removeFinished && book.done)) {
      _queue.remove(item.id);
      return;
    }
    if (book?.reading == true) return;
    if (book == null && item.digest == null && item.size > limit) {
      throw const _Status(507);
    }
    if (book == null) {
      transferring = item.id;
      changed('Preparing ${item.name}…');
    }
    final info = await connection.state(item.id);
    if (!_ready || generation != _generation) return;
    if (book == null) {
      book = await _download(connection, item, info, generation);
      if (generation != _generation) return;
      final localHash = book == null ? null : p.basename(book.dir.path);
      _history[item.id] = {
        'digest': localHash ?? info['digest'],
        if (localHash != null && localHash != info['digest'])
          'verifiedRepack': info['digest'],
      };
      _queue.remove(item.id);
      save();
    }
    if (book != null) {
      // An alternate archive was fully received and verified page by page.
      // Keep its receipt, but never cross-apply progress, translations or
      // automatic deletion across distinct archive identities.
      final repack =
          _history[item.id]?['verifiedRepack'] == info['digest'] &&
          info['digest'] != null &&
          _history[item.id]?['digest'] == p.basename(book.dir.path);
      if (!repack) await _reconcile(connection, item, book, info, generation);
      _queue.remove(item.id);
      if (item.ticket != null &&
          !conflicts.containsKey(item.id) &&
          generation == _generation &&
          _ready &&
          !book.reading &&
          (repack || p.basename(book.dir.path) == info['digest']) &&
          (shelf.books.contains(book) ||
              _history[item.id]?['finished'] == true)) {
        final response = await connection.request(
          '/received',
          params: {'id': item.id},
          data: {'ticket': item.ticket, 'digest': info['digest']},
        );
        await _readJson(response, 1024);
      }
    }
  }

  Future<void> sync({bool manual = false, bool browseOnly = false}) async {
    if (pc == null || busy || !_ready || (!automatic && !manual)) return;
    busy = true;
    final generation = ++_generation;
    changed('Looking for Mana Server…');
    var full = false, deferred = 0, downloaded = 0;
    String? deliveryIssue;
    _delivered = false;
    try {
      if (manual) unawaited(discover());
      final (connection, result) = await _connect(generation);
      if (generation != _generation) return;
      final items = result.books;
      hasCatalog = true;
      skipped = result.skipped;
      catalogVersion++;
      catalog
        ..clear()
        ..addAll(items);
      final available = {for (final item in catalog) item.id: item};
      conflicts.removeWhere((key, _) => !available.containsKey(key));
      if (layoutConflicts.isNotEmpty) {
        final visibleGroups = items.map((e) => e.collection).toSet();
        layoutConflicts.removeWhere((id, _) => !visibleGroups.contains(id));
      }
      _index();
      // Recognise content-addressed copies from older imports without uploading
      // a list of the tablet's books or hashing every watched file on the PC.
      for (final item in catalog) {
        if (_copies.containsKey(item.digest)) {
          _history.putIfAbsent(
            item.id,
            () => <String, dynamic>{'digest': item.digest},
          );
        }
      }
      if (browseOnly) {
        save();
        changed('Sync paused · ${catalog.length} shared books');
        return;
      }
      if (receivePrivate) {
        changed('Checking deliveries…');
        if (!result.supportsPrivate) {
          deliveryIssue =
              'Update Mana Server on Windows to enable private delivery.';
        } else {
          try {
            deliveryIssue = await _deliverPrivate(connection, generation);
          } on _Status catch (e) {
            deliveryIssue = e.code == 403
                ? 'Allow private delivery for this reader in Mana Server → Wi-Fi sync.'
                : 'A delivery is waiting. Check Mana Server and retry.';
          } on FileSystemException {
            deliveryIssue =
                'Couldn’t save a delivery. Check available storage.';
          } on FormatException {
            deliveryIssue =
                'A delivery could not be verified. Check the source in Mana Server.';
          }
        }
        if (generation != _generation || !_ready) return;
      }
      final removed = _queue.where((id) => !available.containsKey(id)).toList();
      if (removed.isNotEmpty) {
        _queue.removeWhere((id) => !available.containsKey(id));
      }
      changed('Checking reading progress…');
      Future<void> visit(RemoteTitle item) async {
        try {
          final before = local(item);
          await _visit(connection, item, generation);
          if (before == null && local(item) != null) downloaded++;
        } on _Status catch (e) {
          if (e.code == 507) {
            full = true;
          } else if (e.code == 403) {
            rethrow;
          } else {
            deferred++;
          }
        } on FormatException {
          deferred++;
        } finally {
          transferring = null;
        }
      }

      final explicit = <RemoteTitle>{
        for (final id in _queue)
          if (available[id] != null) available[id]!,
        for (final item in catalog)
          if (item.ticket != null) item,
      };
      for (final item in explicit) {
        if (!_ready || generation != _generation) return;
        await visit(item);
      }
      for (final item in catalog.where(
        (item) => !explicit.contains(item) && local(item) != null,
      )) {
        if (!_ready || generation != _generation) return;
        await visit(item);
      }
      final wants = <RemoteTitle>{
        for (final item in catalog)
          if (!_history.containsKey(item.id) && (all || followed(item))) item,
      };
      if (nextVolume) {
        final groups = groupBy(catalog, (RemoteTitle item) => item.collection);
        for (final item in catalog.where(
          (item) => _history[item.id]?['finished'] == true,
        )) {
          final next = sequentialTitle(
            item,
            groups[item.collection]!,
            (t) => t.series,
            (t) => t.issue,
            (t) => _history[t.id]?['finished'] == true,
          );
          if (next != null && !_history.containsKey(next.id)) wants.add(next);
        }
      }
      for (final item in wants) {
        if (!_ready || generation != _generation) return;
        if (!explicit.contains(item)) await visit(item);
      }
      if (generation != _generation) return;
      try {
        deferred += await _syncLayouts(connection, result, generation);
      } on FormatException {
        deliveryIssue ??=
            'A saved layout could not be read. Check series settings.';
      } on FileSystemException {
        deliveryIssue ??=
            'Couldn’t save a series layout. Check device storage.';
      }
      if (generation != _generation || !_ready) return;
      settings['last'] = DateTime.now().millisecondsSinceEpoch;
      final message = full
          ? 'Storage limit reached. Free space or raise the limit.'
          : deliveryIssue ??
                (syncLayouts && result.layouts == null && result.supportsPrivate
                    ? 'Couldn’t load series layouts. Check the reading settings in Mana Server.'
                    : syncLayouts && result.layouts == null
                    ? 'Update Mana Server on Windows to sync series layouts.'
                    : layoutConflicts.isNotEmpty
                    ? 'Choose which series layout to keep in Wi-Fi sync settings.'
                    : conflicts.isNotEmpty
                    ? 'Choose which reading progress to keep in Mana Server.'
                    : deferred > 0
                    ? '$deferred book(s) couldn’t sync. Close open books and retry.'
                    : removed.isNotEmpty
                    ? 'Some queued books are no longer shared by this server.'
                    : downloaded > 0
                    ? 'Downloaded $downloaded ${downloaded == 1 ? "book" : "books"} · Ready to read offline'
                    : _delivered
                    ? 'Delivery complete · Ready to read offline'
                    : 'Up to date · ${catalog.length} shared ${catalog.length == 1 ? "book" : "books"}');
      record(
        message,
        warning:
            full ||
            deliveryIssue != null ||
            syncLayouts && result.layouts == null ||
            deferred > 0 ||
            conflicts.isNotEmpty ||
            layoutConflicts.isNotEmpty ||
            removed.isNotEmpty,
      );
    } on _Status catch (e) {
      if (generation == _generation) {
        if (e.code == 403) {
          catalog.clear();
          hasCatalog = false;
          skipped = 0;
          catalogVersion++;
          conflicts.clear();
          layoutConflicts.clear();
          _layoutChoice.clear();
        }
        record(
          e.code == 403
              ? 'Server access ended. Check Connections in Mana Server.'
              : 'Mana Server is busy. Try again shortly.',
          warning: true,
        );
      }
    } on FormatException {
      if (generation == _generation) {
        record(
          'Couldn’t load shared books. Check sharing in Mana Server and refresh.',
          warning: true,
        );
      }
    } on FileSystemException {
      if (generation == _generation) {
        record('Check the space available on this device.', warning: true);
      }
    } catch (_) {
      if (generation == _generation) {
        record(
          'Server unavailable. Open Mana Server on the same Wi-Fi.${automatic ? " We’ll retry automatically." : ""}',
          warning: true,
        );
      }
    } finally {
      _current?.close();
      _current = null;
      busy = false;
      changed();
    }
  }
}
