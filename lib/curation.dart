part of 'manager.dart';

String seriesKey(String title) =>
    title.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
typedef SeriesHit = ({MatchEntry entry, List<String> aliases, String? cover});
typedef ShelfChange = ({
  DesktopFile file,
  Labels labels,
  CatalogMatch? match,
  String expected,
});

/// Shelf labels have their own undo history. No writes to the books or to a
/// separately edited Reader entry are involved in a batch.
class ShelfCuration {
  ShelfCuration(this.manager);
  final Manager manager;
  Map<String, dynamic> _undo = {};
  bool get canUndo => _undo.isNotEmpty;
  bool linkDownloads = false, suggestDetails = false;
  final _seen = <String>{}, _queue = <String>{};
  bool _seeded = false;
  final suggestions = <String, SeriesHit>{};
  final thumbnails = <String, Uint8List>{};
  final http.Client _client = http.Client();
  // Store small decoded thumbnails only. Neither the download URL nor
  // authenticated headers belong in the index.
  File coverFile(String link) => File(
    p.join(
      manager.root.path,
      '.series-covers',
      '${sha256.convert(utf8.encode(link))}.png',
    ),
  );
  final _cached = <String, File?>{};
  File? cachedCover(String link) {
    if (!_cached.containsKey(link)) {
      final f = coverFile(link);
      _cached[link] = f.existsSync() ? f : null;
    }
    return _cached[link];
  }

