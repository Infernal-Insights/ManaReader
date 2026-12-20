import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'catalog.dart';
import 'folder_import.dart' show importFolder, FolderScan;
import 'services.dart';
import 'reading_account.dart';
import 'categories.dart';
import 'chatgpt_librarian.dart';
import 'formats.dart';
import 'comic_feed.dart';
import 'feed_download.dart';
import 'local_librarian.dart';
import 'organizer.dart';
import 'review_labels.dart';
import 'server_sessions.dart';
import 'transfer.dart' show encodeTransferCatalog;

part 'curation.dart';

class DesktopFile {
  DesktopFile(this.path, this.size, this.modified, this.origin)
    : guess = identify(p.basename(path));
  final String path, origin;
  final int size, modified;
  final Labels guess;
  String get filename => p.basename(path);
  late final String stamp = '$modified/$size/$path';
}

// Scan metadata only. No page decoding or library copies on discovery.
({List<DesktopFile> files, List<String> skipped}) discover(
  List<String> roots, {
  String? exclude,
}) {
  final result = <DesktopFile>[];
  final skipped = <String>[];
  for (final path in roots) {
    final root = Directory(path);
    final directories = [root];
    while (directories.isNotEmpty) {
      final dir = directories.removeLast();
      if (exclude != null && p.equals(dir.path, exclude)) continue;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        skipped.add(dir.path);
        continue;
      }
      for (final entity in entries) {
        if (entity is Directory) {
          directories.add(entity);
          continue;
        }
        if (entity is! File || !supported(entity.path)) {
          continue;
        }
        final info = entity.statSync();
        if (info.type != FileSystemEntityType.file || info.size == 0) continue;
        result.add(
          DesktopFile(
            entity.path,
            info.size,
            info.modified.millisecondsSinceEpoch,
            path,
          ),
        );
      }
    }
  }
  return (files: result, skipped: skipped);
}

// Local qBittorrent Web UI only. Read completed items and file lists, never
// change torrent state or invoke any add, move, delete or settings operation.
class CompletedDownloads {
  CompletedDownloads(
    this.port,
    this.username,
    this.password,
    this.category, {
    http.Client? client,
  }) : client = client ?? http.Client();
  final int port;
  final String username, password, category;
  final http.Client client;
  String? cookie;
  Future<dynamic> request(
    String path, {
    Map<String, String>? query,
    Map<String, String>? form,
  }) async {
    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: port,
      path: '/api/v2/$path',
      queryParameters: query,
    );
    final req = http.Request(form == null ? 'GET' : 'POST', uri)
      ..followRedirects = false;
    req.headers['Referer'] = '${uri.origin}/';
    if (cookie != null) {
      req.headers['Cookie'] = cookie!;
    }
    if (form != null) {
      req.bodyFields = form;
    }
    final response = await client
        .send(req)
        .timeout(const Duration(seconds: 12));
    final body = await response.stream
        .bytesToString(utf8)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw const FormatException(
        'Check the local qBittorrent Web UI port and account.',
      );
    }
    if (form != null) {
      if (body.trim() != 'Ok.') {
        throw const FormatException(
          'qBittorrent login failed. Check your credentials.',
        );
      }
      cookie = response.headers['set-cookie']?.split(';').first;
      return null;
    }
    return jsonDecode(body);
  }

  Future<List<DesktopFile>> completed() async {
    if (username.isNotEmpty && cookie == null) {
      await request(
        'auth/login',
        form: {'username': username, 'password': password},
      );
    }
    final list = await request(
      'torrents/info',
      query: {
        'filter': 'completed',
        if (category.isNotEmpty) 'category': category,
      },
    );
    final results = <DesktopFile>[];
    for (final item in list) {
      if (item['progress'] != 1 ||
          item['state'] == 'missingFiles' ||
          item['state'] == 'error') {
        continue;
      }
      if (category.isNotEmpty && item['category'] != category) continue;
      final base = item['save_path'] as String;
      if (!p.isAbsolute(base) || base.startsWith(r'\\')) continue;
      final files = await request(
        'torrents/files',
        query: {'hash': item['hash'] as String},
      );
      for (final file in files) {
        if (file['progress'] != 1 || file['priority'] == 0) continue;
        final name = file['name'] as String;
        if (!supported(name) || p.isAbsolute(name)) continue;
        final path = p.normalize(p.join(base, name));
        if (!p.isWithin(base, path)) continue;
        final local = File(path);
        final info = await local.stat();
        if (info.type != FileSystemEntityType.file ||
            info.size <= 0 ||
            info.size != file['size']) {
          continue;
        }
        final real = await local.resolveSymbolicLinks();
        if (!p.isWithin(await Directory(base).resolveSymbolicLinks(), real)) {
          continue;
        }
        results.add(
          DesktopFile(
            path,
            info.size,
            info.modified.millisecondsSinceEpoch,
            'qBittorrent',
          ),
        );
      }
    }
    return results;
  }

  void close() => client.close();
}

enum TitleMethod {
  local('On this PC'),
  chatgpt('ChatGPT'),
  claude('Claude Desktop'),
  paste('Copy and paste'),
  api('Provider API (advanced)');

