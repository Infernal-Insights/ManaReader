import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/feed_download.dart';
import 'package:mana_reader/feed_page.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/shelf_downloads.dart';

void main() {
  late Directory root;
  late Manager manager;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-rss-ui-');
    manager = Manager(root);
  });
  tearDown(() {
    manager.dispose();
    root.deleteSync(recursive: true);
  });

  const address = 'https://comic.example/news.xml';
  testWidgets(
    'A public feed can be previewed, saved and removed without fetching images',
    (t) async {
      final requests = <Uri>[];
      final client = FeedDownloader(
        client: MockClient((req) async {
          requests.add(req.url);
          return http.Response(
            '''<rss version="2.0"><channel><title>Little Lantern</title>
        <item><title>Day One</title><link>https://comic.example/1</link>
          <description><![CDATA[<img src="/comic.png">]]></description></item>
        <item><title>Day Two</title><link>https://comic.example/2</link></item>
      </channel></rss>''',
            200,
          );
        }),
      );
      addTearDown(client.close);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1030, 900);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      Future<void> settleResponse() async {
        // The mock HTTP stream can deliver events outside the test clock.
        await t.pump();
        for (
          var i = 0;
          i < 30 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          i++
        ) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(find.byType(LinearProgressIndicator), findsNothing);
        await t.pumpAndSettle();
      }

      await t.pumpWidget(
        MaterialApp(
          theme: readerTheme,
          home: FeedPage(manager, downloader: client),
        ),
      );
      await t.enterText(find.byType(TextField), '$address?token=private');
      await t.tap(find.text('Preview feed'));
      await t.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.textContaining('without passwords'), findsOneWidget);
      await t.enterText(find.byType(TextField), address);
      await t.tap(find.text('Preview feed'));
      await settleResponse();
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Read online'), findsOneWidget);
      expect(manager.feeds, isEmpty);
      await t.tap(find.text('Save feed'));
      await t.pumpAndSettle();
      final reopened = Manager(root);
      expect(reopened.feeds, {address: 'Little Lantern'});
      reopened.dispose();
      expect(manager.settings.readAsStringSync(), isNot(contains('private')));
      await t.tap(find.text('Refresh'));
      await settleResponse();
      expect(requests, [Uri.parse(address), Uri.parse(address)]);
      await t.tap(find.byTooltip('Remove saved feed'));
      await t.pumpAndSettle();
      expect(manager.feeds, isEmpty);
      expect(manager.settings.readAsStringSync(), isNot(contains(address)));
      t.view.physicalSize = const Size(320, 640);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );

  test('A scan keeps downloads completed after discovery started', () async {
    final scan = manager.scan();
    final folder = root.createTempSync('downloads-');
    manager.watchDownloads(folder.path);
    final file = File.fromUri(folder.uri.resolve('New.txt'))
      ..writeAsStringSync('New');
    manager.registerDownload(file);
    await scan;
    expect(manager.files.single.path, file.path);
    await manager.scan();
    expect(manager.files.single.path, file.path);
  });

  test(
    'Server downloads appear once in Files and preserve existing books',
    () async {
      final folder = root.createTempSync('downloads-');
      manager.watchDownloads(folder.path);
      final data = [65, 66, 67];
      final file = await downloadServerFile(
        folder,
        'Story.txt',
        Stream.value(data),
      );
      manager.registerDownload(file);
      manager.registerDownload(file);
      expect(manager.files.single.path, file.path);
      expect(manager.downloadPath, folder.path);
      expect(manager.roots.single, folder.path);
      await expectLater(
        downloadServerFile(folder, 'Story.txt', Stream.value([99])),
        throwsFormatException,
      );
      await expectLater(
        downloadServerFile(folder, '../Story.txt', Stream.value(data)),
        throwsFormatException,
      );
      expect(file.readAsBytesSync(), data);
      await expectLater(
        downloadServerFile(folder, 'empty.pdf', const Stream.empty()),
        throwsFormatException,
      );
      expect(folder.listSync(), hasLength(1));
      await manager.scan();
      expect(manager.files.single.path, file.path);
    },
  );
}
