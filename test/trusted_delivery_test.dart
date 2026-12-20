import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/wifi_page.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/private_access.dart';
import 'package:mana_reader/reader.dart';
import 'package:mana_reader/series_layout.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;

import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Trusted delivery', () {
    late Directory root;
    late Shelf pc, tablet;
    late Manager manager;
    late ShelfHost host;
    late ReaderLink link;
    late String peer;
    late File source;
    late Digest original;
    Future<void> sync() => link.sync(manual: true);
    Future<void> pins() async {
      await PrivateAccess(pc.root).create('314159');
      await PrivateAccess(tablet.root).create('271828');
    }

    setUp(() async {
      source = mangaSource();
      original = await sha256.bind(source.openRead()).first;
      root = await Directory.systemTemp.createTemp('paired-delivery-');
      pc = Shelf(await root.createTemp('pc-'));
      tablet = Shelf(await root.createTemp('reader-'));
      manager = Manager(pc.root);
      manager.roots.add(source.parent.path);
      manager.registerDownload(source);
      host = ShelfHost(
        pc,
        manager,
        network: false,
        port: 0,
        identity: WifiIdentity.temporary(),
      );
      link = ReaderLink(
        tablet,
        network: false,
        identity: WifiIdentity.temporary(),
        overrides: _Local(),
      );
      peer = link.identity!.pin;
      await host.start();
      await link.start();
      await host.allowPairing();
      final pair = link.pair('127.0.0.1:${host.boundPort}');
      for (var i = 0; i < 250 && host.pending == null && link.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      host.approve(
        host.pending!,
        library: false,
        folders: [source.parent.path],
      );
      await pair;
      await link.confirmPair();
      link.option('automatic', false);
      expect(
        link.catalog.any((item) => item.name == p.basename(source.path)),
        isTrue,
        reason: link.status,
      );
    });
    tearDown(() async {
      link.dispose();
      host.dispose();
      manager.dispose();
      await root.delete(recursive: true);
      expect(await sha256.bind(source.openRead()).first, original);
    });
    test(
      'remember trusted private delivery after both apps restart and keep another peer out',
      () async {
        manager.setPrivacy([source.path], private: true);
        host.share(peer, false, []);
        await pins();
        host.setPrivateDelivery(peer, true);
        link.allowPrivate(true);
        final pcIdentity = host.identity;
        final readerIdentity = link.identity;
        host.dispose();
        link.dispose();
        host = ShelfHost(
          pc,
          manager,
          network: false,
          port: 0,
          identity: pcIdentity,
        );
        link = ReaderLink(
          tablet,
          network: false,
          identity: readerIdentity,
          overrides: _Local(),
        );
        await host.start();
        await link.start();
        expect(host.sendsPrivate(peer), isTrue);
        expect(link.receivePrivate, isTrue);
        await link.tryAddress('127.0.0.1:${host.boundPort}');
        expect(tablet.privateEntryIds(), {
          original.toString(),
        }, reason: link.status);
        expect(tablet.books, isEmpty);
        final second = Shelf(await root.createTemp('second-'));
        final other = ReaderLink(
          second,
          network: false,
          identity: WifiIdentity.temporary(),
          overrides: _Local(),
        );
        try {
          await PrivateAccess(second.root).create('456789');
          await other.start();
          await host.allowPairing();
          final pair = other.pair('127.0.0.1:${host.boundPort}');
          for (var i = 0; i < 250 && host.pending == null && other.busy; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          host.approve(
            host.pending!,
            library: true,
            folders: [source.parent.path],
          );
          await pair;
          await other.confirmPair();
          other.option('automatic', false);
          other.allowPrivate(true);
          await other.sync(manual: true);
          expect(other.status, contains('Allow private delivery'));
          expect(other.catalog, isNotEmpty);
          expect(
            other.catalog.any((b) => b.name == p.basename(source.path)),
            isFalse,
          );
          await sync();
          expect(link.activity.first.warning, isFalse, reason: link.status);
          expect(link.catalog, isEmpty);
          expect(second.privateEntryIds(), isEmpty);
          expect(host.sendsPrivate(peer), isTrue);
        } finally {
          other.dispose();
        }
      },
    );

    test('damaged PC layouts do not block public downloads', () async {
      final name = p.basename(source.path);
      final item = link.catalog.firstWhere((b) => b.name == name);
      SeriesLayouts(pc.root).file.writeAsStringSync('{');
      link.option('syncLayouts', true);
      await link.downloadBooks([item]);
      expect(tablet.books.single.name, name, reason: link.status);
      expect(link.status, contains('series layouts'));
      expect(link.activity.first.warning, isTrue);
    });

    test(
      'pausing private delivery mid-stream and reconnecting never publishes partial files',
      () async {
        manager.setPrivacy([source.path], private: true);
        host.share(peer, false, []);
        await pins();
        host.setPrivateDelivery(peer, true);
        link.allowPrivate(true);
        var interrupted = false;
        void pause() {
          if (!interrupted && link.status.startsWith('Receiving book')) {
            interrupted = true;
            link.allowPrivate(false);
          }
        }

        link.addListener(pause);
        await sync();
        link.removeListener(pause);
        expect(interrupted, isTrue, reason: link.status);
        expect(tablet.books, isEmpty);
        expect(tablet.privateEntryIds(), isEmpty);
        expect(link.receivePrivate, isFalse);
        expect(link.catalog, isEmpty);
        final partial = File(
          p.join(
            tablet.privateRoot.path,
            '.wifi-incoming',
            original.toString(),
          ),
        );
        expect(partial.lengthSync(), greaterThan(0));
        host.setPrivateDelivery(peer, false);
        link.allowPrivate(true);
        await sync();
        expect(tablet.privateEntryIds(), isEmpty);
        host.setPrivateDelivery(peer, true);
        await sync();
        expect(tablet.books, isEmpty);
        expect(tablet.privateEntryIds(), {
          original.toString(),
        }, reason: link.status);
        expect(partial.existsSync(), isFalse);
        await host.forget(peer);
        await sync();
        expect(host.sendsPrivate(peer), isFalse);
        expect(link.activity.first.warning, isTrue);
      },
    );

    test(
      'PINs and per-reader consent, storage, private routing, no public title or redelivery',
      () async {
        final name = p.basename(source.path);
        manager.setPrivacy([source.path], private: true);
        host.share(peer, false, []);
        expect(
          () => host.setPrivateDelivery(peer, true),
          throwsFormatException,
        );
        expect(() => link.allowPrivate(true), throwsFormatException);
        await pins();
        link.allowPrivate(true);
        await sync();
        expect(link.status, contains('Allow private delivery'));
        expect(tablet.privateEntryIds(), isEmpty);
        link.allowPrivate(false);
        host.setPrivateDelivery(peer, true);
        await sync();
        expect(link.catalog, isEmpty);
        expect(tablet.privateEntryIds(), isEmpty);
        link.allowPrivate(true);
        link.option('limit', 1);
        await sync();
        expect(link.status, contains('Storage limit'));
        link.option('limit', 4 << 30);
        final messages = <String>[];
        link.addListener(() => messages.add(link.status));
        await sync();
        expect(tablet.books, isEmpty);
        expect(tablet.privateEntryIds(), {
          original.toString(),
        }, reason: link.status);
        expect(link.used, source.lengthSync());
        expect(link.downloadedCopies, isEmpty);
        expect(link.catalog, isEmpty);
        expect(messages.join(' '), isNot(contains(name)));
        expect(jsonEncode(link.settings), isNot(contains(name)));
        expect(jsonEncode(host.settings), isNot(contains(name)));
        final hidden = tablet.loadPrivateLibrary();
        expect(hidden.books.single.name, name);
        await hidden.remove(hidden.books.single);
        await sync();
        expect(tablet.loadPrivateLibrary().books, isEmpty);
        expect(link.used, 0);
        host.setPrivateDelivery(peer, false);
        await sync();
        expect(link.activity.first.warning, isTrue);
        expect(link.status, contains('Allow private delivery'));
      },
    );
    test(
      'newly private folder moves exact copies and keeps their position, even at quota',
      () async {
        final local = await tablet.add(
          p.basename(source.path),
          source.openRead(),
        );
        local!.data.addAll({'index': 2, 'stars': 4});
        local.save();
        await pins();
        host.setPrivateDelivery(peer, true);
        link.allowPrivate(true);
        link.option('limit', 1);
        manager.setPrivacy([source.parent.path], private: true, folder: true);
        await sync();
        expect(link.catalog, isEmpty);
        expect(tablet.books, isEmpty, reason: link.status);
        final privateBook = tablet.loadPrivateLibrary().books.single;
        expect(privateBook.index, 2);
        expect(privateBook.stars, 4);
        expect(link.used, 0);
        expect(link.activity.join(' '), isNot(contains(local.series)));
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'sync series choices both ways, handle conflicts, keep overrides, reclaim only safe copies',
      () async {
        final name = p.basename(source.path);
        final item = link.catalog.firstWhere((b) => b.name == name);
        final label = keyFor(item.series);
        final pcSettings = SeriesLayouts(pc.root);
        final defaults = {
          'mode': 'Scroll',
          'rtl': true,
          'trim': true,
          'width': false,
        };
        pcSettings.set(label, defaults);
        await link.downloadBooks([item]);
        final book = tablet.books.single;
        expect(SeriesLayouts(tablet.root).get(label), isNull);
        link.option('syncLayouts', true);
        await sync();
        expect(
          SeriesLayouts(tablet.root).get(label),
          defaults,
          reason: link.status,
        );
        final view = ReadingOptions(book)..load();
        expect(view.mode, 'Scroll');
        view.mode = 'Two pages';
        view.volume = true;
        view.save(applySeries: true, rtl: false);
        await sync();
        expect(
          SeriesLayouts(pc.root).get(label)!['mode'],
          'Two pages',
          reason: link.status,
        );
        expect(SeriesLayouts(pc.root).defaults.containsKey('volume'), isFalse);
        final next = {...defaults, 'mode': 'Auto'};
        SeriesLayouts(pc.root).set(label, next);
        view.mode = 'One page';
        view.save(applySeries: true, rtl: true);
        view.mode = 'Scroll';
        view.save(applySeries: false, rtl: false);
        await sync();
        expect(link.layoutConflicts.length, 1, reason: link.status);
        link.chooseLayout(link.layoutConflicts.keys.single, true);
        for (var i = 0; i < 250 && link.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(link.layoutConflicts, isEmpty);
        expect(SeriesLayouts(tablet.root).get(label), next);
        expect((ReadingOptions(book)..load()).mode, 'Scroll');
        book.data['index'] = 1;
        book.save();
        expect(await link.freeCopies([book]), 0);
        expect(tablet.books, [book]);
        await sync();
        expect(link.removableCopies, contains(book), reason: link.status);
        expect(await link.freeCopies([book]), 1);
        expect(tablet.books, isEmpty);
        expect(link.used, 0);
        await sync();
        expect(tablet.books, isEmpty);
        await link.downloadBooks([item]);
        expect(tablet.books.single.index, 1);
        expect(link.activity, isNotEmpty);
        final reopened = ReaderLink(
          tablet,
          network: false,
          identity: link.identity,
          overrides: _Local(),
        )..restore();
        expect(reopened.activity, link.activity);
        expect(reopened.syncLayouts, isTrue);
        reopened.clearActivity();
        expect(reopened.activity, isEmpty);
        reopened.dispose();
      },
    );
  }, skip: skipWithoutManga);

  testWidgets(
    'sync settings fit a narrow reader and keep private delivery opt-in',
    (t) async {
      final root = Directory.systemTemp.createTempSync('mana-wifi-ui-');
      final link = ReaderLink(Shelf(root), network: false);
      link.settings.addAll({
        'pc': 'a' * 64,
        'address': '127.0.0.1:49736',
        'automatic': false,
      });
      link.record('Check storage', warning: true);
      addTearDown(() {
        link.dispose();
        root.deleteSync(recursive: true);
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(350, 710);
      await t.pumpWidget(MaterialApp(home: WifiPage(link, settings: true)));
      await t.pumpAndSettle();
      Future<void> tap(String text) async {
        await t.ensureVisible(find.text(text).last);
        await t.pumpAndSettle();
        await t.tap(find.text(text).last);
        await t.pumpAndSettle();
      }

      await tap('Sync series layouts');
      expect(link.syncLayouts, isTrue);
      await tap('Private delivery');
      expect(find.text('Allow private delivery?'), findsOneWidget);
      await tap('Cancel');
      expect(link.receivePrivate, isFalse);
      await tap('Download settings');
      expect(find.text('Manage downloads'), findsOneWidget);
      await tap('Download settings');
      await tap('Sync history');
      expect(find.text('Clear history'), findsOneWidget);
      await tap('Clear history');
      expect(link.activity, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
