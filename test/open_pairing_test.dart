import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/main.dart' show Library;
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/wifi_page.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Shelf pc;
  late Manager manager;
  late ShelfHost host;
  late WifiIdentity serverId;
  late ReaderLink phone, tablet;
  ShelfHost makeHost() =>
      ShelfHost(pc, manager, identity: serverId, port: 0, network: false);
  ReaderLink makeReader() => ReaderLink(
    Shelf(root.createTempSync('reader-')),
    identity: WifiIdentity.temporary(),
    network: false,
    overrides: _Local(),
  );
  String address() => '127.0.0.1:${host.boundPort}';

  setUp(() async {
    root = Directory.systemTemp.createTempSync('mana-open-');
    pc = Shelf(root.createTempSync('library-'));
    manager = Manager(pc.root);
    serverId = WifiIdentity.temporary();
    host = makeHost();
    phone = makeReader();
    tablet = makeReader();
    await host.start();
  });
  tearDown(() async {
    phone.dispose();
    tablet.dispose();
    host.dispose();
    manager.dispose();
    await root.delete(recursive: true);
  });
  testWidgets('unpaired phone can open Mana Server from its local library', (
    t,
  ) async {
    phone.shelf.books.add(
      Book(root.createTempSync('book-'), {
        'series': 'Local',
        'issue': 'Vol. 1',
        'name': 'Local.cbz',
        'added': 1,
        'count': 5,
      }),
    );
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 730);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      WifiScope(
        node: phone,
        child: MaterialApp(home: Library(phone.shelf)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(TextButton, 'Mana Server'));
    await t.pumpAndSettle();
    expect(find.text('Find Mana Server'), findsOneWidget);
    expect(find.text('Receive a one-time transfer'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  test(
    'open pairing survives restart with no readers and honors pause',
    () async {
      expect(host.openPairing, isFalse);
      expect(host.active, isFalse);
      await host.setOpenPairing(true);
      host.dispose();
      host = makeHost();
      await host.start();
      expect(host.active && host.enabled && host.openPairing, isTrue);
      expect(host.pairing, isFalse);
      await host.enable(false);
      expect(host.active, isFalse);
      await host.enable(true);
      await phone.pair(address(), deviceName: 'Phone');
      expect(phone.pc, serverId.pin, reason: phone.status);
      await host.forget(phone.identity!.pin);
      expect(host.active, isTrue);
      await host.setOpenPairing(false);
      expect(host.active, isFalse);
      expect(host.enabled, isFalse);
    },
  );
  test(
    'two readers join without a code and receive public books only',
    () async {
      final watched = root.createTempSync('watched-');
      final private = root.createTempSync('private-');
      File(p.join(watched.path, 'Shared.txt')).writeAsStringSync('Public');
      final hidden = File(p.join(watched.path, 'Hidden.txt'))
        ..writeAsStringSync('Private');
      File(p.join(private.path, 'Secret.txt')).writeAsStringSync('Private');
      manager.roots.addAll([watched.path, private.path]);
      manager.setPrivacy([private.path], private: true, folder: true);
      manager.setPrivacy([hidden.path], private: true);
      await host.setOpenPairing(true);
      var comparisonShown = false;
      for (final reader in [phone, tablet]) {
        reader.addListener(() => comparisonShown |= reader.pairingCode != null);
      }
      await Future.wait([
        phone.pair(address(), deviceName: 'Phone'),
        tablet.pair(address(), deviceName: 'Tablet'),
      ]);
      expect(host.pending, isNull);
      expect(comparisonShown, isFalse);
      expect(host.devices, hasLength(2));
      for (final reader in [phone, tablet]) {
        expect(reader.pc, serverId.pin, reason: reader.status);
        expect(reader.catalog.map((b) => b.name), ['Shared.txt']);
        final id = reader.identity!.pin;
        expect(host.devices[id]['library'], isTrue);
        expect(host.devices[id]['folders'], [watched.path]);
        expect(host.sendsPrivate(id), isFalse);
      }
      final id = phone.identity!.pin;
      host.share(id, false, []);
      await phone.forget();
      await phone.pair(address(), deviceName: 'New name');
      expect(host.devices[id]['name'], 'Phone');
      expect(phone.catalog, isEmpty);
      expect(host.devices[id]['library'], isFalse);
      await host.setOpenPairing(false);
      expect(host.devices, hasLength(2));
      await tablet.sync(manual: true);
      expect(tablet.status, contains('Up to date'));
      final other = makeReader();
      addTearDown(other.dispose);
      await other.pair(address());
      expect(other.pc, isNull);
      expect(host.pending, isNull);
      expect(host.devices, hasLength(2));
    },
  );

  testWidgets('Open pairing requires owner consent and can be turned off', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 720);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: WifiPage(host)));
    await t.tap(find.text('Open pairing'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(host.openPairing, isFalse);
    await t.tap(find.text('Open pairing'));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      await t.tap(find.text('Turn on'));
      await Future<void>.delayed(const Duration(milliseconds: 70));
    });
    await t.pumpAndSettle();
    expect(host.openPairing, isTrue);
    expect(find.text('Pair a reader'), findsNothing);
    expect(t.takeException(), isNull);
    await t.tap(find.text('Open pairing'));
    await t.pumpAndSettle();
    expect(host.openPairing, isFalse);
    expect(find.text('Pair a reader'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
