part of 'wifi_sync.dart';

// A paired reader never gains private access by selecting a public parent
// folder. Only explicitly marked Mana Server sources are eligible, not every
// title in the PC's PIN-protected Reader library.
extension PrivateSharing on ShelfHost {
  bool sendsPrivate(String key) => devices[key]?['privateDelivery'] == true;

  void setPrivateDelivery(String key, bool enabled) {
    final peer = devices[key] as Map?;
    if (peer == null ||
        enabled && !PrivateAccess(shelf.root).readyForDelivery) {
      throw const FormatException('Set up a private library PIN first.');
    }
    final old = peer['privateDelivery'];
    peer['privateDelivery'] = enabled;
    _privateIndexes.remove(key);
    try {
      save();
    } catch (_) {
      peer['privateDelivery'] = old;
      rethrow;
    }
    changed();
  }

  bool _privateAllowed(String key, _Source source) =>
      !closed &&
      enabled &&
      sendsPrivate(key) &&
      identical(_privateIndexes[key]?[source.id], source) &&
      manager.isPrivatePath(source.file.path) &&
      !p.isWithin(shelf.root.path, source.file.path) &&
      FileSystemEntity.typeSync(source.file.path, followLinks: false) ==
          FileSystemEntityType.file &&
      PrivateAccess(shelf.root).readyForDelivery;

  Future<void> _privateCatalog(HttpRequest req, String key) async {
    if (!sendsPrivate(key) || !PrivateAccess(shelf.root).readyForDelivery) {
      throw const _Status(403);
    }
    if (!_listing.add(key)) throw const _Status(409);
    try {
      final peer = devices[key];
      final roots = manager.privateFolders.toList();
      final paths = manager.privateBooks.toList();
      final root = shelf.root.path;
      final snapshot = await Isolate.run(
        () => _privateFiles(roots, paths, root),
      );
      if (closed ||
          !enabled ||
          !identical(peer, devices[key]) ||
          !sendsPrivate(key) ||
          !PrivateAccess(shelf.root).readyForDelivery) {
        throw const _Status(403);
      }
      final index = <String, _Source>{};
      var skipped = snapshot.skipped;
      final rows = <JsonMap>[];
      for (final file in snapshot.files) {
        if (!manager.isPrivatePath(file.path) || p.isWithin(root, file.path)) {
          continue;
        }
        final source = _Source(file, null, null, manager.label(file));
        if (index.containsKey(source.id)) continue;
        final row = source.listing(null, null, modern: true);
        try {
          RemoteTitle(row);
          index[source.id] = source;
          rows.add(row);
        } on FormatException {
          skipped++;
        }
      }
      _privateIndexes[key] = index;
      _reply(req, {'books': rows, 'skipped': skipped});
    } finally {
      _listing.remove(key);
    }
  }
}

({List<DesktopFile> files, int skipped}) _privateFiles(
  List<String> roots,
  List<String> paths,
  String root,
) {
  final folders = roots
      .where(
        (dir) =>
            FileSystemEntity.typeSync(dir, followLinks: false) ==
            FileSystemEntityType.directory,
      )
      .toList();
  final result = discover(folders, exclude: root);
  var skipped = result.skipped.length + roots.length - folders.length;
  for (final path in paths) {
    final stat = FileStat.statSync(path);
    if (!supported(path) ||
        stat.size <= 0 ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
      skipped++;
      continue;
    }
    result.files.add(
      DesktopFile(path, stat.size, stat.modified.millisecondsSinceEpoch, ''),
    );
  }
  return (files: result.files, skipped: skipped);
}

extension PrivateDelivery on ReaderLink {
  bool get receivePrivate => settings['privateDelivery'] == true;

  void allowPrivate(bool enabled) {
    if (pc == null || enabled && !PrivateAccess(shelf.root).readyForDelivery) {
      throw const FormatException('Set up a private library PIN first.');
    }
    final old = receivePrivate;
    settings['privateDelivery'] = enabled;
    try {
      save();
    } catch (_) {
      settings['privateDelivery'] = old;
      rethrow;
    }
    if (!enabled && busy) {
      _cancel();
      unawaited(_resume());
    } else {
      schedule();
    }
    changed();
  }

