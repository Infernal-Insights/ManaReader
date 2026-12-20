part of 'document_reader.dart';

// Text UMD stores little-endian UTF-16 in separate zlib streams. Each #
// section has a total length including its 5-byte header. Each $ record
// includes a four-byte ID and a four-byte total length.
DocumentContent _readUmd(Uint8List bytes) {
  const invalid = FormatException('Damaged or unsupported UMD book.');
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 12 || data.getUint32(0) != 0xde9a9b89) throw invalid;
  int offset = 4, kind = 0, blocks = 0;
  int? length;
  String? title;
  bool table = false;
  final decoded = _UmdBuffer();
  while (offset < bytes.length) {
    final pos = offset;
    if (bytes[pos] == 0x23) {
      if (pos + 5 > bytes.length) throw invalid;
      final tag = data.getUint16(pos + 1, Endian.little);
      final size = bytes[pos + 4];
      offset += size;
      if (size < 5 || offset > bytes.length) throw invalid;
      if (tag == 1) {
        if (size < 6 || kind != 0) throw invalid;
        kind = bytes[pos + 5];
        if (kind != 1) {
          throw const FormatException('Only text UMD books are supported.');
        }
      } else if (tag == 2) {
        title = _utf16le(Uint8List.sublistView(bytes, pos + 5, offset));
      } else if (tag == 0x0b && size == 9) {
        length = data.getUint32(pos + 5, Endian.little);
      } else if (tag == 0x81 || tag == 0x82 || tag == 0x0c) {
        if (blocks > 0) break;
      }
      table = const {0x81, 0x82, 0x83, 0x84, 0x87}.contains(tag);
    } else if (bytes[pos] == 0x24) {
      if (pos + 9 > bytes.length || kind != 1) throw invalid;
      final size = data.getUint32(pos + 5, Endian.little);
      offset += size;
      if (size < 9 || offset > bytes.length) throw invalid;
      if (table) {
        table = false;
        continue;
      }
      if (++blocks > 4096) throw invalid;
      final sink = ZLibDecoder().startChunkedConversion(decoded);
      sink.add(Uint8List.sublistView(bytes, pos + 9, offset));
      sink.close();
    } else {
      throw invalid;
    }
  }
  final raw = decoded.data.takeBytes();
  if (blocks == 0 || (length != null && length != raw.length)) throw invalid;
  return (_Pages()..text(_utf16le(raw).replaceAll('\u2029', '\n'))).finish(
    title,
  );
}

String _utf16le(Uint8List bytes) {
  if (bytes.length.isOdd) throw const FormatException('Incomplete UMD text.');
  if (Endian.host == Endian.little && bytes.offsetInBytes.isEven) {
    return String.fromCharCodes(Uint16List.sublistView(bytes));
  }
  final data = ByteData.sublistView(bytes);
  return String.fromCharCodes(
    Iterable.generate(
      bytes.length ~/ 2,
      (i) => data.getUint16(i * 2, Endian.little),
    ),
  );
}

class _UmdBuffer implements Sink<List<int>> {
  final data = BytesBuilder();
  @override
  void add(List<int> chunk) {
    if (data.length + chunk.length > 16 << 20) {
      throw const FormatException('UMD text exceeds 16 MiB.');
    }
    data.add(chunk);
  }

  @override
  void close() {}
}
