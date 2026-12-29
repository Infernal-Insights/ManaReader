import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/wifi_page.dart';
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

Future<void> until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Condition timed out');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Shelf pc, tablet;
  late Manager manager;
  late WifiIdentity a, b;
  late ShelfHost host;
  late ReaderLink link;
  late Book first;
  final one = utf8.encode('The first tale. ' * 1800);
  final two = utf8.encode('The second tale. ' * 1800);
  ShelfHost makeHost() =>
      ShelfHost(pc, manager, network: false, port: 0, identity: a);
  ReaderLink makeReader() =>
      ReaderLink(tablet, network: false, identity: b, overrides: _Local());
  String endpoint() => '127.0.0.1:${host.boundPort}';
  Future<void> connect({
    bool library = true,
    List<String> folders = const [],
  }) async {
    await host.allowPairing();
    expect(host.active, true, reason: host.status);
    final future = link.pair(endpoint());
    await until(() => host.pending != null || !link.busy);
    expect(host.pending, isNotNull, reason: link.status);
    expect(host.pending!.code, link.pairingCode);
    host.approve(host.pending!, library: library, folders: folders);
    await future;
    expect(link.approved, isTrue, reason: link.status);
    expect(link.pc, isNull);
    await link.confirmPair();
    expect(link.pc, a.pin);
    expect(link.status, contains('Up to date'), reason: link.status);
  }

  setUpAll(() {
    a = WifiIdentity.temporary();
    b = WifiIdentity.temporary();
  });
  setUp(() async {
    root = Directory.systemTemp.createTempSync('mana-wifi-');
    pc = Shelf(root.createTempSync('pc-'));
    tablet = Shelf(root.createTempSync('reader-'));
    manager = Manager(pc.root);
    first = (await pc.add(
      'Rain Vol 1.txt',
      Stream.value(one),
      override: (series: 'Rain', issue: 'Vol. 1'),
    ))!;
    await pc.add(
      'Rain Vol 2.txt',
      Stream.value(two),
      override: (series: 'Rain', issue: 'Vol. 2'),
    );
    host = makeHost();
    link = makeReader();
    await host.start();
    await link.start();
  });
  tearDown(() async {
    host.dispose();
    link.dispose();
    manager.dispose();
    await root.delete(recursive: true);
  });

  test(
    'only paired readers can browse, forgetting revokes the reader',
    () async {
      expect(host.active, false);
      await connect();
      expect(link.catalog, hasLength(2));
      expect(tablet.books, isEmpty);
      final anonymous = _Local().createHttpClient(SecurityContext())
        ..badCertificateCallback = ((_, _, _) => true);
      final response = await (await anonymous.getUrl(
        localAddress(endpoint()).replace(path: '/books'),
      )).close();
      expect(response.statusCode, 403);
      await response.drain<void>();
      anonymous.close(force: true);
      final other = ReaderLink(
        tablet,
        network: false,
        identity: WifiIdentity.temporary(),
        overrides: _Local(),
      );
      await other.start();
      await other.sync();
      expect(other.catalog, isEmpty);
      other.dispose();
      await host.forget(b.pin);
      expect(host.active, false);
      await host.allowPairing();
      link.found[endpoint()] = host.label;
      await link.sync();
      expect(link.status, isNot(contains('Up to date')));
      expect(
        File(p.join(pc.root.path, '.wifi-sync.json')).readAsStringSync(),
        isNot(contains('PRIVATE KEY')),
      );
    },
  );

  test(
    'auto reconnect after restart and port change, sync in both directions, preserve conflicts',
    () async {
      await connect();
      link.follow(link.catalog.first);
      await link.sync();
      expect(tablet.books, hasLength(2), reason: link.status);
      final read = tablet.books.firstWhere((b) => b.issue == 'Vol. 1');
      read.data.addAll({'index': 1, 'opened': 300, 'stars': 3});
      read.save();
      link.dispose();
      host.dispose();
      host = makeHost();
      await host.start();
      expect(host.active, true, reason: host.status);
      link = makeReader();
      await link.start();
      link.found[endpoint()] = host.label;
      await until(() => !link.busy && link.status.isNotEmpty);
      expect(first.index, 1, reason: link.status);
      expect(first.stars, 3);
      expect(link.endpoint, endpoint());
      first.data.addAll({'index': 2, 'opened': 400});
      first.save();
      await link.sync();
      expect(read.index, 2);
      first.data['index'] = 3;
      read.data['index'] = 4;
      await link.sync();
      expect(read.index, 4);
      expect(first.index, 3);
      expect(link.conflicts, hasLength(1));
      link.resolve(link.catalog.firstWhere((b) => b.issue == 'Vol. 1'), true);
      await until(() => !link.busy);
      expect(read.index, 3);
      expect(link.conflicts, isEmpty);
      expect(tablet.books, hasLength(2));
    },
  );

  test(
    'resumes the remaining bytes, enforces cap, syncs finished status before cleanup and follows next volume',
    () async {
      await connect();
      final title = link.catalog.firstWhere((e) => e.issue == 'Vol. 1');
      link.option('limit', 100);
      link.download(title);
      await until(() => !link.busy);
      expect(link.status, contains('Storage'), reason: link.status);
      expect(tablet.books, isEmpty);
      final path = File(
        p.join(tablet.root.path, '.wifi-incoming', p.basename(first.dir.path)),
      );
      await path.create(recursive: true);
      await path.writeAsBytes(one.take(8192).toList());
      link.option('limit', 4 << 30);
      await link.sync();
      expect(tablet.books, hasLength(1), reason: link.status);
      expect(File(tablet.books.single.path).readAsBytesSync(), one);
      expect(path.existsSync(), false);
      tablet.books.single.data['done'] = true;
      link.option('next', true);
      link.option('remove', true);
      await link.sync();
      expect(first.done, true, reason: link.status);
      expect(pc.books, hasLength(2));
      expect(tablet.books.single.issue, 'Vol. 2');
      await link.sync();
      expect(tablet.books, hasLength(1));
    },
  );

  test(
    'shares selected watched folder only and applies privacy changes',
    () async {
      final watched = root.createTempSync('watched-');
      final file = File(p.join(watched.path, 'Book.txt'))
        ..writeAsBytesSync(one);
      final hidden = File(p.join(watched.path, 'Private.txt'))
        ..writeAsBytesSync(two);
      manager.roots.add(watched.path);
      manager.setPrivacy([hidden.path], private: true);
      await connect(library: false, folders: [watched.path]);
      expect(link.catalog.single.name, 'Book.txt');
      link.option('all', true);
      await link.sync();
      expect(tablet.books.single.name, 'Book.txt');
      manager.setPrivacy([file.path], private: true);
      await link.sync();
      expect(link.catalog, isEmpty);
      expect(file.existsSync(), true);
    },
  );

  test(
    'existing imports are neither duplicated nor deleted by automatic cleanup',
    () async {
      final previous = (await tablet.add(
        'Originally imported.txt',
        Stream.value(one),
      ))!;
      previous.data['done'] = true;
      await connect();
      expect(
        first.done,
        true,
        reason: 'Recognise the existing edition automatically.',
      );
      expect(tablet.books.single, previous);
      link.option('all', true);
      link.option('remove', true);
      await link.sync();
      await link.sync();
      expect(tablet.books, hasLength(2));
      expect(tablet.books, contains(previous));
      expect(link.used, two.length);
      await link.forget();
      expect(link.pc, isNull);
      expect(tablet.books, hasLength(2));
    },
  );

  test('untrusted PC at the last address gets no sync data', () async {
    await connect();
    final original = link.endpoint;
    host.dispose();
    host = ShelfHost(
      pc,
      manager,
      network: false,
      port: 0,
      identity: WifiIdentity.temporary(),
    );
    await host.allowPairing();
    await link.tryAddress(endpoint());
    expect(link.pc, a.pin);
    expect(link.endpoint, original);
    expect(host.pending, isNull);
    expect(host.seen, isEmpty);
    expect(link.status, contains('unavailable'));
  });

  test('corrupt partial cannot be added and a clean retry works', () async {
    await connect();
    final title = link.catalog.firstWhere((b) => b.issue == 'Vol. 1');
    final part = File(
      p.join(tablet.root.path, '.wifi-incoming', p.basename(first.dir.path)),
    );
    await part.create(recursive: true);
    await part.writeAsBytes(List.filled(8000, 42));
    link.download(title);
    await until(() => !link.busy);
    expect(tablet.books, isEmpty);
    expect(link.queued(title), isTrue);
    expect(part.existsSync(), false);
    await link.sync();
    expect(tablet.books.single.issue, 'Vol. 1');
  });

  test(
    'pause prevents automatic downloads and deleted titles stay removed',
    () async {
      await connect();
      link.option('automatic', false);
      link.option('all', true);
      await link.sync();
      expect(tablet.books, isEmpty);
      await link.sync(manual: true);
      expect(tablet.books, hasLength(2));
      await tablet.remove(tablet.books.first);
      await link.sync(manual: true);
      expect(tablet.books, hasLength(1));
      expect(pc.books, hasLength(2));
    },
  );

  test('reject public endpoints and path or authority injection', () {
    for (final input in [
      '8.8.8.8',
      'public.test',
      'localhost',
      '127.0.0.1:0',
      '192.168.1.21:1234/test',
      '192.168.1.1@evil',
    ]) {
      expect(() => localAddress(input), throwsFormatException);
    }
  });

  testWidgets('shows pairing and fallback on a narrow screen', (tester) async {
    tester.view.physicalSize = const Size(340, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: WifiPage(link)));
    expect(find.text('Find Mana Server'), findsOneWidget);
    await tester.tap(find.text('Enter server address manually'));
    await tester.pumpAndSettle();
    expect(find.text('Connect to server'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(
      MaterialApp(home: WifiPage(host, key: const ValueKey(1))),
    );
    expect(find.text('Pair a reader'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
