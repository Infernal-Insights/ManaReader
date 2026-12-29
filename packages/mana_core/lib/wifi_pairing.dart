import 'dart:convert';
import 'dart:io';

import 'wifi_identity.dart';

const shelfPort = 49736;

/// Open pairing skips human approval, never the reader's TLS identity.
/// Keep this separate from /pair so a stale QR or comparison-code request
/// cannot silently turn into a different kind of enrollment.
({String cert, String id, String name}) openReader(Map<String, dynamic> body) {
  final cert = body['cert'];
  final name = body['name'];
  if (cert is! String ||
      body.containsKey('number') ||
      name is! String ||
      name.trim().isEmpty ||
      name.length > 80 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
    throw const FormatException('Invalid reader.');
  }
  final id = certificatePin(cert);
  // Validate a single certificate before touching the live trust store.
  try {
    SecurityContext().setTrustedCertificatesBytes(utf8.encode(cert));
  } on TlsException {
    throw const FormatException('Invalid reader certificate.');
  }
  return (cert: cert, id: id, name: name.trim());
}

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

/// The QR is a short-lived pairing invitation, never persisted.
typedef WifiInvitation = ({String address, String pin, String number});

String wifiPairingQr(String address, String pin, String number) {
  final uri = localAddress(address);
  if (InternetAddress(uri.host).isLoopback ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin) ||
      !RegExp(r'^[0-9]{32}$').hasMatch(number)) {
    throw const FormatException();
  }
  // Keep v2 invitations readable by already-installed tablet builds.
  return Uri(
    scheme: 'manashelf',
    host: 'pair',
    queryParameters: {
      'v': '2',
      'address': uri.authority,
      'identity': pin,
      'number': number,
    },
  ).toString();
}

WifiInvitation parseWifiPairingQr(String value) {
  if (value.length > 512) throw const FormatException();
  final uri = Uri.parse(value);
  final fields = uri.queryParametersAll;
  if ((uri.scheme != 'manashelf' && uri.scheme != 'manaserver') ||
      uri.host != 'pair' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.path.isNotEmpty ||
      uri.hasFragment ||
      fields.length != 4 ||
      fields['v']?.length != 1 ||
      fields['v']?.single != '2' ||
      fields['address']?.length != 1 ||
      fields['identity']?.length != 1 ||
      fields['number']?.length != 1) {
    throw const FormatException();
  }
  final address = localAddress(fields['address']!.single);
  final pin = fields['identity']!.single;
  final number = fields['number']!.single;
  if (InternetAddress(address.host).isLoopback ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin) ||
      !RegExp(r'^[0-9]{32}$').hasMatch(number)) {
    throw const FormatException();
  }
  return (address: address.authority, pin: pin, number: number);
}
