import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, X509Utils;
import 'package:bonsoir/bonsoir.dart';
import 'package:mana_core/wifi_pairing.dart' show openReader;
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart' show ECPrivateKey, ECPublicKey;
import 'catalog.dart';
import 'device_budget.dart';
import 'manager.dart';
import 'formats.dart';
import 'reader.dart' show sequentialTitle;
import 'reading_sync.dart';
import 'transfer.dart' show encodeTransferCatalog, decodeTransferCatalog;
import 'secure_transfer.dart';
import 'storage.dart';
import 'private_access.dart';
import 'series_layout.dart';

part 'wifi_discovery.dart';
part 'wifi_host.dart';
part 'wifi_reader.dart';
part 'wifi_private.dart';
part 'wifi_preferences.dart';
part 'wifi_storage.dart';

const _type = '_manashelf._tcp';
const shelfPort = 49736;
const _timeout = Duration(seconds: 15);
typedef JsonMap = Map<String, dynamic>;

String _hash(String value) => sha256.convert(utf8.encode(value)).toString();
String _compare(String pc, String reader) =>
    verificationNumber(_hash('$pc:$reader'));
String shortId(String pin) => pin.substring(0, 6).toUpperCase();

/// Discovery is just a hint. Use only literal LAN addresses and always
/// authenticate the full certificate again, even for a remembered endpoint.
Uri localAddress(String raw) {
  final value = raw
      .trim()
      .replaceFirst(RegExp(r'^https://', caseSensitive: false), '')
      .replaceFirst(RegExp(r'/$'), '');
  if (!RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}(?::\d{1,5})?$').hasMatch(value)) {
    throw const FormatException(
      'Enter the local IP address shown in Mana Server.',
    );
  }
  final parts = value.split(':');
  final ip = InternetAddress.tryParse(parts.first);
  final port = parts.length == 1 ? shelfPort : int.tryParse(parts.last);
  if (ip != null &&
      ip.type == InternetAddressType.IPv4 &&
      parts.length <= 2 &&
      port != null &&
      port > 0 &&
      port <= 65535) {
    final b = ip.rawAddress;
    if (ip.isLoopback ||
        ip.isLinkLocal ||
        b[0] == 10 ||
        b[0] == 192 && b[1] == 168 ||
        b[0] == 172 && b[1] >= 16 && b[1] <= 31) {
      return Uri(scheme: 'https', host: ip.address, port: port);
    }
  }
  throw const FormatException(
    'Enter the local IP address shown in Mana Server.',
  );
}

Future<JsonMap> _readJson(Stream<List<int>> input, int max) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in input.timeout(_timeout)) {
    if (chunk.length + bytes.length > max) throw const FormatException();
    bytes.add(chunk);
  }
  final value = jsonDecode(utf8.decode(bytes.takeBytes()));
  if (value is! JsonMap) throw const FormatException();
  return value;
}

String _pin(String pem) {
  final body = RegExp(
    r'^-----BEGIN CERTIFICATE-----\s+([A-Za-z0-9/=+\s]+)-----END CERTIFICATE-----$',
  ).firstMatch(pem.trim())?.group(1);
  if (body == null) throw const FormatException();
  return sha256
      .convert(base64.decode(body.replaceAll(RegExp(r'\s'), '')))
      .toString();
}

String _generateIdentity() {
  final keys = CryptoUtils.generateEcKeyPair();
  final key = keys.privateKey as ECPrivateKey;
  // Separate subjects let the TLS stack distinguish trusted readers.
  // Use a random label rather than broadcasting any hardware identifier.
  final random = math.Random.secure();
  final label = base64UrlEncode(
    List<int>.generate(12, (_) => random.nextInt(256)),
  );
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'Mana Wi-Fi $label'},
    key,
    keys.publicKey as ECPublicKey,
  );
  return jsonEncode({
    'version': 2,
    'cert': X509Utils.generateSelfSignedCertificate(key, csr, 3650, cA: false),
    'key': CryptoUtils.encodeEcPrivateKeyToPem(key),
  });
}

