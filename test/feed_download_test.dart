import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/comic_feed.dart';
import 'package:mana_reader/feed_download.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final feedUri = Uri.parse('https://comics.example/feed');
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final zip = ZipEncoder().encode(
    Archive()..addFile(ArchiveFile.bytes('Chapter/1.png', png)),
  );
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-rss-test-');
  });
  tearDown(() => root.deleteSync(recursive: true));

  FeedDownloader downloader(MockClientHandler handler) {
    final client = FeedDownloader(client: MockClient(handler));
    addTearDown(client.close);
    return client;
  }

  test(
    'Feed pages become an ordered CBZ with original bytes and credit',
    () async {
      final paths = <String>[];
      final client = downloader((request) async {
        expect(request.followRedirects, false);
        paths.add(request.url.path);
        return switch (request.url.path) {
          '/feed' => http.Response('', 302, headers: {'location': 'new/rss'}),
          '/new/rss' => http.Response('''
<rss><channel><title>Fire &amp; Ice</title>
<item><title>Vol. 2: Snow &lt;rain&gt;</title><guid>id-2</guid>
<link>https://comics.example/issue/2</link>
<description><![CDATA[
  <img src="first" title="Eyes &amp; ears">
  <img src="https://cdn.example/second.png">
]]></description></item>
<item><title>Announcement</title><link>https://comics.example/news</link></item>
</channel></rss>''', 200),
          '/new/first' || '/second.png' => http.Response.bytes(png, 200),
          _ => fail('Unexpected request'),
        };
      });
      final feed = await client.load(feedUri);
      expect(paths, ['/feed', '/new/rss']);
      final entry = feed.entries.first;
      final file = await client.download(entry, root, feed.title);
      expect(file.path, feedFile(entry, root, feed.title).path);
      expect(file.parent.path, root.path);
      expect(p.basename(file.path), isNot(contains(RegExp(r'[<>:"/\\|?*]'))));
      final book = scan(file.path);
      expect(book.pages, ['0001.png', '0002.png']);
      expect(extract(file.path, book.pages.first), png);
      final info = XmlDocument.parse(book.metadata!).rootElement;
      expect(info.getElement('Series')!.innerText, 'Fire & Ice');
      expect(info.getElement('Title')!.innerText, 'Vol. 2: Snow <rain>');
      expect(info.getElement('Notes')!.innerText, 'Eyes & ears');
      expect(info.getElement('Web')!.innerText, entry.link.toString());
      // Repeating an import leaves the saved file untouched. A post with
      // only a link cannot trigger a fetch from either the feed or the page.
      await client.download(entry, root, feed.title);
      await expectLater(
        client.download(feed.entries.last, root, feed.title),
        throwsFormatException,
      );
      expect(paths, ['/feed', '/new/rss', '/new/first', '/second.png']);
      expect(root.listSync(), hasLength(1));
    },
  );

  test('Download enclosures unchanged and avoid duplicate requests', () async {
    final attachment = Uri.parse('https://comics.example/v.cbz?edition=1');
    final entry = ComicEntry(
      id: 'v1',
      title: '../../test',
      enclosure: attachment,
    );
    var calls = 0;
    final client = downloader((request) async {
      calls++;
      expect(request.url, attachment);
      return http.Response.bytes(zip, 200);
    });
    final downloads = await Future.wait([
      client.download(entry, root, '../Story'),
      client.download(entry, root, '../Story'),
    ]);
    final file = downloads.first;
    expect(file.parent.path, root.path);
    expect(file.readAsBytesSync(), zip);
    expect(file.path, downloads.last.path);
    final renamed = ComicEntry(
      id: entry.id,
      title: 'A corrected title',
      enclosure: attachment,
    );
    expect(feedFile(renamed, root, '../Story').path, isNot(file.path));
    final restarted = downloader(
      (_) async => fail('Already downloaded a renamed post'),
    );
    expect(
      (await restarted.download(renamed, root, '../Story')).path,
      file.path,
    );
    expect(root.listSync(), hasLength(1));
    expect(calls, 1);
    final other = ComicEntry(
      id: 'v2',
      title: entry.title,
      enclosure: attachment,
    );
    expect(feedFile(other, root, '../Story').path, isNot(file.path));
  });

  test(
    'Reject media redirects to private hosts and never leave parts',
    () async {
      final entry = ComicEntry(
        id: 'id',
        title: 'Episode',
        images: [feedUri.resolve('art')],
      );
      final paths = <String>[];
      final client = downloader((request) async {
        paths.add(request.url.path);
        return http.Response(
          '',
          307,
          headers: {'location': 'https://127.0.0.1/image'},
        );
      });
      await expectLater(
        client.load(Uri.parse('file:///test')),
        throwsFormatException,
      );
      await expectLater(
        client.download(entry, root, 'Story'),
        throwsFormatException,
      );
      expect(paths, ['/art']);
      expect(root.listSync(), isEmpty);
    },
  );

  test(
    'Failed and malformed downloads can be retried without a partial book',
    () async {
      final page = ComicEntry(
        id: 'id',
        title: 'Episode',
        images: [feedUri.resolve('page')],
      );
      final comic = ComicEntry(
        id: 'news',
        title: 'News',
        enclosure: feedUri.resolve('news.pdf'),
      );
      final client = downloader(
        (_) async => http.Response('<html>Sign in</html>', 200),
      );
      for (final entry in [page, comic]) {
        await expectLater(
          client.download(entry, root, 'Series'),
          throwsFormatException,
        );
        expect(root.listSync(), isEmpty);
      }
      final retry = downloader((_) async => http.Response.bytes(png, 200));
      expect((await retry.download(page, root, 'Series')).existsSync(), isTrue);
    },
  );

  test('Size limit is checked for feeds before parsing', () async {
    final client = downloader(
      (_) async => http.Response.bytes(List.filled((2 << 20) + 1, 0), 200),
    );
    await expectLater(
      client.load(feedUri),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'reason',
          contains('size limit'),
        ),
      ),
    );
  });

  test('A file created mid-download is never replaced', () async {
    final entry = ComicEntry(
      id: 'collision',
      title: 'Issue',
      enclosure: feedUri.resolve('episode.cbz'),
    );
    final target = feedFile(entry, root, 'Archive');
    final client = downloader((_) async {
      target.writeAsStringSync('original');
      return http.Response.bytes(zip, 200);
    });
    await expectLater(
      client.download(entry, root, 'Archive'),
      throwsA(anyOf(isA<FormatException>(), isA<FileSystemException>())),
    );
    expect(target.readAsStringSync(), 'original');
    expect(root.listSync(), hasLength(1));
  });
}
