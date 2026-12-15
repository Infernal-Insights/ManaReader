import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'catalog.dart';
import 'formats.dart';
import 'organizer.dart';

class DesktopFile {
  DesktopFile(this.path, this.size, this.modified, this.origin)
    : guess = identify(p.basename(path));
  final String path, origin;
  final int size, modified;
  final Labels guess;
  String get filename => p.basename(path);
  String get stamp => '$modified/$size/$path';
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

class Manager extends ChangeNotifier {
  Manager(this.root) {
    if (settings.existsSync()) {
      final data = jsonDecode(settings.readAsStringSync());
      roots.addAll(List<String>.from(data['folders']));
      interval = data['interval'] ?? 0;
      prompt = data['prompt'] ?? defaultPrompt;
      reviewed.addAll(List<String>.from(data['reviewed'] ?? []));
      for (final bucket in ['approved', 'pending']) {
        for (final e in ((data[bucket] ?? {}) as Map).entries) {
          (bucket == 'approved' ? approved : pending)[e.key] = (
            series: e.value['series'] as String,
            issue: e.value['issue'] as String,
          );
        }
      }
    }
    if (interval > 0) {
      timer = Timer.periodic(Duration(minutes: interval), (_) => scan());
    }
    if (roots.isNotEmpty) {
      unawaited(scan());
    }
  }
  final Directory root;
  File get settings => File(p.join(root.path, 'manager.json'));
  final roots = <String>[];
  final approved = <String, Labels>{}, pending = <String, Labels>{};
  final reviewed = <String>{};
  final arrivals = <String>{};
  List<DesktopFile> files = [];
  CompletedDownloads? downloads;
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
        'interval': interval,
        'prompt': prompt,
        'reviewed': reviewed.toList(),
        'pending': {
          for (final e in pending.entries)
            e.key: {'series': e.value.series, 'issue': e.value.issue},
        },
        'approved': {
          for (final e in approved.entries)
            e.key: {'series': e.value.series, 'issue': e.value.issue},
        },
      }),
      flush: true,
    );
    temp.renameSync(settings.path);
  }

  void schedule(int minutes) {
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
    files.removeWhere(
      (f) =>
          f.origin == 'qBittorrent' && !roots.any((r) => p.isWithin(r, f.path)),
    );
    notifyListeners();
  }

  Future<void> scan() async {
    if (busy || closed) return;
    busy = true;
    status = 'Checking sources…';
    notifyListeners();
    try {
      // A closure in scan can capture listeners and native UI state.
      final result = await compute(discover, roots.toList());
      if (closed) return;
      final local = result.files;
      final warnings = <String>[];
      if (result.skipped.isNotEmpty) {
        warnings.add(
          'Skipped ${result.skipped.length} inaccessible folder(s). Check ${result.skipped.first} in Sources & schedule.',
        );
      }
      if (downloads != null) {
        try {
          local.addAll(await downloads!.completed());
        } catch (_) {
          warnings.add('qBittorrent is unavailable. Reconnect in Sources.');
          disconnect();
        }
      }
      final seen = <String>{};
      final previous = files.map((f) => f.stamp).toSet();
      files = local.where((f) => seen.add(p.canonicalize(f.path))).toList()
        ..sort((a, b) => b.modified.compareTo(a.modified));
      final stamps = files.map((e) => e.stamp).toSet();
      if (last != null && previous.isNotEmpty) {
        arrivals.addAll(stamps.difference(previous));
      }
      arrivals.removeWhere((s) => !stamps.contains(s));
      pending.removeWhere((k, _) => !stamps.contains(k));
      last = DateTime.now();
      status = warnings.join(' ');
      if (!closed && automatic && ai != null) {
        await ask(
          files
              .where(
                (f) =>
                    !reviewed.contains(f.stamp) &&
                    !approved.containsKey(f.stamp) &&
                    !pending.containsKey(f.stamp),
              )
              .take(batchSize)
              .toList(),
        );
      }
    } catch (e) {
      status = e is FormatException
          ? e.message
          : 'Scan failed (${e.runtimeType}). Try scanning again.';
    } finally {
      busy = false;
      if (!closed) notifyListeners();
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

  void applyReply(List<DesktopFile> batch, String reply) {
    final changes = parseSuggestions(reply, batch.length);
    for (final entry in changes.entries) {
      final file = batch[entry.key];
      reviewed.add(file.stamp);
      if (entry.value != label(file)) {
        pending[file.stamp] = entry.value;
      } else {
        pending.remove(file.stamp);
      }
    }
    save();
    notifyListeners();
  }

  void resolve(DesktopFile f, Labels? value) {
    if (value != null) {
      approved[f.stamp] = value;
    }
    pending.remove(f.stamp);
    reviewed.add(f.stamp);
    save();
    notifyListeners();
  }

  @override
  void dispose() {
    closed = true;
    timer?.cancel();
    downloads?.close();
    ai?.close();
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
}) async {
  final address = InternetAddress.tryParse(target.host);
  if (address == null ||
      address.type != InternetAddressType.IPv4 ||
      !RegExp(
        r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.)',
      ).hasMatch(address.address) ||
      target.scheme != 'http' ||
      !target.hasPort ||
      target.userInfo.isNotEmpty ||
      !RegExp(r'^\d{8}$').hasMatch(code)) {
    throw const FormatException(
      'Enter the local HTTP address and 8-digit transfer code shown on the reader.',
    );
  }
  final size = await file.length();
  if (size > 1073741824) {
    throw const FormatException('File exceeds the 1 GiB Wi-Fi limit.');
  }
  final client = (transport ?? HttpClient())
    ..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await client.postUrl(target);
    req.followRedirects = false;
    req.headers.set('X-Code', code);
    req.headers.set('X-File', Uri.encodeComponent(name));
    if (labels != null) {
      req.headers.set('X-Series', Uri.encodeComponent(labels.series));
      req.headers.set('X-Issue', Uri.encodeComponent(labels.issue));
    }
    req.contentLength = size;
    await req.addStream(file.openRead());
    final res = await req.close();
    final result = await utf8.decoder
        .bind(res)
        .join()
        .timeout(const Duration(minutes: 4));
    if (res.statusCode != 200) {
      throw FormatException(
        res.statusCode == 403
            ? 'Check the session code.'
            : 'Transfer failed. Check file and receiver.',
      );
    }
    return result;
  } finally {
    client.close(force: true);
  }
}