  const TitleMethod(this.label);
  final String label;
}

class Manager extends ChangeNotifier {
  final TranslationHardware? hardware;
  final Shelf? reader;
  final accounts = {
    for (final provider in [Catalog.aniList, if (!storeBuild) Catalog.mal])
      provider: ReadingAccount(provider),
  };
  late final curation = ShelfCuration(this);
  void _changed() {
    if (!closed) notifyListeners();
  }

  Manager(this.root, {this.reader, this.hardware}) {
    if (settings.existsSync()) {
      final data = jsonDecode(settings.readAsStringSync());
      curation.restore(data['curation']);
      roots.addAll(List<String>.from(data['folders']));
      for (final path in List<String>.from(data['privateBooks'] ?? [])) {
        _bookRules[p.canonicalize(path)] = path;
      }
      for (final path in List<String>.from(data['privateFolders'] ?? [])) {
        _folderRules[p.canonicalize(path)] = path;
      }
      if (roots.contains(data['downloadPath'])) {
        downloadPath = data['downloadPath'] as String;
      }
      feeds.addAll(Map<String, String>.from(data['feeds'] ?? {}));
      for (final e in (data['feedChecks'] as Map? ?? {}).entries) {
        if (feeds.containsKey(e.key)) {
          _feedChecks[e.key as String] = Set<String>.from(e.value);
        }
      }
      interval = data['interval'] ?? 0;
      prompt = data['prompt'] ?? defaultPrompt;
      method = TitleMethod.values.firstWhere(
        (entry) =>
            entry.name == data['titleMethod'] && entry != TitleMethod.api,
        orElse: () => TitleMethod.local,
      );
      automatic = method == TitleMethod.local && data['localOnScan'] == true;
      autoPaused =
          !automatic &&
          method == TitleMethod.local &&
          data['autoPaused'] == true;
      reviewed.addAll(List<String>.from(data['reviewed'] ?? []));
      for (final bucket in ['approved', 'pending']) {
        for (final e in ((data[bucket] ?? {}) as Map).entries) {
          (bucket == 'approved' ? approved : pending)[e.key] = (
            series: e.value['series'] as String,
            issue: e.value['issue'] as String,
          );
          if (bucket == 'pending' && e.value['source'] is String) {
            _reviewSources[e.key] = e.value['source'] as String;
          }
          if (e.value['catalogLink'] case final String link
              when bucket == 'approved') {
            final genres = e.value['genres'];
            matches[e.key] = (
              link: link,
              genres: genres is List ? normalizeCategories(genres) : const [],
            );
          }
        }
      }
      // Apply the same guard to older pending entries, including those
      // without a provider. Never rewrite approved labels.
      pending.removeWhere((stamp, suggestion) {
        if (!_unsafeTitle(stamp, suggestion)) return false;
        _reviewSources.remove(stamp);
        reviewed.add(stamp);
        return true;
      });
    }
    if (interval > 0) {
      timer = Timer.periodic(Duration(minutes: interval), (_) => scan());
    }
    if (roots.isNotEmpty) {
      unawaited(scan());
    }
  }
  final Directory root;
  final sessions = ServerSessions();
  final feeds = <String, String>{};
  final _feedChecks = <String, Set<String>>{};
  FeedDownloader? _feedClient;
  bool following(Uri feed) => _feedChecks.containsKey(feed.toString());
  String _entryKey(ComicEntry e) =>
      sha256.convert(utf8.encode(e.id)).toString();

  void followNew(Uri uri, ComicFeed? feed) {
    final key = uri.toString();
    final old = _feedChecks.remove(key);
    if (feed != null && feeds.containsKey(key)) {
      _feedChecks[key] = feed.entries.map(_entryKey).toSet();
    }
    try {
      save();
    } catch (_) {
      _feedChecks.remove(key);
      if (old != null) _feedChecks[key] = old;
      rethrow;
    }
    notifyListeners();
  }

  // Seed from the preview so enabling the rule never imports a backlog.
  // A missing or changed destination must not create a folder on a new drive.
  Future<int> checkFeeds({FeedDownloader? client}) async {
    if (_feedChecks.isEmpty || closed) return 0;
    final path = downloadPath;
    if (path == null || !Directory(path).existsSync()) {
      return _feedChecks.length;
    }
    final downloads = client ?? (_feedClient ??= FeedDownloader());
    var failed = 0;
    for (final key in _feedChecks.keys.toList()) {
      if (closed || downloadPath != path) break;
      final seen = _feedChecks[key];
      if (seen == null) continue;
      try {
        final feed = await downloads.load(Uri.parse(key));
        final additions = feed.entries
            .where(
              (entry) =>
                  !seen.contains(_entryKey(entry)) &&
                  (entry.images.isNotEmpty || entry.enclosure != null),
            )
            .take(10);
        for (final entry in additions) {
          if (closed ||
              downloadPath != path ||
              _feedChecks[key] != seen ||
              !Directory(path).existsSync()) {
            break;
          }
          final file = await downloads.download(
            entry,
            Directory(path),
            feed.title,
          );
          if (closed || _feedChecks[key] != seen) break;
          registerDownload(
            file,
            fromFeed: true,
            labels: entry.enclosure == null
                ? (series: feed.title, issue: entry.title)
                : null,
          );
          seen.add(_entryKey(entry));
          while (seen.length > 4096) {
            seen.remove(seen.first);
          }
          save();
        }
      } catch (_) {
        failed++;
      }
    }
    return failed;
  }

