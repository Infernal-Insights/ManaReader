import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/remote.dart';
import 'package:mana_reader/services.dart';
import 'package:koni_archive/io.dart' as ka;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:archive/archive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('mana-feature-'));
  tearDown(
    () => Shelf(root).retrySharingViolation(() => root.delete(recursive: true)),
  );
  final png = File(
    'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
  ).readAsBytesSync();
  test('MyAnimeList gzip export reads titles and progress offline', () async {
    final file = File('${root.path}/test.xml.gz');
    await file.writeAsBytes(
      gzip.encode(
        utf8.encode(
          '<myanimelist><manga><manga_title><![CDATA[One & Two]]></manga_title><manga_mangadb_id>13</manga_mangadb_id><my_status>Reading</my_status><my_read_chapters>17</my_read_chapters></manga></myanimelist>',
        ),
      ),
    );
    final entry = (await readMalExport(file)).single;
    expect(entry.name, 'One & Two');
    expect(entry.info, 'Reading · 17 chapters read');
    expect(entry.link, 'https://myanimelist.net/manga/13');
  });
  test('7z and TAR page ordering, import and cover', () async {
    for (final kind in ['cb7', 'cbt']) {
      final file = File('${root.path}/archive.$kind');
      final writer = await ka.createArchiveFile(
        file.path,
        format: kind == 'cb7'
            ? const ka.SevenZWriteFormat()
            : const ka.TarWriteFormat(),
      );
      for (final n in [10, 2]) {
        await writer.addBytes(ka.ArchiveEntrySpec(path: '$n.png'), png);
      }
      await writer.close();
      final b = (await Shelf(root).add('volume.$kind', file.openRead()))!;
      expect(b.data['pages'], ['2.png', '10.png']);
      expect(b.cover.lengthSync(), greaterThan(0));
    }
  });
  test('EPUB follows spine, preserves inline art and ignores scripts', () async {
    final a = Archive()
      ..addFile(
        ArchiveFile.string(
          'META-INF/container.xml',
          '<container><rootfile full-path="O/content.opf"/></container>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'O/content.opf',
          '<package><metadata><title>The Moon</title></metadata><manifest><item id="ch" href="story.xhtml"/></manifest><spine page-progression-direction="rtl"><itemref idref="ch"/></spine></package>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'O/story.xhtml',
          '<p>Before</p><img src="image.png"><script>no()</script><p>After</p>',
        ),
      )
      ..addFile(ArchiveFile.bytes('O/image.png', png));
    final b = (await Shelf(
      root,
    ).add('wrong.epub', Stream.value(ZipEncoder().encode(a))))!;
    expect(b.series, 'The Moon');
    expect(b.rtl, true);
    expect(b.count, 3);
    expect(b.textAt(0), 'Before');
    expect(b.textAt(2), 'After');
    await b.setCover(1);
  });
  test('plain text preserves progress across restart', () async {
    final b = (await Shelf(
      root,
    ).add('Book.txt', Stream.value(utf8.encode('A paragraph. ' * 240))))!;
    expect(b.count, greaterThan(1));
    b.data['index'] = 1;
    b.save();
    expect((Shelf(root)..load()).books.single.textAt(1), isNotEmpty);
  });
  test('WebDAV ignores external hosts, reads file', () async {
    final remote = Remote(
      Server.webdav,
      Uri.parse('https://home.example/books'),
      'user',
      'pass',
      client: MockClient((r) async {
        expect(r.followRedirects, false);
        expect(r.headers['Authorization'], startsWith('Basic '));
        if (r.method == 'PROPFIND') {
          return http.Response(
            '<D:multistatus xmlns:D="DAV:"><D:response><D:href>/books/</D:href></D:response><D:response><D:href>/books/My%20Book.cbz</D:href></D:response><D:response><D:href>https://foreign.example/books/b.cbz</D:href></D:response></D:multistatus>',
            207,
          );
        }
        return http.Response('data', 200);
      }),
    );
    final item = (await remote.list(remote.root)).single;
    expect(item.name, 'My Book.cbz');
    expect(await utf8.decodeStream(remote.read(item)), 'data');
    await remote.close();
  });
  test('Komga lists and downloads with API key', () async {
    final remote = Remote(
      Server.komga,
      Uri.parse('https://home.example/komga'),
      '',
      'test-key',
      client: MockClient((r) async {
        expect(r.headers['X-API-Key'], 'test-key');
        if (r.method == 'POST') {
          expect(r.url.path, '/komga/api/v1/books/list');
          return http.Response(
            '{"content":[{"id":"123","name":"Book","url":"file:///server/Series/Book.cbz"}],"last":true}',
            200,
          );
        }
        expect(r.url.path, '/komga/api/v1/books/123/file');
        return http.Response('content', 200);
      }),
    );
    final book = (await remote.list('0')).single;
    expect(book.name, 'Book.cbz');
    expect(await utf8.decodeStream(remote.read(book)), 'content');
    await remote.close();
  });
  test('MAL client ID list, AniList bearer and MangaDex title', () async {
    final client = MockClient((r) async {
      if (r.url.host == 'api.myanimelist.net') {
        expect(r.headers['X-MAL-CLIENT-ID'], 'key');
        expect(r.url.path, '/v2/users/test/mangalist');
        return http.Response(
          '{"data":[{"node":{"id":1,"title":"Example"},"list_status":{"num_chapters_read":7}}]}',
          200,
        );
      }
      if (r.url.host == 'graphql.anilist.co') {
        expect(r.headers['Authorization'], 'Bearer abc');
        return http.Response(
          '{"data":{"Page":{"mediaList":[{"media":{"id":2,"title":{"romaji":"Example"}},"status":"CURRENT","progress":8}]}}}',
          200,
        );
      }
      expect(r.headers.containsKey('Authorization'), false);
      return http.Response(
        '{"data":[{"id":"id","attributes":{"title":{"en":"Example"}}}]}',
        200,
      );
    });
    if (storeBuild) {
      await expectLater(
        lookup(client, Catalog.mal, 'test', list: true, clientId: 'key'),
        throwsFormatException,
      );
    } else {
      expect(
        (await lookup(
          client,
          Catalog.mal,
          'test',
          list: true,
          clientId: 'key',
        )).single.info,
        contains('7 chapters'),
      );
    }
    expect(
      (await lookup(
        client,
        Catalog.aniList,
        'test',
        list: true,
        token: 'abc',
      )).single.info,
      contains('8 chapters'),
    );
    if (storeBuild) {
      await expectLater(
        lookup(client, Catalog.dex, 'Example', token: 'ignore'),
        throwsFormatException,
      );
    } else {
      expect(
        (await lookup(
          client,
          Catalog.dex,
          'Example',
          token: 'ignore',
        )).single.name,
        'Example',
      );
    }
    client.close();
  });
  testWidgets('Mana Server routes Komga downloads through its own manager', (
    t,
  ) async {
    final manager = Manager(root);
    addTearDown(manager.dispose);
    await t.pumpWidget(MaterialApp(home: DesktopManager(manager, Shelf(root))));
    await t.tap(find.text('Connections'));
    await t.pumpAndSettle();
    expect(find.text('Download folder'), findsOneWidget);
    expect(find.text('Komga'), findsOneWidget);
    await t.ensureVisible(find.text('Komga'));
    await t.pumpAndSettle();
    await t.tap(find.text('Komga'));
    await t.pumpAndSettle();
    final browser = t.widget<Browse>(find.byType(Browse));
    expect(browser.manager.sessions, same(manager.sessions));
    expect(browser.server, Server.komga);
    expect(find.text('Connect'), findsOneWidget);
  });
  const cbr = String.fromEnvironment('CBR');
  if (cbr.isNotEmpty) {
    test('read RAR fixture', () async {
      final pages = await archivePages(cbr);
      expect(pages, isNotEmpty);
      final bytes = await archivePage(cbr, pages.first);
      expect(bytes, isNotEmpty);
      stdout.writeln(
        'CBR ${pages.length} entries, first ${bytes.length} bytes',
      );
    });
  }
}
