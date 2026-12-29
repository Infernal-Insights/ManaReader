import 'dart:convert';
import 'dart:math' as math;
import 'package:basic_utils/basic_utils.dart' show CryptoUtils, X509Utils;
import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' show ECPrivateKey, ECPublicKey;

String verificationNumber(String digest) => [
  for (var i = 0; i < 12; i += 4) digest.substring(i, i + 4).toUpperCase(),
].join('  ');

String pairingComparison(String pc, String reader) =>
    verificationNumber(sha256.convert(utf8.encode('$pc:$reader')).toString());

String certificatePin(String pem) {
  final body = RegExp(
    r'^-----BEGIN CERTIFICATE-----\s+([A-Za-z0-9/=+\s]+)-----END CERTIFICATE-----$',
  ).firstMatch(pem.trim())?.group(1);
  if (body == null) throw const FormatException();
  return sha256
      .convert(base64.decode(body.replaceAll(RegExp(r'\s'), '')))
      .toString();
}

String generateWifiIdentity() {
  final keys = CryptoUtils.generateEcKeyPair();
  final key = keys.privateKey as ECPrivateKey;
  // Separate subjects let the TLS stack distinguish trusted readers.
  // Use a random label rather than broadcasting any hardware identifier.
  final random = math.Random.secure();
  // basic_utils encodes an ASCII common name as ASN.1 PrintableString.
  // An underscore from base64url makes the entire certificate invalid in Chrome.
  final label = List.generate(
    12,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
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