  String? downloadPath;
  File get settings => File(p.join(root.path, 'manager.json'));
  final roots = <String>[];
  final approved = <String, Labels>{}, pending = <String, Labels>{};
  final matches = <String, CatalogMatch>{};
  final reviewed = <String>{};
  final arrivals = <String>{};
  List<DesktopFile> files = [];
  int _listingVersion = 0;
  final _duplicateIndex = DuplicateIndex();
  final repeated = <String, DesktopFile>{};

  // Keep every physical source in files for review, privacy controls and
  // explicit delivery. The default display can collapse confirmed copies.
  Future<void> _checkCopies() async {
    final version = _listingVersion;
    final linked = {
      for (final b in reader?.books ?? <Book>[])
        if (b.linked) p.canonicalize(b.path),
    };
    final ranked = files.toList();
    final ranks = {
      for (final f in files)
        f: (
          linked.contains(p.canonicalize(f.path)) ? 0 : 1,
          approved.containsKey(f.stamp) ? 0 : 1,
          p.extension(f.filename).toLowerCase() == '.cbz' ? 0 : 1,
          p.split(f.path).length,
        ),
    };
    ranked.sort((a, b) {
      final x = ranks[a]!, y = ranks[b]!;
      if (x.$1 != y.$1) return x.$1 - y.$1;
      if (x.$2 != y.$2) return x.$2 - y.$2;
      if (x.$3 != y.$3) return x.$3 - y.$3;
      if (x.$4 != y.$4) return x.$4 - y.$4;
      return a.path.compareTo(b.path);
    });
    final byPath = {for (final f in ranked) f.path: f};
    final duplicates = await _duplicateIndex.compare(
      ranked.map((f) => (path: f.path, name: f.filename)),
    );
    if (closed || version != _listingVersion) return;
    repeated.clear();
    for (final row in duplicates.entries) {
      final extra = byPath[row.key], first = byPath[row.value.original];
      if (first != null && extra != null) repeated[extra.stamp] = first;
    }
  }

  // Rules belong to source paths, not the modification stamp used for
  // title review. A replaced book and new descendants inherit the rule.
  final _bookRules = <String, String>{}, _folderRules = <String, String>{};
  final privateFiles = <DesktopFile>[];
  Iterable<String> get privateFolders => _folderRules.values;
  Iterable<String> get privateBooks => _bookRules.values;
  Iterable<String> get visibleRoots =>
      roots.where((path) => !isPrivatePath(path));
  String? get visibleDownloadPath =>
      downloadPath != null && !isPrivatePath(downloadPath!)
      ? downloadPath
      : null;

  String? inheritedFrom(String path) {
    if (_folderRules.isEmpty) return null;
    var key = p.canonicalize(path);
    while (true) {
      if (_folderRules.containsKey(key)) return _folderRules[key];
      final parent = p.dirname(key);
      if (parent == key) return null;
      key = parent;
    }
  }

  bool isPrivatePath(String path) =>
      (_bookRules.isNotEmpty && _bookRules.containsKey(p.canonicalize(path))) ||
      inheritedFrom(path) != null;

  void _partition(Iterable<DesktopFile> entries) {
    _listingVersion++;
    final all = entries.toList();
    files = [];
    privateFiles.clear();
    for (final f in all) {
      (isPrivatePath(f.path) ? privateFiles : files).add(f);
    }
    final current = files.map((f) => f.stamp).toSet();
    arrivals.removeWhere((s) => !current.contains(s));
    repeated.removeWhere(
      (stamp, first) =>
          !current.contains(stamp) || !current.contains(first.stamp),
    );
  }

  void setPrivacy(
    Iterable<String> paths, {
    required bool private,
    bool folder = false,
    bool watch = false,
  }) {
    final rules = folder ? _folderRules : _bookRules;
    final before = Map.of(rules);
    final oldRoots = List.of(roots);
    final wasAutomatic = automatic, wasPaused = autoPaused;
    try {
      for (final path in paths) {
        if (!p.isAbsolute(path)) {
          throw const FormatException('Choose a local book or folder.');
        }
        final key = p.canonicalize(path);
        if (private) {
          rules[key] = p.normalize(path);
          if (folder &&
              watch &&
              !roots.any((r) => p.equals(r, path) || p.isWithin(r, path))) {
            roots.add(p.normalize(path));
            pauseAutomatic();
          }
        } else {
          rules.remove(key);
        }
      }
      save();
    } catch (_) {
      rules
        ..clear()
        ..addAll(before);
      roots
        ..clear()
        ..addAll(oldRoots);
      automatic = wasAutomatic;
      autoPaused = wasPaused;
      rethrow;
    }
    _partition(
      [...files, ...privateFiles]
        ..sort((a, b) => b.modified.compareTo(a.modified)),
    );
    status = '';
    notifyListeners();
  }

