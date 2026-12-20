import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:dart_smb2/dart_smb2.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';
import 'formats.dart';

enum Server { komga, webdav, smb, sftp }

typedef Item = ({String path, String name, bool folder});

class Remote {
  Remote(this.kind, this.base, this.user, this.secret, {http.Client? client})
    : httpClient = client ?? http.Client();
  final Server kind;
  final Uri base;
  final String user, secret;
  final http.Client httpClient;
  Smb2Pool? smb;
  SSHClient? ssh;
  SftpClient? sftp;
  bool more = false;
  String get root => switch (kind) {
    Server.smb => base.pathSegments.skip(1).join('/'),
    Server.sftp => base.path.isEmpty ? '/' : Uri.decodeComponent(base.path),
    Server.komga => '0',
    Server.webdav => base.toString().endsWith('/') ? base.toString() : '$base/',
  };
  Future<void> connect(Future<bool> Function(String) confirm) async {
    if (base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment) {
      throw const FormatException(
        'Enter a server address without credentials or query parameters.',
      );
    }
    if (kind == Server.smb) {
      if (base.scheme != 'smb' ||
          base.pathSegments.isEmpty ||
          base.pathSegments.first.isEmpty) {
        throw const FormatException('Use smb://host/share');
      }
      final parts = user.split('\\');
      smb = await Smb2Pool.connect(
        host: base.host,
        share: base.pathSegments.first,
        user: parts.last,
        domain: parts.length > 1 ? parts.first : null,
        password: secret,
        workers: 1,
        signing: true,
        timeoutSeconds: 15,
      );
    } else if (kind == Server.sftp) {
      if (base.scheme != 'sftp') {
        throw const FormatException('Use sftp://host/path');
      }
      final socket = await SSHSocket.connect(
        base.host,
        base.hasPort ? base.port : 22,
        timeout: const Duration(seconds: 15),
      );
      ssh = SSHClient(
        socket,
        username: user,
        onPasswordRequest: () => secret,
        onVerifyHostKeyBlob: (type, _, blob) => confirm(
          '$type\nSHA256:${base64.encode(sha256.convert(blob).bytes).replaceAll('=', '')}',
        ),
      );
      sftp = await ssh!.sftp();
    } else if (base.scheme != 'https' &&
        !(base.scheme == 'http' &&
            ['localhost', '127.0.0.1', '::1'].contains(base.host))) {
      throw const FormatException('Use HTTPS to protect your credentials.');
    }
  }

