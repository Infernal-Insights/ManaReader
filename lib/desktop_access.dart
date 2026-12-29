import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'catalog.dart';

/// Desktop functionality is separate from OS-specific file operations.
bool get hasManaServer => Platform.isWindows || Platform.isMacOS;

final macAccess = MacLibraryAccess(enabled: Platform.isMacOS);

/// Only linked files and watched folders require lasting access. The native
/// runner owns the security-scoped bookmarks, never the shared library.
class MacLibraryAccess {
  MacLibraryAccess({required this.enabled});

  static const channel = MethodChannel('mana_reader/mac_access');
  final bool enabled;

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!enabled) return null;
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> restore() async {
    if (!enabled) return true;
    final missing = await _call<List<dynamic>>('restore');
    return missing != null && missing.isEmpty;
  }

  Future<int?> freeBytes(String path) => _call<int>('freeBytes', path);

  int _revision = 0;

  Future<bool> remember(String path, {bool downloads = false}) async {
    if (!enabled) return true;
    _revision++;
    return await _call<bool>(
          downloads ? 'rememberDownloads' : 'remember',
          path,
        ) ??
        false;
  }

  Future<void> prune(
    Shelf shelf,
    Iterable<String> roots, {
    String? downloads,
  }) async {
    // Never discard permission based on a partially loaded library.
    if (!enabled || shelf.failed != 0 || shelf.isPrivate) return;
    // Links moved to the private shelf still depend on the original grant.
    // Read only link records, without opening books or loading a second shelf.
    final revision = ++_revision;
    final privateLinks = <String>[];
    try {
      final hidden = shelf.privateRoot;
      if (await hidden.exists()) {
        await for (final entry in hidden.list(followLinks: false)) {
          if (entry is! Directory ||
              !p.basename(entry.path).startsWith('link-')) {
            continue;
          }
          final state = File(p.join(entry.path, 'book.json'));
          final record = jsonDecode(await state.readAsString());
          if (record is! Map) return;
          final path = record['linkedPath'];
          if (path is! String || path.isEmpty) return;
          privateLinks.add(path);
        }
      }
    } on FileSystemException {
      return;
    } on FormatException {
      return;
    }
    // Another picker or prune may have run while reading link records.
    if (revision != _revision) return;
    await _call<void>('prune', {
      'downloads': downloads,
      'sources': [
        ...roots,
        ...privateLinks,
        for (final book in shelf.books)
          if (book.linked) book.path,
      ],
    });
  }
}