  final _downloadedDuringScan = <DesktopFile>[];
  final _feedArrivals = <DesktopFile>[];
  CompletedDownloads? downloads;
  TitleMethod method = TitleMethod.local;
  ChatGptLibrarian? _chat;
  ChatGptLibrarian get chat => _chat ??= ChatGptLibrarian(root);
  bool editingSuggestions = false;
  LocalLibrarian? _inference;
  final _reviewSources = <String, String>{};
  bool autoPaused = false;
  void pauseAutomatic() {
    if (automatic && method == TitleMethod.local) autoPaused = true;
    automatic = false;
  }

  bool _unchecked(DesktopFile f) =>
      !reviewed.contains(f.stamp) &&
      !approved.containsKey(f.stamp) &&
      !pending.containsKey(f.stamp);
  List<DesktopFile> get unreviewed =>
      files.where(_unchecked).take(batchSize).toList();
  int get uncheckedCount => files.where(_unchecked).length;
  int get pendingAvailable => pending.isEmpty
      ? 0
      : files.where((file) => pending.containsKey(file.stamp)).length;
  int get pendingUnavailable =>
      pending.keys
          .where(
            (key) =>
                !isPrivatePath(key.replaceFirst(RegExp(r'^-?\d+/\d+/'), '')),
          )
          .length -
      pendingAvailable;

  String reviewReason(DesktopFile file) {
    final proposal = pending[file.stamp];
    if (proposal == null) return '';
    final current = label(file);
    final source = _reviewSources[file.stamp] ?? 'Title suggestion';
    final detail = switch (proposal) {
      _
          when proposal.series == current.series &&
              proposal.issue.contains('–') =>
        'Full issue range',
      _
          when proposal.series == current.series &&
              proposal.issue.startsWith('${current.issue} · ') =>
        'Restored subtitle',
      _ when proposal.series == current.series => 'Volume or chapter details',
      _ when proposal.series.toLowerCase() == current.series.toLowerCase() =>
        'Capitalization',
      _
          when current.series.contains('{') ||
              RegExp(r'\bx\d{3,5}\b').hasMatch(current.series) =>
        'Release tags',
      _ when proposal.issue != current.issue => 'Series and issue details',
      _ => 'Series title',
    };
    return '$source · $detail';
  }

  Organizer? ai;
  bool automatic = false, busy = false, closed = false;
  int interval = 0;
  String prompt = defaultPrompt, status = '';
  DateTime? last;
  Timer? timer;
  Labels label(DesktopFile f) => approved[f.stamp] ?? f.guess;
  void save() {
    final temp = File('${settings.path}.new');
    temp.writeAsStringSync(
      jsonEncode({
        'folders': roots,
        'curation': curation.toJson(),
        if (_bookRules.isNotEmpty) 'privateBooks': _bookRules.values.toList(),
        if (_folderRules.isNotEmpty)
          'privateFolders': _folderRules.values.toList(),
        if (downloadPath != null) 'downloadPath': downloadPath,
        'feeds': feeds,
        if (_feedChecks.isNotEmpty)
          'feedChecks': {
            for (final e in _feedChecks.entries) e.key: e.value.toList(),
          },
        'interval': interval,
        'prompt': prompt,
        'titleMethod': method.name,
        'localOnScan': automatic && method == TitleMethod.local && ai == null,
        if (autoPaused && !automatic) 'autoPaused': true,
        'reviewed': reviewed.toList(),
        'pending': {
          for (final e in pending.entries)
            e.key: {
              'series': e.value.series,
              'issue': e.value.issue,
              'source': ?_reviewSources[e.key],
            },
        },
        'approved': {
          for (final e in approved.entries)
            e.key: {
              'series': e.value.series,
              'issue': e.value.issue,
              ...catalogFields(matches[e.key]),
            },
        },
      }),
      flush: true,
    );
    temp.renameSync(settings.path);
  }

  void setFeed(Uri address, String? title) {
    final key = address.toString();
    final previous = feeds[key];
    final check = _feedChecks[key];
    if (title == null) {
      _feedChecks.remove(key);
      feeds.remove(key);
    } else {
      feeds[key] = title;
    }
    try {
      save();
    } catch (_) {
      if (check != null) _feedChecks[key] = check;
      if (previous == null) {
        feeds.remove(key);
      } else {
        feeds[key] = previous;
      }
      rethrow;
    }
    notifyListeners();
  }

  void watchDownloads(String folder) {
    final previous = downloadPath;
    final wasAutomatic = automatic;
    final wasPaused = autoPaused;
    final add = !roots.contains(folder);
    if (add) {
      roots.add(folder);
      pauseAutomatic();
    }
    downloadPath = folder;
    try {
      save();
    } catch (_) {
      if (add) roots.remove(folder);
      downloadPath = previous;
      automatic = wasAutomatic;
      autoPaused = wasPaused;
      rethrow;
    }
    notifyListeners();
  }