class WifiIdentity {
  WifiIdentity._(this.cert, this._key) : pin = _pin(cert);
  final String cert, _key, pin;
  SecurityContext context() => SecurityContext()
    ..useCertificateChainBytes(utf8.encode(cert))
    ..usePrivateKeyBytes(utf8.encode(_key));
  static Future<WifiIdentity> load({
    bool create = true,
    bool newPair = false,
  }) async {
    const storage = FlutterSecureStorage();
    const name = 'mana.wifi.identity.v1';
    var raw = await storage.read(key: name);
    // Retain existing pairings on upgrade. Only replace a legacy identity
    // when a reader without a saved PC explicitly starts a new pairing.
    if (raw == null || newPair && jsonDecode(raw)['version'] != 2) {
      if (!create) {
        throw const FormatException('Device identity unavailable. Pair again.');
      }
      raw = await Isolate.run(_generateIdentity);
      await storage.write(key: name, value: raw);
    }
    return _decode(raw!);
  }

  static WifiIdentity _decode(String data) {
    final decoded = jsonDecode(data);
    return WifiIdentity._(decoded['cert'], decoded['key']);
  }

  @visibleForTesting
  static WifiIdentity temporary() => _decode(_generateIdentity());
}

class WifiScope extends InheritedWidget {
  const WifiScope({super.key, required this.node, required super.child});
  final WifiNode node;
  static WifiNode? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WifiScope>()?.node;
  @override
  bool updateShouldNotify(WifiScope oldWidget) => oldWidget.node != node;
}

abstract class WifiNode extends ChangeNotifier {
  WifiNode(this.shelf, this.network, this.identity) {
    if (shelf.isPrivate) throw ArgumentError('Use the main library.');
  }
  final Shelf shelf;
  final bool network;
  WifiIdentity? identity;
  bool closed = false;
  String status = '';
  VoidCallback? refreshLibrary;
  final settings = <String, dynamic>{};
  File get _config => File(p.join(shelf.root.path, '.wifi-sync.json'));
  void restore() {
    if (_config.existsSync()) {
      settings.addAll(jsonDecode(_config.readAsStringSync()));
    }
  }

  // Contains public certificates, content identifiers and preferences.
  // No pairing challenges or private keys are kept in library storage.
  void save() {
    final tmp = File('${_config.path}.new');
    tmp.writeAsStringSync(jsonEncode(settings), flush: true);
    tmp.renameSync(_config.path);
  }

  // Record outcomes only. Never log book names, folders, addresses, PINs,
  // transport exceptions or progress messages (which may contain titles).
  List<({DateTime time, String message, bool warning})> get activity => [
    for (final entry in settings['activity'] as List? ?? const [])
      if (entry case {
        'at': int at,
        'message': String message,
        'warning': bool warning,
      })
        (
          time: DateTime.fromMillisecondsSinceEpoch(at),
          message: message,
          warning: warning,
        ),
  ];

  void record(String message, {bool warning = false}) {
    if (closed) return;
    final list = settings.putIfAbsent('activity', () => <dynamic>[]) as List;
    if (list.isNotEmpty && list.first['message'] == message) list.removeAt(0);
    list.insert(0, {
      'at': DateTime.now().millisecondsSinceEpoch,
      'message': message,
      'warning': warning,
    });
    if (list.length > 20) list.removeRange(20, list.length);
    try {
      save();
      changed(message);
    } on FileSystemException {
      changed(
        'Couldn’t save sync details. Check the space available on this device.',
      );
    }
  }

  void clearActivity() {
    settings.remove('activity');
    save();
    changed();
  }

  void changed([String? message]) {
    if (closed) return;
    if (message != null) status = message;
    notifyListeners();
  }

  Future<void> start();
  @override
  void dispose() {
    closed = true;
    refreshLibrary = null;
    super.dispose();
  }
}
