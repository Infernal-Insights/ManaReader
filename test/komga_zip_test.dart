import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/remote.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final zip = ZipEncoder().encode(
    Archive()..addFile(ArchiveFile.bytes('Chapter/1.png', png)),
  );

  for (final (mime, url, expected) in [
    ('application/vnd.comicbook+zip', null, 'Moon.cbz'),
    ('application/x-zip-compressed', null, 'Moon.zip'),
    (null, 'file:///books/Moon%201.Zip', 'Moon 1.Zip'),
  ]) {
    test('Komga imports ${mime ?? url} as $expected', () async {
      final shelf = Shelf(Directory.systemTemp.createTempSync('mana-komga-'));
      addTearDown(
        () => shelf.retrySharingViolation(
          () => shelf.root.delete(recursive: true),
        ),
      );
      final remote = Remote(
        Server.komga,
        Uri.parse('https://home.example/komga'),
        '',
        'test-key',
        client: MockClient((request) async {
          if (request.method == 'POST') {
            expect(request.url.path, '/komga/api/v1/books/list');
            return http.Response(
              jsonEncode({
                'content': [
                  {
                    'id': '42',
                    'name': 'Moon',
                    if (mime != null) 'media': {'mediaType': mime},
                    'url': ?url,
                  },
                ],
                'last': true,
              }),
              200,
            );
          }
          expect(request.method, 'GET');
          expect(request.url.path, '/komga/api/v1/books/42/file');
          return http.Response.bytes(zip, 200);
        }),
      );
      addTearDown(remote.close);
      final item = (await remote.list(remote.root)).single;
      expect(item.name, expected);
      final book = (await shelf.add(item.name, remote.read(item)))!;
      expect(book.name, expected);
      expect(book.count, 1);
      final page = await book.page(0, 160);
      addTearDown(page.dispose);
      expect((page.width, page.height), (1, 1));
    });
  }
}