  Future<http.StreamedResponse> request(
    String method,
    Uri uri, {
    String? body,
  }) async {
    if (uri.origin != base.origin || uri.userInfo.isNotEmpty) {
      throw const FormatException('Unexpected server address');
    }
    final req = http.Request(method, uri)..followRedirects = false;
    if (user.isNotEmpty) {
      req.headers['Authorization'] =
          'Basic ${base64.encode(utf8.encode('$user:$secret'))}';
    } else if (kind == Server.komga && secret.isNotEmpty) {
      req.headers['X-API-Key'] = secret;
    }
    if (method == 'PROPFIND') {
      req.headers['Depth'] = '1';
    }
    if (body != null) {
      req.headers['Content-Type'] = method == 'POST'
          ? 'application/json'
          : 'application/xml';
      req.body = body;
    }
    final res = await httpClient.send(req).timeout(const Duration(seconds: 25));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      // A slow response body must not block sign-in after a rejected session.
      res.stream.listen(null).cancel().ignore();
      throw FormatException(
        'Server returned HTTP ${res.statusCode}. Check the path and permissions.',
      );
    }
    return res;
  }

  Future<List<Item>> list(String path) async {
    final items = <Item>[];
    void add(String key, String name, bool dir) {
      if (name.isEmpty ||
          name == '.' ||
          name == '..' ||
          name.contains('/') ||
          name.contains('\\')) {
        return;
      }
      if (dir || supported(name)) {
        items.add((path: key, name: name, folder: dir));
      }
    }

    switch (kind) {
      case Server.smb:
        for (final e in await smb!.listDirectory(path)) {
          add(p.posix.join(path, e.name), e.name, e.isDirectory);
        }
      case Server.sftp:
        for (final e in await sftp!.listdir(path)) {
          add(p.posix.join(path, e.filename), e.filename, e.attr.isDirectory);
        }
      case Server.komga:
        final url = Uri.parse(
          '${base.toString().replaceFirst(RegExp(r'/$'), '')}/api/v1/books',
        );
        final res = await request(
          'POST',
          Uri.parse('$url/list?page=$path&size=100'),
          body: '{}',
        );
        final data = jsonDecode(await res.stream.bytesToString(utf8));
        more =
            data['last'] == false ||
            ((data['totalPages'] ?? 0) > int.parse(path) + 1);
        for (final row in data['content']) {
          final name = row['name'] as String;
          final media = row['media']?['mediaType']
              ?.toString()
              .split(';')
              .first
              .trim()
              .toUpperCase();
          final ext = {
            for (final ext in bookExtensions)
              ext.substring(1).toUpperCase(): ext,
            'APPLICATION/X-MOBIPOCKET-EBOOK': '.mobi',
            'APPLICATION/VND.AMAZON.EBOOK': '.azw',
            'APPLICATION/VND.AMAZON.MOBI8-EBOOK': '.azw3',
            'APPLICATION/X-FICTIONBOOK+XML': '.fb2',
            'APPLICATION/X-FB2+XML': '.fb2',
            'IMAGE/VND.DJVU': '.djvu',
            'IMAGE/X-DJVU': '.djvu',
            'APPLICATION/VND.OPENXMLFORMATS-OFFICEDOCUMENT.WORDPROCESSINGML.DOCUMENT':
                '.docx',
            'APPLICATION/VND.OASIS.OPENDOCUMENT.TEXT': '.odt',
            'APPLICATION/RTF': '.rtf',
            'TEXT/RTF': '.rtf',
            'TEXT/HTML': '.html',
            'TEXT/MARKDOWN': '.md',
            'APPLICATION/VND.MS-HTMLHELP': '.chm',
            'MULTIPART/RELATED': '.mhtml',
            'TEXT/PLAIN': '.txt',
            'APPLICATION/EPUB+ZIP': '.epub',
            'APPLICATION/PDF': '.pdf',
            'APPLICATION/ZIP': '.cbz',
            'APPLICATION/X-ZIP-COMPRESSED': '.zip',
            'APPLICATION/X-CBZ': '.cbz',
            'APPLICATION/VND.COMICBOOK+ZIP': '.cbz',
            'APPLICATION/X-RAR-COMPRESSED': '.cbr',
            'APPLICATION/VND.RAR': '.cbr',
            'APPLICATION/X-7Z-COMPRESSED': '.cb7',
          }[media];
          final file = Uri.tryParse(row['url'] ?? '')?.pathSegments.lastOrNull;
          final filename = file != null && supported(file)
              ? file
              : supported(name)
              ? name
              : '$name${ext ?? ''}';
          add(
            '$url/${Uri.encodeComponent(row['id'].toString())}/file',
            filename,
            false,
          );
        }
      case Server.webdav:
        final uri = Uri.parse(path);
        final res = await request(
          'PROPFIND',
          uri,
          body:
              '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
        );
        final doc = XmlDocument.parse(await res.stream.bytesToString(utf8));
        for (final response in doc.descendants.whereType<XmlElement>().where(
          (e) => e.name.local == 'response',
        )) {
          final nodes = response.descendants.whereType<XmlElement>();
          final href = nodes
              .firstWhere((e) => e.name.local == 'href')
              .innerText;
          final child = uri.resolve(href);
          if (child.origin != base.origin ||
              child.userInfo.isNotEmpty ||
              !child.path.startsWith(uri.path) ||
              child.path == uri.path) {
            continue;
          }
          final dir = nodes.any((e) => e.name.local == 'collection');
          final name = child.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
          if (name != null) {
            add(
              dir && !child.path.endsWith('/') ? '$child/' : child.toString(),
              name,
              dir,
            );
          }
        }
    }
    items.sort(
      (a, b) => a.folder == b.folder
          ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
          : a.folder
          ? -1
          : 1,
    );
    return items;
  }

  Stream<List<int>> read(Item item) async* {
    if (kind == Server.smb) {
      yield* smb!.streamFile(item.path);
    } else if (kind == Server.sftp) {
      final file = await sftp!.open(item.path);
      try {
        yield* file.read();
      } finally {
        await file.close();
      }
    } else {
      final response = await request('GET', Uri.parse(item.path));
      final expected = response.headers.containsKey('content-encoding')
          ? null
          : response.contentLength;
      if (response.statusCode == 206) {
        response.stream.listen(null).cancel().ignore();
        throw const FormatException('Only part of the book was returned.');
      }
      var received = 0;
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        received += chunk.length;
        yield chunk;
      }
      if (expected != null && received != expected) {
        throw const FormatException(
          'The download was incomplete. Please retry.',
        );
      }
    }
  }

  Future<void> close() async {
    httpClient.close();
    try {
      await sftp?.close();
    } finally {
      ssh?.close();
    }
    await smb?.disconnect();
  }
}
