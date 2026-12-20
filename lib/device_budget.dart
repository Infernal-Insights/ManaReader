import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'storage.dart';

enum PotatoMode { automatic, on, off }

/// Limits apply only to work on this device. Never write them into book
/// preferences, transfer messages, original images or a series' layout.
class DeviceBudget {
  const DeviceBudget({
    this.mode = PotatoMode.automatic,
    this.memoryMiB,
    this.free,
    this.cores,
    this.lowRam = false,
  });
  final PotatoMode mode;
  final int? memoryMiB, free, cores;
  final bool lowRam;
  static DeviceBudget current = const DeviceBudget();
  static bool get potato => current.enabled;
  String? get reason {
    if (lowRam || (memoryMiB != null && memoryMiB! > 0 && memoryMiB! <= 3072)) {
      return 'Limited memory';
    }
    if (cores != null && cores! > 0 && cores! <= 2) {
      return 'Two or fewer processor cores';
    }
    if (free != null && free! < 1 << 30) return 'Less than 1 GiB free';
    return null;
  }

  bool get enabled =>
      mode == PotatoMode.on || mode == PotatoMode.automatic && reason != null;
  String get label => switch (mode) {
    PotatoMode.automatic => enabled ? 'Auto · On' : 'Auto · Off',
    PotatoMode.on => 'On',
    PotatoMode.off => 'Off',
  };
  int get reserve => enabled ? 128 << 20 : 0;
  int get maxWidth => enabled ? 960 : 1800;
  int get maxHeight => enabled ? 2560 : 4096;
  int get pixels => enabled ? 1500000 : 4000000;
  double scale(int width, num w, num h, {bool raster = false}) {
    final maxSide = math.min(maxWidth, width) / w;
    final cap = math.min(maxSide, maxHeight / h);
    final byArea = (!raster || enabled)
        ? math.min(cap, math.sqrt(pixels / (w * h)))
        : cap;
    return raster ? math.min(1.0, byArea) : byArea;
  }

  ImageProvider cover(File file) => enabled
      ? ResizeImage(
          FileImage(file),
          width: 144,
          height: 216,
          policy: ResizeImagePolicy.fit,
        )
      : FileImage(file);

  DeviceBudget withMode(PotatoMode next) => DeviceBudget(
    mode: next,
    memoryMiB: memoryMiB,
    free: free,
    cores: cores,
    lowRam: lowRam,
  );
  static File _file(Directory root) => File(p.join(root.path, '.performance'));
  static Future<DeviceBudget> read(Directory root) async {
    PotatoMode mode = PotatoMode.automatic;
    try {
      final file = _file(root);
      if (await file.exists()) {
        mode = PotatoMode.values.byName((await file.readAsString()).trim());
      }
    } on Object {
      // A missing or damaged preference must not block opening a library.
    }
    Map<String, dynamic>? stats;
    int? available;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        stats = await folderChannel.invokeMapMethod<String, dynamic>(
          'deviceBudget',
        );
        available = await freeBytes(root);
      } on PlatformException {
        // Keep the manual choices on devices without hardware information.
      } on MissingPluginException {
        // Older platform runner.
      }
    }
    return DeviceBudget(
      mode: mode,
      memoryMiB: stats?['memoryMiB'] as int?,
      lowRam: stats?['lowRam'] == true,
      cores: stats?['cores'] as int?,
      free: available,
    );
  }

  Future<void> save(Directory root) async {
    await root.create(recursive: true);
    final f = _file(root);
    final temp = File('${f.path}.new');
    await temp.writeAsString(mode.name, flush: true);
    await temp.rename(f.path);
    activate();
  }

  void activate() {
    current = this;
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.maximumSizeBytes = enabled
        ? 6 << 20
        : (Platform.isIOS || Platform.isAndroid ? 24 << 20 : 100 << 20);
    cache.maximumSize = enabled ? 40 : 1000;
  }
}

Future<PotatoMode?> choosePotatoMode(
  BuildContext context,
  DeviceBudget device,
) {
  var mode = device.mode;
  return showDialog<PotatoMode>(
    context: context,
    useRootNavigator: false,
    builder: (c) => StatefulBuilder(
      builder: (c, update) {
        final effective = device.withMode(mode);
        return AlertDialog(
          scrollable: true,
          title: const Text('Potato Phone mode'),
          content: SizedBox(
            width: 396,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'For phones and tablets short on memory, storage or processing power.',
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final item in PotatoMode.values)
                      ChoiceChip(
                        label: Text(['Auto', 'On', 'Off'][item.index]),
                        selected: mode == item,
                        onSelected: (_) => update(() => mode = item),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  mode == PotatoMode.automatic
                      ? (device.reason == null
                            ? 'Auto is off on this device.'
                            : 'Auto is on. ${device.reason}.')
                      : (effective.enabled
                            ? 'Always on for this device.'
                            : 'Use normal image quality.'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                const Text(
                  'When on, covers and pages use less memory. Small lettering may look softer. Pages turn instantly and the scrubber shows page numbers. Auto layout opens one page at a time.',
                ),
                const SizedBox(height: 10),
                const Text(
                  'Imports leave 128 MiB free when space can be checked. Your original files and saved reading settings are unchanged.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, mode),
              child: const Text('Apply'),
            ),
          ],
        );
      },
    ),
  );
}
