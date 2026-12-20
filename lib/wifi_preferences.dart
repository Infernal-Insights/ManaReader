part of 'wifi_sync.dart';

String? _viewRevision(SeriesLayout? value) =>
    value == null ? null : _hash(jsonEncode(value));

extension _HostPreferences on ShelfHost {
  JsonMap? _sharedLayouts(Iterable<_Source> entries) {
    // A damaged settings file must not make the PC catalog unavailable.
    try {
      return _readSharedLayouts(entries);
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    } on TypeError {
      return null;
    }
  }

  JsonMap _readSharedLayouts(Iterable<_Source> entries) {
    final stored = SeriesLayouts(shelf.root);
    final shared = <String, dynamic>{};
    for (final name
        in entries
            .where((e) => !e.onlyForDelivery)
            .map((e) => keyFor(e.label.series))
            .toSet()) {
      if (name.isEmpty) continue;
      if (stored.get(name) case final view?) shared[_hash(name)] = view;
    }
    return shared;
  }

  Future<void> _acceptLayout(
    HttpRequest req,
    String key,
    _Source source,
  ) async {
    final update = await _readJson(req, 2048);
    final name = keyFor(source.label.series);
    if (source.onlyForDelivery ||
        name.isEmpty ||
        !_allowed(key, source) ||
        !source.unchanged() ||
        update['series'] != _hash(name) ||
        shelf.books.any((b) => b.reading && b.seriesKey == name)) {
      throw const _Status(409);
    }
    final stored = SeriesLayouts(shelf.root);
    if (update['base'] != _viewRevision(stored.get(name))) {
      throw const _Status(409);
    }
    final view = checkedLayout(update['view']);
    if (view == null) throw const _Status(400);
    stored.set(name, view);
    _reply(req, {'ok': true});
  }
}

typedef LayoutConflict = ({String name, SeriesLayout pc, SeriesLayout reader});

extension WifiPreferences on ReaderLink {
  bool get syncLayouts => settings['syncLayouts'] == true;

  void chooseLayout(String id, bool usePC) {
    final conflict = layoutConflicts[id];
    if (conflict == null || busy) return;
    _layoutChoice[id] = (value: conflict, usePC: usePC);
    unawaited(sync(manual: true));
  }

  Future<int> _syncLayouts(
    _Connection connection,
    RemoteCatalog remote,
    int generation,
  ) async {
    if (!syncLayouts || remote.layouts == null) {
      layoutConflicts.clear();
      return 0;
    }
    final tracked =
        settings.putIfAbsent('layoutVersions', () => <String, dynamic>{})
            as Map;
    final groups = <String, RemoteTitle>{};
    for (final item in catalog) {
      final book = local(item);
      if (book == null ||
          book.reading ||
          book.seriesKey.isEmpty ||
          book.seriesKey != keyFor(item.series) ||
          item.deliveryOnly) {
        continue;
      }
      groups[item.collection] = item;
    }
    layoutConflicts.removeWhere((id, _) => !groups.containsKey(id));
    _layoutChoice.removeWhere((id, _) => !groups.containsKey(id));
    var deferred = 0;
    var stored = SeriesLayouts(shelf.root);
    for (final entry in groups.entries) {
      if (generation != _generation || !_ready || !syncLayouts) break;
      final id = entry.key, item = entry.value;
      final name = keyFor(item.series);
      final here = stored.get(name);
      final there = checkedLayout(remote.layouts![id]);
      final left = _viewRevision(here), right = _viewRevision(there);
      final base = tracked[id];
      final choice = _layoutChoice.remove(id);
      final usePC =
          choice != null &&
              _viewRevision(choice.value.pc) == right &&
              _viewRevision(choice.value.reader) == left
          ? choice.usePC
          : null;
      layoutConflicts.remove(id);
      if (left == right) {
        if (left != null) tracked[id] = left;
        continue;
      }
      if (there != null &&
          (here == null || usePC == true || usePC == null && left == base)) {
        stored.set(name, there);
        tracked[id] = right;
      } else if (here != null &&
          (there == null || usePC == false || right == base)) {
        try {
          await _readJson(
            await connection.request(
              '/layout',
              params: {'id': item.id},
              data: {'series': id, 'base': right, 'view': here},
            ),
            1024,
          );
          if (generation != _generation || !_ready) return deferred;
          tracked[id] = left;
        } on _Status catch (e) {
          if (e.code == 403) rethrow;
          deferred++;
        }
        // A settings sheet could have saved while the network was busy.
        stored = SeriesLayouts(shelf.root);
      } else if (here != null && there != null) {
        layoutConflicts[id] = (name: item.series, pc: there, reader: here);
      }
    }
    return deferred;
  }
}