  // Receipts live under the private root. Removing or deliberately moving
  // a delivered book must not download it again on the next automatic sync.
  Future<String?> _deliverPrivate(_Connection conn, int generation) async {
    if (!PrivateAccess(shelf.root).readyForDelivery) {
      return 'Check the private library PIN setup on this device.';
    }
    final response = await conn.request(
      '/private-books',
      wait: const Duration(minutes: 2),
    );
    final incoming = await ReaderLink._parseCatalog(
      await _readJson(response, 32 * 1024 * 1024),
    );
    if (generation != _generation || !_ready || !receivePrivate) return null;
    final hidden = shelf.loadPrivateLibrary();
    final receipts = File(p.join(hidden.root.path, '.delivered-${pc!}.json'));
    final done = receipts.existsSync()
        ? Set<String>.from(jsonDecode(receipts.readAsStringSync()))
        : <String>{};
    int usage() => hidden.books.fold<int>(
      0,
      (sum, b) =>
          sum +
          (b.data['wifiOwner'] == pc ? b.data['wifiBytes'] as int? ?? 0 : 0),
    );
    settings['reservedBytes'] = usage();
    final known = hidden.books.map((b) => p.basename(b.dir.path)).toSet();
    var deferred = incoming.skipped > 0;
    var full = false;
    // Avoid hashing a whole PC collection on every sync at capacity.
    // Still check sizes already on the reader so exact matches can move
    // without room for another copy. A size alone never authorizes a move.
    Set<int>? localSizes;
    final pending = incoming.books.where((b) => !done.contains(b.id)).toList();
    var remaining = limit - used;
    for (final item in pending) {
      if (generation != _generation || !_ready || !receivePrivate) break;
      if (item.size > remaining) {
        localSizes ??= {
          for (final book in _copies.values)
            book.data['wifiBytes'] as int? ?? FileStat.statSync(book.path).size,
        };
        if (!localSizes.contains(item.size)) {
          full = true;
          continue;
        }
      }
      try {
        final info = await _readJson(
          await conn.request(
            '/private-info',
            params: {'id': item.id},
            wait: const Duration(minutes: 10),
          ),
          1024,
        );
        if (generation != _generation || !_ready || !receivePrivate) break;
        final digest = info['digest'] as String;
        if (!_validId.hasMatch(digest)) throw const FormatException();
        if (!known.contains(digest)) {
          final existing = _copies[digest];
          if (existing != null) {
            if (existing.reading ||
                !shelf.books.contains(existing) ||
                (await shelf.moveBooksTo(hidden, [existing])).isNotEmpty) {
              deferred = true;
              continue;
            }
            _copies.remove(digest);
            catalogVersion++;
            refreshLibrary?.call();
          } else {
            final added = await _download(
              conn,
              item,
              info,
              generation,
              privateShelf: hidden,
            );
            if (added == null) {
              deferred = true;
              continue;
            }
          }
          if (generation != _generation) break;
          _delivered = true;
          known.add(digest);
          settings['reservedBytes'] = usage();
          remaining = limit - used;
        }
        if (generation != _generation) break;
        done.add(item.id);
        final tmp = File('${receipts.path}.new');
        tmp.writeAsStringSync(jsonEncode(done.toList()), flush: true);
        tmp.renameSync(receipts.path);
      } on _Status catch (e) {
        if (e.code == 403) rethrow;
        if (e.code == 507) {
          full = true;
        } else {
          deferred = true;
        }
      } on FormatException {
        deferred = true;
      }
    }
    return full
        ? 'Storage limit reached. Free space or raise the limit.'
        : deferred
        ? 'Some transfers are waiting. Check the source folders in Mana Server.'
        : null;
  }
}
