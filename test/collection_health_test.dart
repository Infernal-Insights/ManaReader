import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/collection_health.dart';
import 'package:mana_reader/comic_feed.dart';
import 'package:mana_reader/feed_download.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-health-');
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'exact and repacked duplicates are separate from issue gaps and alternate editions',
    () async {
      final src = root.createTempSync();
      void archive(String name, String image, String metadata) {
        final zip = ZipFileEncoder()..create(p.join(src.path, name));
        zip.addArchiveFile(ArchiveFile.string('001.jpg', image));
        zip.addArchiveFile(ArchiveFile.string('ComicInfo.xml', metadata));
        zip.closeSync();
      }

      archive('a.cbz', 'page', 'one');
      File(p.join(src.path, 'a.cbz')).copySync(p.join(src.path, 'b.cbz'));
      archive('c.zip', 'page', 'different metadata');
      archive('d.cbz', 'other page', 'one');
      final files = discover([src.path]).files;
      final results = await findDuplicates(
        files,
        cancelled: () => false,
        progress: (_, _) {},
      );
      expect(
        results.singleWhere((r) => r.title == 'Identical files').files,
        hasLength(2),
      );
      expect(
        results.singleWhere((r) => r.title == 'Identical pages').files,
        hasLength(3),
      );
      final checks = reviewNumbers(
        files,
        (file) => (
          series: 'Northwind',
          issue: switch (file.filename) {
            'a.cbz' || 'b.cbz' => 'Vol. 1',
            'c.zip' => 'Vol. 4',
            _ => 'Ch. 27',
          },
        ),
      );
      expect(checks, hasLength(2));
      expect(checks.last.reason, contains('2–3'));
      expect(src.listSync(), hasLength(4));
    },
  );

  test(
    'OPDS follows section and pagination links and imports only open acquisitions',
    () {
      final feed = parseComicFeed(
        '''<feed xmlns="http://www.w3.org/2005/Atom"><title>Books</title>
      <link rel="next" href="two"/>
      <entry><title>Comics</title><link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="b"/></entry>
      <entry><title>Stories</title><link rel="http://opds-spec.org/acquisition/open-access" type="application/epub+zip" href="/get/23"/></entry>
      <entry><title>Paid</title><link rel="http://opds-spec.org/acquisition/buy" type="application/pdf" href="/shop.pdf"/></entry>
    </feed>''',
        Uri.parse('https://example.com/opds/root'),
      );
      expect(feed.entries, hasLength(2));
      expect(feed.next.toString(), 'https://example.com/opds/two');
      expect(feed.entries.first.catalog?.path, '/opds/b');
      expect(
        feedFile(feed.entries.last, root, feed.title).path,
        endsWith('.epub'),
      );
    },
  );

  test(
    'opt-in feed downloads only new enclosures, routes private folders and stops on removal',
    () async {
      final manager = Manager(root);
      addTearDown(manager.dispose);
      final path = root.createTempSync().path;
      manager.watchDownloads(path);
      manager.setPrivacy([path], private: true, folder: true);
      final source = Uri.parse('https://example.com/feed');
      const first =
          '<item><guid>old</guid><title>Old</title><enclosure url="https://example.com/old.txt"/></item>';
      const next =
          '<item><guid>new</guid><title>New</title><enclosure url="https://example.com/new.txt"/></item>';
      String xml(String items) =>
          '<rss><channel><title>Stories</title>$items</channel></rss>';
      final requests = <String>[];
      final client = FeedDownloader(
        client: MockClient((r) async {
          requests.add(r.url.path);
          return http.Response(
            r.url == source ? xml('$first$next') : 'Reading sample',
            200,
          );
        }),
      );
      addTearDown(client.close);
      manager.setFeed(source, 'Stories');
      manager.followNew(source, parseComicFeed(xml(first), source));
      expect(await manager.checkFeeds(client: client), 0);
      expect(await manager.checkFeeds(client: client), 0);
      expect(manager.files, isEmpty);
      expect(manager.privateFiles, hasLength(1));
      manager.setFeed(source, null);
      await manager.checkFeeds(client: client);
      expect(requests, ['/feed', '/new.txt', '/feed']);
    },
  );

  const folders = String.fromEnvironment('MANA_COLLECTION_CHECK');
  if (folders.isNotEmpty) {
    test(
      'read-only collection check reports only aggregate figures',
      () async {
        for (final path in folders.split(';')) {
          final before = discover([path]);
          final report = reviewNumbers(before.files, (f) => f.guess);
          final after = discover([path]);
          expect(after.files.length, before.files.length);
          expect(
            after.files
                .map((f) => f.stamp)
                .toSet()
                .difference(before.files.map((f) => f.stamp).toSet()),
            isEmpty,
          );
          // ignore: avoid_print
          print(
            'Checked ${before.files.length} files, ${report.length} possible numbering conflicts or gaps, ${before.skipped.length} inaccessible folders',
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }
}