  // Make a completed download immediately available for reading or sending,
  // without rescanning every watched folder after each feed item.
  void registerDownload(File file, {Labels? labels, bool fromFeed = false}) {
    if (closed) return;
    final stat = file.statSync();
    final dest = DesktopFile(
      file.path,
      stat.size,
      stat.modified.millisecondsSinceEpoch,
      file.parent.path,
    );
    _listingVersion++;
    files.removeWhere((f) => p.equals(f.path, file.path));
    privateFiles.removeWhere((f) => p.equals(f.path, file.path));
    (isPrivatePath(file.path) ? privateFiles : files).insert(0, dest);
    repeated.removeWhere(
      (stamp, first) => p.equals(first.path, dest.path) || stamp == dest.stamp,
    );
    if (busy) _downloadedDuringScan.add(dest);
    if (busy && fromFeed) _feedArrivals.add(dest);
    if (labels != null && !approved.containsKey(dest.stamp)) {
      approved[dest.stamp] = labels;
      save();
    }
    notifyListeners();
  }

  void schedule(int minutes) {
    if (minutes != interval) pauseAutomatic();
    timer?.cancel();
    interval = minutes;
    if (minutes > 0) {
      timer = Timer.periodic(Duration(minutes: minutes), (_) => scan());
    }
    save();
    notifyListeners();
  }

  void disconnect() {
    downloads?.close();
    downloads = null;
    repeated.clear();
    _listingVersion++;
    for (final group in [files, privateFiles]) {
      group.removeWhere(
        (f) =>
            f.origin == 'qBittorrent' &&
            !roots.any((r) => p.isWithin(r, f.path)),
      );
    }
    notifyListeners();
  }

  Future<void> scan() async {
    if (busy || closed || editingSuggestions) return;
    busy = true;
    status = 'Checking sources…';
    notifyListeners();
    try {
      // A closure in scan can capture listeners and native UI state.
      final result = await compute(discover, roots.toList());
      if (closed) return;
      final local = result.files;
      final warnings = <String>[];
      final failedFeeds = await checkFeeds();
      if (closed) return;
      if (failedFeeds > 0) {
        warnings.add(
          'Couldn’t update $failedFeeds feed(s). Check Connections → RSS feeds and your download folder.',
        );
      }
      final skipped = result.skipped
          .where((path) => !isPrivatePath(path))
          .toList();
      if (skipped.isNotEmpty) {
        warnings.add(
          'Skipped ${skipped.length} inaccessible folder(s). Check ${skipped.first} in Connections → Watched folders.',
        );
      }
      List<DesktopFile>? completed;
      if (downloads != null) {
        try {
          completed = await downloads!.completed();
          if (closed) return;
          local.addAll(completed);
        } catch (_) {
          warnings.add('qBittorrent is unavailable. Reconnect in Connections.');
          disconnect();
        }
      }
      final seen = <String>{};
      // Discovery runs on a snapshot. Keep books saved while it was running.
      local.insertAll(0, _downloadedDuringScan.reversed);
      final previous = files.map((f) => f.stamp).toSet();
      _partition(
        local.where((f) => seen.add(p.canonicalize(f.path))).toList()
          ..sort((a, b) => b.modified.compareTo(a.modified)),
      );
      final stamps = files.map((e) => e.stamp).toSet();
      if (last != null && previous.isNotEmpty) {
        arrivals.addAll(stamps.difference(previous));
      }
      arrivals.removeWhere((s) => !stamps.contains(s));
      stamps.addAll(privateFiles.map((e) => e.stamp));
      // Only a successful folder listing or a replacement at the same
      // path establishes that a book is gone. A session-only download
      // source can disappear at startup or during a connection failure.
      final missing = pending.keys
          .where((key) => !stamps.contains(key))
          .toList();
      for (final stamp in missing) {
        final path = stamp.replaceFirst(RegExp(r'^-?\d+/\d+/'), '');
        if (!seen.contains(p.canonicalize(path)) &&
            (!roots.any((dir) => p.isWithin(dir, path)) ||
                result.skipped.any((dir) => p.isWithin(dir, path)))) {
          continue;
        }
        pending.remove(stamp);
        _reviewSources.remove(stamp);
        reviewed.remove(stamp);
      }
      if (files.isNotEmpty) {
        status = 'Checking for duplicate books…';
        notifyListeners();
        try {
          await _checkCopies();
        } catch (_) {
          repeated.clear();
          warnings.add('Couldn’t compare all books. Try Collection review.');
        }
        if (closed) return;
      }
      last = DateTime.now();
      await curation.onScan(completed, _feedArrivals.toList(), warnings);
      status = warnings.join(' ');
    } catch (e) {
      status = e is FormatException
          ? e.message
          : 'Scan failed (${e.runtimeType}). Try scanning again.';
      return;
    } finally {
      _downloadedDuringScan.clear();
      _feedArrivals.clear();
      busy = false;
      if (!closed) notifyListeners();
    }
    // Title review stays local. Optional catalog checks use a separate queue.
    if (!closed && automatic && localTitles) {
      await reviewLocal(onScan: true);
    }
  }

  bool get localTitles => method == TitleMethod.local && ai == null;
  bool get reviewing => _inference != null;
  bool _stopReview = false;
  int titlesChecked = 0, titlesTotal = 0;
  bool checkingWithOllama = false;
  String? reviewResult, reviewError;