  Future<Uint8List> _smallCover(Uint8List source) async {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(source),
      getTargetSize: (w, h) {
        if (w * h > 12000000 || w < 8 || h < 8 || w > 8192 || h > 8192) {
          throw const FormatException('Cover unavailable.');
        }
        return h > w * 2
            ? const ui.TargetImageSize(height: 320)
            : const ui.TargetImageSize(width: 160);
      },
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        return png!.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  void _cacheCover(String link) {
    final bytes = thumbnails[link];
    if (bytes == null || cachedCover(link) != null) return;
    try {
      final file = coverFile(link);
      file.parent.createSync(recursive: true);
      File('${file.path}.tmp')
        ..writeAsBytesSync(bytes, flush: true)
        ..renameSync(file.path);
      _cached[link] = file;
    } on FileSystemException {
      notice = 'Details saved. The cover is available for this session only.';
    }
  }

  bool searching = false;
  String notice = '';
  void close() => _client.close();
  void restore(dynamic data) {
    if (data is! Map) return;
    _undo = Map<String, dynamic>.from(data['undo'] ?? {});
    _seeded = data['seeded'] == true;
    linkDownloads = data['link'] == true;
    suggestDetails = data['details'] == true;
    _seen.addAll(List<String>.from(data['seen'] ?? []));
    _queue.addAll(List<String>.from(data['queue'] ?? []));
    for (final row in data['suggestions'] ?? []) {
      if (row is! Map || catalogId(Catalog.aniList, row['link']) == null) {
        continue;
      }
      suggestions[row['key']] = (
        entry: (
          name: row['name'] as String,
          link: row['link'] as String,
          info: '',
          genres: List<String>.from(row['genres']),
        ),
        aliases: List<String>.from(row['aliases']),
        cover: null,
      );
    }
  }

  Map<String, dynamic> toJson() => {
    'link': linkDownloads,
    'details': suggestDetails,
    'seen': _seen.toList(),
    'seeded': _seeded,
    'queue': _queue.toList(),
    'undo': _undo,
    'suggestions': [
      for (final e in suggestions.entries)
        {
          'key': e.key,
          'name': e.value.entry.name,
          'link': e.value.entry.link,
          'genres': e.value.entry.genres,
          'aliases': e.value.aliases,
        },
    ],
  };
  Map<String, dynamic> _snapshot(String id) {
    final m = manager;
    return {
      if (m.approved[id] case final a?) 'approved': [a.series, a.issue],
      if (m.pending[id] case final a?) 'pending': [a.series, a.issue],
      if (m.matches[id] case final c?) 'match': [c.link, c.genres],
      'source': m._reviewSources[id],
      'reviewed': m.reviewed.contains(id),
    };
  }

  ShelfChange change(DesktopFile file, Labels labels, {CatalogMatch? match}) =>
      (
        file: file,
        labels: labels,
        match: match,
        expected: jsonEncode(_snapshot(file.stamp)),
      );
  void _restore(String id, Map s) {
    final m = manager;
    void restoreLabel(Map<String, Labels> dest, dynamic pair) {
      if (pair == null) {
        dest.remove(id);
      } else {
        dest[id] = (series: pair[0] as String, issue: pair[1] as String);
      }
    }

    restoreLabel(m.approved, s['approved']);
    restoreLabel(m.pending, s['pending']);
    m.matches.remove(id);
    if (s['match'] case final List pair) {
      m.matches[id] = (link: pair[0], genres: List<String>.from(pair[1]));
    }
    m._reviewSources.remove(id);
    if (s['source'] != null) m._reviewSources[id] = s['source'];
    if (s['reviewed'] == true) {
      m.reviewed.add(id);
    } else {
      m.reviewed.remove(id);
    }
  }

  void _commit(Map<String, dynamic> history, Map<String, Map> rollback) {
    final previous = _undo;
    _undo = history;
    try {
      manager.save();
    } catch (_) {
      _undo = previous;
      rollback.forEach(_restore);
      rethrow;
    }
    manager._changed();
  }

  void _ready() {
    if (manager.busy ||
        manager.closed ||
        manager.reviewing ||
        manager.editingSuggestions) {
      throw const FormatException('Wait for the current check to finish.');
    }
  }

  void apply(List<ShelfChange> changes) {
    _ready();
    final m = manager;
    final visible = m.files.map((f) => f.stamp).toSet();
    final before = <String, Map>{};
    for (final c in changes) {
      final id = c.file.stamp;
      final old = _snapshot(id);
      if (!visible.contains(id) ||
          before.containsKey(id) ||
          !public(c.file) ||
          jsonEncode(old) != c.expected ||
          c.labels.series.trim().isEmpty ||
          (c.match != null &&
              m.matches[id] != null &&
              m.matches[id]!.link != c.match!.link)) {
        throw const FormatException(
          'The selection changed or has a different catalog match. Review it again.',
        );
      }
      before[id] = old;
    }
    if (before.isEmpty) return;
    for (final c in changes) {
      final id = c.file.stamp;
      m.approved[id] = c.labels;
      if (c.match case final hit?) {
        m.matches[id] = (
          link: hit.link,
          genres: normalizeCategories([
            ...?m.matches[id]?.genres,
            ...hit.genres,
          ]),
        );
      }
      m.reviewed.add(id);
      m.pending.remove(id);
      m._reviewSources.remove(id);
    }
    for (final link
        in changes.map((c) => c.match?.link).whereType<String>().toSet()) {
      _cacheCover(link);
    }
    _commit({
      for (final e in before.entries) e.key: [e.value, _snapshot(e.key)],
    }, before);
  }

  int undo() {
    _ready();
    final ids = manager.files.map((f) => f.stamp).toSet();
    final revert = <String, Map>{};
    final remaining = Map.of(_undo);
    for (final e in _undo.entries) {
      if (!ids.contains(e.key)) continue;
      final now = _snapshot(e.key);
      if (jsonEncode(now) != jsonEncode(e.value[1])) continue;
      revert[e.key] = now;
      _restore(e.key, e.value.first);
      remaining.remove(e.key);
    }
    if (revert.isNotEmpty) _commit(remaining, revert);
    return revert.length;
  }

  bool public(DesktopFile f) {
    final shelf = manager.reader;
    return !manager.closed &&
        !manager.isPrivatePath(f.path) &&
        (shelf == null ||
            (!shelf.isPrivate &&
                !Directory(
                  p.join(
                    shelf.privateRoot.path,
                    p.basename(shelf.linkDir(f.path).path),
                  ),
                ).existsSync()));
  }

  Future<List<SeriesHit>> search(
    Catalog service,
    String title, {
    http.Client? client,
  }) async {
    final extras = <String, ({List<String> aliases, String? cover})>{};
    final rows = await lookup(
      client ?? _client,
      service,
      title,
      token: manager.accounts[service]?.token ?? '',
      details: (link, aliases, cover) =>
          extras[link] = (aliases: aliases, cover: cover),
    );
    return [
      for (final row in rows)
        if (row.name.trim().isNotEmpty && row.name.length <= 300)
          (
            entry: row,
            aliases: {
              row.name,
              ...?extras[row.link]?.aliases,
            }.where((a) => a.trim().isNotEmpty && a.length <= 300).toList(),
            cover: extras[row.link]?.cover,
          ),
    ];
  }

  Future<void> preview(SeriesHit hit, {http.Client? client}) async {
    final uri = Uri.tryParse(hit.cover ?? '');
    if (cachedCover(hit.entry.link) != null ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !const {
          's4.anilist.co',
          's3.anilist.co',
          's.anilist.co',
          'cdn.myanimelist.net',
          'uploads.mangadex.org',
        }.contains(uri.host) ||
        thumbnails.containsKey(hit.entry.link)) {
      return;
    }
    try {
      final req = http.Request('GET', uri)..followRedirects = false;
      final res = await (client ?? _client)
          .send(req)
          .timeout(const Duration(seconds: 10));
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in res.stream.timeout(
        const Duration(seconds: 10),
      )) {
        if (res.statusCode != 200 ||
            bytes.length + chunk.length > 1024 * 1024) {
          return;
        }
        bytes.add(chunk);
      }
      if (bytes.isEmpty || manager.closed) return;
      if (thumbnails.length >= 36) thumbnails.remove(thumbnails.keys.first);
      thumbnails[hit.entry.link] = await _smallCover(bytes.takeBytes());
      manager._changed();
    } catch (_) {
      /* A missing cover must never block matching. */
    }
  }

