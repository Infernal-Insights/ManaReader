import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:win32/win32.dart' show GetDiskFreeSpaceEx;
import 'desktop_access.dart';

const folderChannel = MethodChannel('mana_reader/folder');

// Cap network downloads by destination space, including streams without a
// Content-Length. Leave room for the index and temporary file operations.
Future<int?> downloadCapacity(Directory folder) async {
  final bytes = await freeBytes(folder);
  if (bytes == null) return null;
  const reserve = 32 << 20;
  if (bytes <= reserve) {
    throw const FormatException('Free up space in the download folder first.');
  }
  return bytes - reserve;
}

/// Bytes available on the destination volume. Some file providers cannot
/// report capacity. An unknown value is distinct from a full disk.
Future<int?> freeBytes(Directory root) async {
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      return await folderChannel.invokeMethod<int>('freeBytes');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
  if (Platform.isMacOS) return macAccess.freeBytes(root.path);
  if (!Platform.isWindows) return null;
  return using((arena) {
    final value = arena<Uint64>();
    final path = root.absolute.path.toNativeUtf16(allocator: arena);
    return GetDiskFreeSpaceEx(path, value, nullptr, nullptr) == 0
        ? null
        : value.value;
  });
}
