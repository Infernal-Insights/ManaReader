part of 'document_reader.dart';

// Read a saved page from its MIME envelope. Locations are keys into this
// message only. Content on the network or elsewhere on disk is never loaded.
Future<DocumentContent> _readWebArchive(Uint8List bytes) async {
  final head = String.fromCharCodes(bytes, 0, bytes.length.clamp(0, 65536));
  final end = head.indexOf('\r\n\r\n');
  if (end < 0) throw const FormatException('Missing web archive headers.');
  final header = head.substring(0, end).replaceAll(RegExp(r'\r\n[ \t]+'), ' ');
  final type = RegExp(
    r'^content-type:[ \t]*(.+)',
    multiLine: true,
    caseSensitive: false,
  ).firstMatch(header)?[1];
  final envelope = ContentType.parse(type ?? 'text/plain');
  final boundary = envelope.parameters['boundary'];
  if (envelope.primaryType != 'multipart' ||
      boundary == null ||
      boundary.isEmpty ||
      boundary.length > 200) {
    throw const FormatException('Missing web archive boundary.');
  }
  final start = envelope.parameters['start'];
  String? markup;
  Uri? base;
  final resources = <String, Uint8List>{};
  final stream = Stream<List<int>>.value(Uint8List.sublistView(bytes, end + 4));
  var count = 0;
  await for (final part in stream.transform(
    MimeMultipartTransformer(boundary),
  )) {
    if (++count > 2048) {
      throw const FormatException('Too many web archive parts.');
    }
    final headers = part.headers;
    final content = ContentType.parse(headers['content-type'] ?? 'text/plain');
    final id = headers['content-id'];
    final location = headers['content-location'];
    final isHtml =
        content.mimeType == 'text/html' ||
        content.mimeType == 'application/xhtml+xml';
    final image = content.primaryType == 'image';
    if (!image &&
        (!isHtml || (markup != null && (start == null || start != id)))) {
      await part.drain<void>();
      continue;
    }
    final body = BytesBuilder(copy: false);
    await for (final chunk in part) {
      body.add(chunk);
    }
    final decoded = _decodePart(
      body.takeBytes(),
      headers['content-transfer-encoding'],
    );
    if (image) {
      if (location != null) resources[location] = decoded;
      if (id != null) {
        resources['cid:${id.replaceAll(RegExp(r'[<>]'), '')}'] = decoded;
      }
    } else {
      base = location == null ? null : Uri.tryParse(location);
      final charset = content.charset?.toLowerCase();
      markup = charset == 'iso-8859-1' || charset == 'windows-1252'
          ? latin1.decode(decoded)
          : utf8.decode(decoded, allowMalformed: true);
    }
  }
  if (markup == null) throw const FormatException('No saved HTML page found.');
  final out = _Pages();
  out.addHtml(
    markup,
    (ref) => resources[ref] ?? resources[base?.resolve(ref).toString()],
  );
  return out.finish(html.parse(markup).querySelector('title')?.text);
}

Uint8List _decodePart(Uint8List bytes, String? encoding) {
  switch (encoding?.trim().toLowerCase()) {
    case 'base64':
      return base64.decode(ascii.decode(bytes).replaceAll(RegExp(r'\s+'), ''));
    case 'quoted-printable':
      final out = BytesBuilder();
      for (int i = 0; i < bytes.length; i++) {
        if (bytes[i] != 61) {
          out.addByte(bytes[i]);
          continue;
        }
        if (i + 2 >= bytes.length) {
          throw const FormatException('Truncated saved page.');
        }
        final pair = String.fromCharCodes(bytes, i + 1, i + 3);
        if (pair != '\r\n') out.addByte(int.parse(pair, radix: 16));
        i += 2;
      }
      return out.takeBytes();
    case null:
    case '7bit':
    case '8bit':
    case 'binary':
      return bytes;
    default:
      throw const FormatException('Unsupported web archive encoding.');
  }
}