  void configure({bool? link, bool? details}) {
    if (manager.busy) return;
    final old = toJson();
    linkDownloads = link ?? linkDownloads;
    suggestDetails = details ?? suggestDetails;
    if (!suggestDetails) {
      _queue.clear();
      suggestions.clear();
    }
    if (!suggestDetails && !linkDownloads) {
      _seen.clear();
      _seeded = false;
    }
    try {
      manager.save();
    } catch (_) {
      _queue.clear();
      _seen.clear();
      suggestions.clear();
      restore(old);
      rethrow;
    }
    manager._changed();
  }

  String _key(DesktopFile f) => sha256.convert(utf8.encode(f.stamp)).toString();

  Future<void> onScan(
    List<DesktopFile>? completed,
    List<DesktopFile> saved,
    List<String> warnings, {
    http.Client? metadataClient,
  }) async {
    if (!linkDownloads && !suggestDetails || manager.closed) return;
    final shelf = manager.reader;
    final incoming = <String, DesktopFile>{};
    if (completed != null) {
      for (final f in completed) {
        if (_seen.add(_key(f)) && _seeded) incoming[f.stamp] = f;
      }
      _seeded = true;
    }
    for (final f in saved) {
      incoming[f.stamp] = f;
    }
    final newBooks = incoming.values.where(public).toList();
    if (linkDownloads &&
        shelf != null &&
        !shelf.isPrivate &&
        newBooks.isNotEmpty) {
      try {
        final report = await importFolder(
          shelf,
          FolderScan([
            for (final f in newBooks)
              (
                path: f.path,
                name: f.filename,
                relative: f.filename,
                size: f.size,
                labels: null,
              ),
          ], []),
          link: true,
          cancelled: () =>
              manager.closed ||
              newBooks.any((f) => manager.isPrivatePath(f.path)),
          progress: (_, _) {},
          approved: manager.approved,
          matches: manager.matches,
        );
        notice =
            '${report.added} linked to Reader · ${report.duplicates} already in a library';
        if (report.errors.isNotEmpty || report.stopped) {
          warnings.add(
            'Some downloads could not be linked. Check Files and retry.',
          );
          for (final f in newBooks) {
            _seen.remove(_key(f));
          }
        }
      } catch (_) {
        for (final f in newBooks) {
          _seen.remove(_key(f));
        }
        warnings.add('Couldn’t link downloads. Check Files and try again.');
      }
    }
    if (manager.closed) return;
    if (suggestDetails) {
      _queue.addAll(
        newBooks.where((f) => !manager.matches.containsKey(f.stamp)).map(_key),
      );
    }
    manager.save();
    if (suggestDetails && !searching && _queue.isNotEmpty) {
      unawaited(checkQueue(client: metadataClient));
    }
  }

  Future<void> checkQueue({http.Client? client}) async {
    if (searching || !suggestDetails) return;
    searching = true;
    manager._changed();
    try {
      final groups = <String, List<DesktopFile>>{};
      for (final f in manager.files) {
        if (!_queue.contains(_key(f))) continue;
        if (!public(f) || manager.matches.containsKey(f.stamp)) {
          _queue.remove(_key(f));
          continue;
        }
        (groups[manager.label(f).series] ??= []).add(f);
      }
      var count = 0;
      for (final group in groups.entries.take(3)) {
        if (count++ > 0) await Future<void>.delayed(const Duration(seconds: 3));
        if (manager.closed || !suggestDetails) break;
        final f = group.value.first;
        if (!manager.files.contains(f) ||
            !public(f) ||
            manager.label(f).series != group.key) {
          continue;
        }
        final key = seriesKey(group.key);
        if (key.length >= 3 &&
            group.key.length <= 200 &&
            !group.key.contains(RegExp(r'[/\\]'))) {
          final hits = await search(Catalog.aniList, group.key, client: client);
          if (manager.closed || !suggestDetails) break;
          final exact = hits.where(
            (h) => h.aliases.any((a) => seriesKey(a) == key),
          );
          if (exact.length == 1 && public(f)) {
            await preview(exact.single, client: client);
            if (manager.closed || !suggestDetails || !public(f)) break;
            suggestions[key] = exact.single;
            while (suggestions.length > 60) {
              suggestions.remove(suggestions.keys.first);
            }
            _cacheCover(exact.single.entry.link);
          }
        }
        _queue.removeAll(group.value.map(_key));
      }
      if (!manager.closed) {
        notice =
            '${suggestions.length} recent series suggestions · ${_queue.length} downloads waiting';
        manager.save();
      }
    } catch (_) {
      notice = 'Metadata check paused. Will retry on the next scan.';
    } finally {
      searching = false;
      manager._changed();
    }
  }
}
