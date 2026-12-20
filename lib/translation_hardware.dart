part of 'local_librarian.dart';

/// Windows adapter names invalidate stale recommendations. Ollama's actual
/// placement is authoritative, including for headless and multi-GPU systems.
List<String> _displayAdapters() {
  if (!Platform.isWindows) return [];
  final device = calloc<DISPLAY_DEVICE>();
  try {
    final names = <String>{};
    for (var i = 0; i < 128; i++) {
      device.ref.cb = ffi.sizeOf<DISPLAY_DEVICE>();
      if (EnumDisplayDevices(ffi.nullptr, i, device, 0) == 0) break;
      final name = device.ref.DeviceString.trim();
      if (name.isNotEmpty) names.add(name);
    }
    return names.toList()..sort();
  } finally {
    calloc.free(device);
  }
}

enum TranslationDevice {
  standard('4B'),
  cpu('4B on CPU'),
  mixed('4B on GPU and CPU'),
  gpu('4B on GPU');

  const TranslationDevice(this.label);
  final String label;
}

typedef TranslationSample = ({int ms, int checks, TranslationDevice placement});

/// Shared by the Windows shelf, host and reader queue. No book content or
/// service credentials are used for calibration. All downloads are explicit.
class TranslationHardware extends ChangeNotifier {
  TranslationHardware(this.root, {this.factory, this.adapters});
  final Directory root;
  final LocalLibrarian Function()? factory;
  final List<String> Function()? adapters;
  TranslationDevice device = TranslationDevice.standard;
  bool get cpuOnly => device == TranslationDevice.cpu;
  bool get running => _pending != null;
  bool _disposed = false;
  Future<void>? _pending;
  bool retry = true;
  String details = '';
  List<String> graphics = const [];
  String status = '';
  LocalLibrarian? _checking;
  File get _file => File('${root.path}/.translation-device.json');

  Future<void> start({bool force = false}) {
    if (_disposed || !Platform.isWindows) return Future.value();
    if (_pending != null) return _pending!;
    if (!force && !retry) return Future.value();
    status = 'Checking this PC…';
    _pending = Future<void>.microtask(() => _run(force)).whenComplete(() {
      _pending = null;
      if (!_disposed) notifyListeners();
    });
    notifyListeners();
    return _pending!;
  }

  Future<void> _run(bool force) async {
    retry = true;
    device = TranslationDevice.standard;
    final model = factory?.call() ?? LocalLibrarian();
    _checking = model;
    try {
      try {
        graphics = (adapters ?? _displayAdapters)();
      } catch (_) {
        graphics = const [];
      }
      if (!model._installedIn(await model._translationTags())) {
        details = 'Install TranslateGemma 4B in Ollama to get started.';
        return;
      }
      final key = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                2,
                graphics,
                Platform.numberOfProcessors,
                LocalLibrarian.translationDigest,
                TranslationWindow.extended.tokens,
              ]),
            ),
          )
          .toString();
      if (!force && await _restore(key)) return;
      if (_disposed) return;
      // Never evict another local AI workload just to calibrate the reader.
      final live = await model
          ._request(
            'ps',
            translation: true,
            timeout: const Duration(seconds: 4),
          )
          .single;
      if (live['models'] is! List || (live['models'] as List).isNotEmpty) {
        details = 'Ollama is busy. Using 4B until the next check.';
        return;
      }
      final result = await _test(model);
      if (_disposed) return;
      if (result == null) {
        details =
            'Could not finish the speed test. Check Ollama and try again.';
        return;
      }
      device = result.placement;
      details = '4B · ${result.ms} ms · ${result.checks}/3 checks';
      retry = false;
      try {
        final tmp = File('${_file.path}.$pid.tmp');
        await tmp.writeAsString(
          jsonEncode({'key': key, 'device': device.name, 'details': details}),
          flush: true,
        );
        await tmp.rename(_file.path);
      } on FileSystemException {
        // The in-memory recommendation remains useful on read-only storage.
      }
    } catch (_) {
      details = 'Start Ollama to check translation speed on this PC.';
    } finally {
      model.close();
      _checking = null;
    }
  }

  Future<bool> _restore(String key) async {
    try {
      if (await _file.length() > 4096) return false;
      final data = jsonDecode(await _file.readAsString());
      if (data['key'] != key) return false;
      final saved = TranslationDevice.values.byName(data['device']);
      if (saved == TranslationDevice.standard) return false;
      details = data['details'] as String;
      device = saved;
      retry = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<TranslationSample?> _test(LocalLibrarian model) async {
    if (_disposed) return null;
    _checking = model;
    status = 'Testing 4B…';
    notifyListeners();
    var loaded = false;
    try {
      await model.startTranslation().timeout(const Duration(seconds: 35));
      loaded = true;
      TranslationDevice placement;
      try {
        placement = await model._placement();
      } on FormatException {
        placement = TranslationDevice.standard;
      }
      final times = <int>[];
      int checks = 0;
      for (final sample in [
        ('ここから駅まで歩いて15分だよ。', RegExp(r'\b(15|fifteen)\b')),
        ('明日の朝、駅の東口で。', RegExp(r'\btomorrow\b')),
        (
          '行くなって言ったのに。',
          RegExp(
            r"\b(not to go|don't go|not to leave|don't leave|stay|shouldn.t go)\b",
          ),
        ),
      ]) {
        if (_disposed) return null;
        final time = Stopwatch()..start();
        var answer = await model
            .translateJapanese(sample.$1, batch: true)
            .timeout(const Duration(seconds: 10));
        final repair = DialogueRepair.forLine(sample.$1, '');
        if (repair != null && repair.needsRetry(answer)) {
          final retry = await model
              .translateJapanese(repair.input, batch: true)
              .timeout(const Duration(seconds: 10));
          if (repair.accepts(retry)) answer = retry;
        }
        times.add(time.elapsedMilliseconds);
        if (sample.$2.hasMatch(answer.toLowerCase())) checks++;
      }
      times.sort();
      return (ms: times[1], checks: checks, placement: placement);
    } on TimeoutException {
      model.close();
      loaded = false;
      return null;
    } catch (_) {
      return null;
    } finally {
      if (loaded && !_disposed) await model.endTranslation();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _checking?.close();
    super.dispose();
  }
}