  void pauseTitleCheck() {
    if (!reviewing || _stopReview) return;
    _stopReview = true;
    _inference?.close();
  }

  // A local run owns a snapshot, not the folder scanner or the current tab.
  // Recheck eligibility immediately before applying results. A user may
  // approve a match, move a book to Private or rescan during inference.
  Future<void> reviewLocal({
    List<DesktopFile>? selection,
    bool onScan = false,
  }) async {
    if (closed || busy || reviewing || editingSuggestions || !localTitles) {
      return;
    }
    bool eligible(DesktopFile file) =>
        !isPrivatePath(file.path) &&
        !approved.containsKey(file.stamp) &&
        !pending.containsKey(file.stamp) &&
        (selection != null || !reviewed.contains(file.stamp));
    final selected = selection?.map((f) => f.stamp).toSet();
    final targets = files
        .where(
          (f) =>
              (selected == null || selected.contains(f.stamp)) && eligible(f),
        )
        .toList();
    if (targets.isEmpty) {
      if (selection != null) {
        reviewResult =
            'Selected titles are already approved or awaiting review.';
        notifyListeners();
      }
      return;
    }
    // A rescan replaces the DesktopFile instances. Compare stable stamps,
    // rebuilding the index only when the visible listing actually changes.
    var version = _listingVersion;
    Set<String>? visible;
    bool available(DesktopFile file) {
      if (version != _listingVersion) {
        version = _listingVersion;
        visible = files.map((f) => f.stamp).toSet();
      }
      return eligible(file) && (visible?.contains(file.stamp) ?? true);
    }

    final local = _inference = LocalLibrarian();
    _stopReview = false;
    titlesChecked = 0;
    titlesTotal = targets.length;
    reviewResult = null;
    reviewError = null;
    var suggestions = 0;
    bool running() =>
        !closed && !_stopReview && localTitles && (!onScan || automatic);
    final modelBooks = <DesktopFile>[];
    void record(List<DesktopFile> batch, Map<int, Labels> labels) {
      if (batch.isEmpty) return;
      _applyLabels(batch, labels);
      titlesChecked += batch.length;
      suggestions += batch.where((f) => pending.containsKey(f.stamp)).length;
      notifyListeners();
    }

    notifyListeners();
    try {
      // Finish all unambiguous filenames first. An unavailable model should
      // never hold up hundreds of unrelated chapters.
      for (var i = 0; i < targets.length && running(); i += batchSize) {
        final batch = <DesktopFile>[];
        final labels = <int, Labels>{};
        for (final f in targets.skip(i).take(batchSize)) {
          if (!available(f)) continue;
          final parsed = reviewFilename(f.filename);
          if (needsLocalModel(f.filename, parsed)) {
            modelBooks.add(f);
          } else {
            labels[batch.length] = parsed;
            batch.add(f);
          }
        }
        record(batch, labels);
        // Yield even when there are no model calls, so Pause and navigation
        // remain responsive on a large folder.
        await Future<void>.delayed(const Duration(milliseconds: 12));
      }
      for (final (i, f) in modelBooks.indexed) {
        if (!running()) break;
        if (!available(f)) continue;
        if (!checkingWithOllama) {
          checkingWithOllama = true;
          notifyListeners();
          if (!running()) break;
        }
        final result = await local.suggest(prompt, [
          f.filename,
        ], keepWarm: i + 1 < modelBooks.length);
        if (!running()) break;
        if (available(f)) {
          record([f], parseSuggestions(result, 1));
        }
      }
    } catch (error) {
      if (running()) {
        reviewError = switch (error) {
          FileSystemException() =>
            'Couldn’t save title checks. Check folder access and free space.',
          FormatException() => error.message,
          TimeoutException() =>
            'Ollama timed out. Check the local model and try again.',
          _ =>
            'Couldn’t reach Ollama. Start it and check the model in Title settings.',
        };
        if (automatic) {
          pauseAutomatic();
          try {
            save();
          } on FileSystemException {
            reviewError = '$reviewError Couldn’t save the pause setting.';
          }
        }
      }
    } finally {
      _inference = null;
      final source = checkingWithOllama
          ? 'Filename rules and Ollama'
          : 'Filename rules';
      checkingWithOllama = false;
      local.close();
      if (!closed) {
        final result = suggestions == 0
            ? 'No changes suggested'
            : '$suggestions ${suggestions == 1 ? "suggestion" : "suggestions"}';
        reviewResult = !running() || reviewError != null
            ? 'Paused after $titlesChecked of $titlesTotal · $result'
            : 'Checked $titlesChecked · $result · $source';
        notifyListeners();
      }
    }
  }

  Future<void> ask(List<DesktopFile> batch) async {
    if (batch.isEmpty || ai == null) return;
    final organizer = ai!;
    final names = batch.map((f) => f.filename).toList();
    try {
      final reply = await organizer.suggest(makePrompt(prompt, names));
      if (!closed && ai == organizer) {
        applyReply(batch, reply);
      }
    } catch (_) {
      automatic = false;
      status =
          'AI request failed. Check access, model and usage limits. Automatic requests paused.';
    }
  }

