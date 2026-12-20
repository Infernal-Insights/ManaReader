import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, X509Utils;
import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' show ECPrivateKey, ECPublicKey;

// A short-lived self-signed TLS identity. Compare the verification number
// out of band before sending any session code or library metadata.
class TransferIdentity {
  const TransferIdentity(this.context, this.fingerprint);
  final SecurityContext context;
  final String fingerprint;

  static Future<TransferIdentity> create() async {
    final pair = await Isolate.run(() {
      final keys = CryptoUtils.generateEcKeyPair();
      final private = keys.privateKey as ECPrivateKey;
      final request = X509Utils.generateEccCsrPem(
        {'CN': 'Mana Reader'},
        private,
        keys.publicKey as ECPublicKey,
      );
      return (
        X509Utils.generateSelfSignedCertificate(private, request, 1, cA: false),
        CryptoUtils.encodeEcPrivateKeyToPem(private),
      );
    });
    final certificate = base64.decode(
      pair.$1
          .split('\n')
          .where((s) => !s.startsWith('---'))
          .join()
          .replaceAll('\r', ''),
    );
    final server = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(pair.$1))
      ..usePrivateKeyBytes(utf8.encode(pair.$2));
    return TransferIdentity(server, sha256.convert(certificate).toString());
  }
}

String verificationNumber(String digest) => [
  for (var i = 0; i < 12; i += 4) digest.substring(i, i + 4).toUpperCase(),
].join('  ');

class TransferPeer {
  const TransferPeer(this.uri, this.fingerprint);
  final Uri uri;
  final String fingerprint;
  // No request or code is sent while discovering the certificate.
  static Future<TransferPeer> inspect(Uri uri) async {
    if (uri.scheme != 'https') {
      throw const FormatException('Use the HTTPS transfer address.');
    }
    final socket = await SecureSocket.connect(
      uri.host,
      uri.port,
      context: SecurityContext(),
      timeout: const Duration(seconds: 8),
      onBadCertificate: (_) => true,
    );
    try {
      final cert = socket.peerCertificate;
      if (cert == null) throw const HandshakeException('Missing certificate');
      return TransferPeer(uri, sha256.convert(cert.der).toString());
    } finally {
      socket.destroy();
    }
  }

  HttpClient client({HttpOverrides? overrides}) {
    final ctx = SecurityContext();
    final client = overrides?.createHttpClient(ctx) ?? HttpClient(context: ctx);
    client.findProxy = (_) => 'DIRECT';
    client.badCertificateCallback = (cert, host, port) =>
        host == uri.host &&
        port == uri.port &&
        sha256.convert(cert.der).toString() == fingerprint;
    return client;
  }
}
