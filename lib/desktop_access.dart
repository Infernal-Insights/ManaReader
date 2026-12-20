import 'dart:io';

import 'package:flutter/services.dart';

import 'catalog.dart';

/// Desktop functionality is separate from OS-specific file operations.
bool get hasManaShelf => Platform.isWindows || Platform.isMacOS;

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

  Future<int?> freeBytes() => _call<int>('freeBytes');

  Future<bool> remember(String path) async {
    if (!enabled) return true;
    return await _call<bool>('remember', path) ?? false;
  }

  Future<void> prune(Shelf shelf, Iterable<String> roots) async {
    // Never discard permission based on a partially loaded library.
    if (!enabled || shelf.failed != 0) return;
    await _call<void>('prune', [
      ...roots,
      for (final book in shelf.books)
        if (book.linked) book.path,
    ]);
  }
}