  bool _unsafeTitle(String stamp, Labels suggestion) {
    // A stamp ends with the original path. Use the same tag and issue
    // parsing as local review, even before the first folder scan finishes.
    final name = p.basename(stamp);
    final current = approved[stamp] ?? reviewFilename(name);
    if (!approved.containsKey(stamp) &&
        suggestion.series == withoutReleaseCredit(name, current.series) &&
        suggestion.issue == current.issue) {
      return false;
    }
    if (repeatsIssue(current, suggestion)) return true;
    final full = keyFor(current.series);
    final part = keyFor(suggestion.series);
    // Require a literal fragment with at least a third of the title missing.
    return part.isNotEmpty &&
        part.length * 3 <= full.length * 2 &&
        full.contains(part);
  }

  void applyReply(List<DesktopFile> batch, String reply) {
    final changes = parseSuggestions(reply, batch.length);
    if (changes.length != batch.length) {
      throw const FormatException(
        'Please include one suggestion per selected book.',
      );
    }
    _applyLabels(batch, changes);
    notifyListeners();
  }

  void _applyLabels(List<DesktopFile> batch, Map<int, Labels> changes) {
    final previous = {for (final f in batch) f.stamp: pending[f.stamp]};
    final sources = Map.of(_reviewSources);
    final wasReviewed = previous.keys.where(reviewed.contains).toSet();
    for (final entry in changes.entries) {
      final file = batch[entry.key];
      reviewed.add(file.stamp);
      // The local model only saw the filename. It cannot improve on a
      // manually approved title or a catalog match using that alone.
      if (method == TitleMethod.local &&
          ai == null &&
          approved.containsKey(file.stamp)) {
        continue;
      }
      if (entry.value != label(file) &&
          !_unsafeTitle(file.stamp, entry.value)) {
        pending[file.stamp] = entry.value;
        _reviewSources[file.stamp] =
            ai?.provider.label ??
            (method == TitleMethod.local
                ? (reviewFilename(file.filename) == entry.value
                      ? 'Filename rules'
                      : 'Ollama')
                : method.label);
      } else {
        pending.remove(file.stamp);
        _reviewSources.remove(file.stamp);
      }
    }
    try {
      save();
    } catch (_) {
      _reviewSources
        ..clear()
        ..addAll(sources);
      for (final key in previous.keys) {
        if (!wasReviewed.contains(key)) reviewed.remove(key);
        if (previous[key] == null) {
          pending.remove(key);
        } else {
          pending[key] = previous[key]!;
        }
      }
      rethrow;
    }
  }

  void resolve(DesktopFile f, Labels? value, {CatalogMatch? match}) {
    final key = f.stamp;
    final oldLabel = approved[key], oldMatch = matches[key];
    final suggestion = pending.remove(key);
    final source = _reviewSources.remove(key);
    final newlyReviewed = reviewed.add(key);
    if (value != null) approved[key] = value;
    if (match != null && value != null) {
      matches[key] = (
        link: match.link,
        genres: normalizeCategories([...?oldMatch?.genres, ...match.genres]),
      );
    }
    try {
      save();
    } catch (_) {
      approved.remove(key);
      matches.remove(key);
      if (oldLabel != null) approved[key] = oldLabel;
      if (oldMatch != null) matches[key] = oldMatch;
      if (suggestion != null) pending[key] = suggestion;
      if (source != null) _reviewSources[key] = source;
      if (newlyReviewed) reviewed.remove(key);
      rethrow;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    closed = true;
    hardware?.dispose();
    for (final account in accounts.values) {
      account.dispose();
    }
    curation.close();
    sessions.dispose();
    timer?.cancel();
    downloads?.close();
    ai?.close();
    _feedClient?.close();
    _chat?.close();
    _inference?.close();
    super.dispose();
  }
}

Future<String> sendBook(
  Uri target,
  String code,
  File file,
  String name,
  Labels? labels, {
  HttpClient? transport,
  CatalogMatch? match,
  bool preflight = false,
  bool private = false,
  void Function(String digest)? onDigest,
  void Function(int sent, int total)? onProgress,
  Duration idleTimeout = const Duration(minutes: 4),
}) async {
  final address = InternetAddress.tryParse(target.host);
  if (address == null ||
      address.type != InternetAddressType.IPv4 ||
      !RegExp(
        r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.)',
      ).hasMatch(address.address) ||
      (target.scheme != 'http' && target.scheme != 'https') ||
      (private && target.scheme != 'https' && !address.isLoopback) ||
      !target.hasPort ||
      target.port < 1 ||
      target.port > 65535 ||
      target.userInfo.isNotEmpty ||
      target.hasQuery ||
      target.hasFragment ||
      (target.path.isNotEmpty && target.path != '/') ||
      !RegExp(r'^\d{8}$').hasMatch(code)) {
    throw const FormatException(
      'Enter the local HTTP address and 8-digit transfer code shown on the reader.',
    );
  }
  final client = (transport ?? HttpClient())
    ..connectionTimeout = const Duration(seconds: 12)
    ..findProxy = (_) => 'DIRECT';
  const unexpected = HttpException('Unexpected response from the device.');

