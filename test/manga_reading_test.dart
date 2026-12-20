import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;

import 'manga_corpus.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'no standalone comics ship at the root of the assets directory',
    () async {
      final assets = await AssetManifest.loadFromAssetBundle(rootBundle);
      expect(
        assets.listAssets().where(
          (path) =>
              p.posix.dirname(path) == 'assets' &&
              p.posix.extension(path).toLowerCase() == '.cbz',
        ),
        isEmpty,
      );
    },
  );

  test(
    'a local manga transfers once, opens offline and resumes on both devices',
    () async {
      final source = mangaSource();
      final digest = await sha256.bind(source.openRead()).first;
      final root = await Directory.systemTemp.createTemp('mana-local-manga-');
      final pc = Shelf(await root.createTemp('pc-'));
      final tablet = Shelf(await root.createTemp('reader-'));
      final manager = Manager(pc.root);
      final host = ShelfHost(
        pc,
        manager,
        network: false,
        port: 0,
        identity: WifiIdentity.temporary(),
      );
      final link = ReaderLink(
        tablet,
        network: false,
        identity: WifiIdentity.temporary(),
        overrides: _LocalHttp(),
      );
      try {
        final book = (await pc.add(
          p.basename(source.path),
          source.openRead(),
        ))!;
        expect(book.count, greaterThan(1));
        await host.start();
        await link.start();
        await host.allowPairing();
        final pair = link.pair('127.0.0.1:${host.boundPort}');
        for (var i = 0; i < 200 && host.pending == null && link.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(host.pending, isNotNull, reason: link.status);
        expect(host.pending!.code, link.pairingCode);
        host.approve(host.pending!, library: true, folders: []);
        await pair;
        await link.confirmPair();
        expect(link.catalog.single.name, book.name);
        link.option('automatic', false);
        link.option('all', true);
        await link.sync(manual: true);
        final copy = tablet.books.single;
        expect(copy.count, book.count);
        expect(await sha256.bind(File(copy.path).openRead()).first, digest);
        final page = await copy.page(1, 720);
        expect(page.width, greaterThan(0));
        expect(page.height, greaterThan(0));
        page.dispose();
        copy.data['index'] = 1;
        copy.data['opened'] = DateTime.now().millisecondsSinceEpoch;
        copy.save();
        await link.sync(manual: true);
        expect(book.index, 1);
        expect(tablet.books, hasLength(1));
        await host.enable(false);
        final reopened = Shelf(tablet.root)..load();
        expect(reopened.books.single.index, 1);
        final offline = await reopened.books.single.page(0, 512);
        expect(offline.width, greaterThan(0));
        offline.dispose();
        expect(await sha256.bind(source.openRead()).first, digest);
      } finally {
        link.dispose();
        host.dispose();
        manager.dispose();
        await tablet.retrySharingViolation(() => root.delete(recursive: true));
      }
    },
    skip: skipWithoutManga,
  );
}
