import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

// An app-level privacy screen. This verifier does not encrypt book files.
class PrivateAccess {
  PrivateAccess(Directory library)
    : _dir = Directory(p.join(library.path, '.private'));
  final Directory _dir;
  File get _key => File(p.join(_dir.path, 'access.json'));
  File get _delay => File(p.join(_dir.path, 'retry.json'));
  bool get configured =>
      _key.existsSync() || Directory(p.join(_dir.path, 'books')).existsSync();

  // Receiving is write-only. The transfer session never asks for the PIN,
  // but an incomplete setup must not accept a private book.
  bool get readyForDelivery {
    try {
      final record = jsonDecode(_key.readAsStringSync());
      return record['version'] == 1 &&
          base64.decode(record['salt']).length == 16 &&
          base64.decode(record['digest']).length == 32;
    } catch (_) {
      return false;
    }
  }

  static bool valid(String value) => RegExp(r'^[0-9]{6,12}$').hasMatch(value);

  static Future<Uint8List> _derive(String pin, Uint8List salt) =>
      Isolate.run(() {
        final kdf = Argon2BytesGenerator()
          ..init(
            Argon2Parameters(
              Argon2Parameters.ARGON2_id,
              salt,
              iterations: 2,
              memory: 19456,
              lanes: 1,
              desiredKeyLength: 32,
            ),
          );
        return kdf.process(Uint8List.fromList(utf8.encode(pin)));
      });

  Future<void> _save(File file, Map<String, Object> value) async {
    final tmp = File('${file.path}.new');
    await tmp.writeAsString(jsonEncode(value), flush: true);
    await tmp.rename(file.path);
  }

  Future<void> create(String pin) async {
    if (configured) throw StateError('Private library already set up.');
    await _writePin(pin, creating: true);
  }

  Future<void> change(String current, String pin) async {
    if (!await check(current)) throw const WrongPin();
    await _writePin(pin, creating: false);
  }

  Future<void> _writePin(String pin, {required bool creating}) async {
    if (!valid(pin)) throw const FormatException('Enter 6 to 12 digits.');
    final random = Random.secure();
    final salt = Uint8List.fromList(
      List.generate(16, (_) => random.nextInt(256)),
    );
    final digest = await _derive(pin, salt);
    await _dir.create(recursive: true);
    if (creating && configured) throw StateError('Already set up.');
    await _save(_key, {
      'version': 1,
      'salt': base64.encode(salt),
      'digest': base64.encode(digest),
    });
  }

  Future<bool> check(String pin) async {
    if (!valid(pin)) return false;
    int failures = 0;
    if (await _delay.exists()) {
      final record = jsonDecode(await _delay.readAsString());
      failures = record['failures'] as int;
      final ms =
          (record['until'] as int) - DateTime.now().millisecondsSinceEpoch;
      if (ms > 0) throw PinDelay((ms + 999) ~/ 1000);
    }
    final record = jsonDecode(await _key.readAsString());
    if (record['version'] != 1) {
      throw const FormatException('Unrecognized PIN record.');
    }
    final salt = base64.decode(record['salt']);
    final expected = base64.decode(record['digest']);
    if (expected.length != 32 || salt.length != 16) {
      throw const FormatException('Invalid PIN record.');
    }
    final actual = await _derive(pin, salt);
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= expected[i] ^ actual[i];
    }
    if (difference == 0) {
      if (await _delay.exists()) await _delay.delete();
      return true;
    }
    failures++;
    final delay = failures < 5 ? 0 : 30 << min(failures - 5, 4);
    await _save(_delay, {
      'failures': failures,
      'until': DateTime.now().millisecondsSinceEpoch + delay * 1000,
    });
    if (delay > 0) throw PinDelay(delay);
    return false;
  }
}

class PinDelay implements Exception {
  const PinDelay(this.seconds);
  final int seconds;
}

class WrongPin implements Exception {
  const WrongPin();
}