  Future<HttpClientRequest> request() async {
    final req = await client
        .postUrl(private ? target.replace(path: '/private') : target)
        .timeout(idleTimeout);
    req.followRedirects = false;
    req.headers.set('X-Code', code);
    if (private) req.headers.set('X-Mana-Private', '1');
    return req;
  }

  Future<String> reply(HttpClientResponse res, int expectedStatus) async {
    final body = <int>[];
    await for (final bytes in res.timeout(idleTimeout)) {
      // A Reader reply contains at most a short status and one title.
      if (body.length + bytes.length > 8192) throw unexpected;
      body.addAll(bytes);
    }
    final String result;
    try {
      result = utf8.decode(body).trim();
    } on FormatException {
      throw unexpected;
    }
    if (res.statusCode != expectedStatus) {
      if (res.statusCode >= 200 && res.statusCode < 400) throw unexpected;
      final error = res.headers.value('X-Mana-Error');
      if (error == 'private-setup') {
        throw const FormatException(
          'On the tablet, set up Private library in Library settings. Start Receive over Wi-Fi again and retry.',
        );
      }
      if (error == 'private') {
        throw const FormatException(
          'Private library unavailable. Update Mana Reader and retry.',
        );
      }
      if (res.statusCode == 403) {
        if (error == 'lockout' || result == 'Restart transfer on tablet') {
          throw const FormatException(
            'Restart transfer on the receiving device to get a new code.',
          );
        }
        throw const FormatException('Check the session code.');
      }
      if (error == 'busy') {
        throw const FormatException('Receiver busy. Try again.');
      }
      if (result.startsWith('Busy or invalid size')) {
        throw const FormatException(
          'The receiver is busy or rejected this size. Wait for it to finish or update Mana Reader.',
        );
      }
      if (error == 'storage' || res.statusCode == 507) {
        throw const FormatException(
          'Check free space on the receiving device and retry.',
        );
      }
      if (error == 'size' || res.statusCode == 413) {
        throw const FormatException(
          'The receiver rejected this file size. Check for a Mana Reader update.',
        );
      }
      if (error == 'incomplete') {
        throw const FormatException('Transfer interrupted. Retry this book.');
      }
      throw const FormatException('Transfer failed. Check file and receiver.');
    }
    return result;
  }

  try {
    final initial = await file.stat();
    final size = initial.size;
    const changed = FormatException('The file changed during transfer.');
    Future<void> checkSource() async {
      final now = await file.stat();
      if (now.size != size || now.modified != initial.modified) throw changed;
    }

    if (size <= 0) throw const FormatException('The file is empty.');
    // Only use the empty POST if the device advertised support on its page.
    if (preflight || private) {
      final digest = target.scheme == 'https'
          ? (await sha256.bind(file.openRead()).first).toString()
          : null;
      if (digest != null) await checkSource();
      final check = await request();
      if (digest != null) onDigest?.call(digest);
      if (digest != null) check.headers.set('X-Mana-Content', digest);
      check.contentLength = 0;
      check.headers.set('X-Mana-Size', size);
      final res = await check.close().timeout(idleTimeout);
      await reply(res, HttpStatus.noContent);
      if (private && res.headers.value('X-Mana-Private') != '1') {
        throw const FormatException(
          'Update Mana Reader on the tablet to receive private books.',
        );
      }
      if (digest != null && res.headers.value('X-Mana-Present') == digest) {
        return 'Already in library';
      }
    }
    final req = await request();
    req.headers.set('X-File', Uri.encodeComponent(name));
    final metadata = encodeTransferCatalog(match);
    if (metadata != null) req.headers.set('X-Mana-Catalog', metadata);
    if (labels != null) {
      req.headers.set('X-Series', Uri.encodeComponent(labels.series));
      req.headers.set('X-Issue', Uri.encodeComponent(labels.issue));
    }
    req.contentLength = size;
    // Bound each write separately so a large book can keep making progress
    // over slow Wi-Fi. The finally block closes the socket on any timeout.
    final timer = Stopwatch()..start();
    var sent = 0;
    await for (final bytes in file.openRead().timeout(idleTimeout)) {
      sent += bytes.length;
      if (sent > size) throw changed;
      req.add(bytes);
      await req.flush().timeout(idleTimeout);
      if (timer.elapsedMilliseconds >= 250 || sent == size) {
        onProgress?.call(sent, size);
        timer.reset();
      }
    }
    if (sent != size) throw changed;
    await checkSource();
    final res = await req.close().timeout(idleTimeout);
    final result = await reply(res, HttpStatus.ok);
    if (private && res.headers.value('X-Mana-Private') != '1') {
      throw const FormatException(
        'The tablet did not confirm the private destination. Check its library.',
      );
    }
    // Older Reader versions acknowledge imports only in the response text.
    // An unrelated service can also answer 200. Stop before sending it more.
    if (result == 'Already in library') return result;
    if (!result.startsWith('Added ')) throw unexpected;
    if (match != null &&
        res.headers.value('X-Mana-Catalog-Status') != 'saved') {
      return '$result · Catalog details skipped';
    }
    return result;
  } finally {
    client.close(force: true);
  }
}
