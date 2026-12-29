import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/main.dart' show Library;
import 'package:mana_reader/wifi_page.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/pc_library.dart';
import 'package:mana_reader/send_dialog.dart';
import 'package:mana_reader/transfer.dart' show Receiver, readerPort;
import 'package:mana_reader/wifi_sync.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

class _OfflineLink extends ReaderLink {
  _OfflineLink(super.shelf) : super(network: false);
  @override
  Future<void> sync({bool manual = false, bool browseOnly = false}) async {}
}

final _serverLogo = find.byWidgetPredicate(
  (widget) => widget is BrandMark && widget.asset == 'manaserver',
);

// The widget test exercises the real selection and on-disk queue without opening a LAN socket.
class _UiHost extends ShelfHost {
  _UiHost(super.shelf, super.manager) : super(network: false);
  @override
  bool get active => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Local IP-only addresses, full HTTPS paste, and explicit legacy ports',
    () {
      for (final s in [
        '192.168.0.12',
        'https://192.168.0.12/',
        ' 192.168.0.12 ',
      ]) {
        expect(localAddress(s), Uri.parse('https://192.168.0.12:$shelfPort'));
        expect(
          transferTarget(s),
          Uri.parse('https://192.168.0.12:$readerPort'),
        );
      }
      expect(transferTarget('https://10.0.0.9:18181')?.port, 18181);
      expect(localAddress('10.0.0.9:18181').port, 18181);
      for (final s in [
        'https://8.8.8.8',
        'https://10.0.0.2/path',
        '192.168.0.1:0',
        '192.168.0.1@bad',
        'http://10.0.0.2',
        '192.168.0.1:65536',
      ]) {
        expect(() => localAddress(s), throwsFormatException);
        expect(transferTarget(s), isNull);
      }
    },
  );
  test('Encrypted receiver keeps its port across restarts', () async {
    final tmp = Directory.systemTemp.createTempSync('reader-port-');
    try {
      final defaults = Receiver(Shelf(tmp), (_) {}, secure: true);
      expect(defaults.securePort, readerPort);
      expect(transferTarget('127.0.0.1')?.port, defaults.securePort);
      // Windows CI can reserve the default port. Bind a free port, then
      // verify that a second receiver can reuse that exact same endpoint.
      var port = 0;
      for (var i = 0; i < 2; i++) {
        final receiver = Receiver(
          Shelf(tmp),
          (_) {},
          secure: true,
          securePort: port,
        );
        try {
          final uri = Uri.parse(
            await receiver.start(InternetAddress.loopbackIPv4),
          );
          if (i == 0) port = uri.port;
          expect(port, greaterThan(0));
          expect(uri.port, port);
          expect(transferTarget(uri.toString()), uri);
        } finally {
          await receiver.server?.close(force: true);
        }
      }
    } finally {
      await tmp.delete(recursive: true);
    }
  });
  test(
    'Paired downloads use real folder, survive a failed attempt, honor privacy and acknowledge exactly once',
    () async {
      final source = mangaSource();
      final corpus = const String.fromEnvironment('MANA_TEST_ROOT').isEmpty
          ? source.parent.path
          : const String.fromEnvironment('MANA_TEST_ROOT');
      expect(p.isWithin(corpus, source.path), isTrue);
      final original = await sha256.bind(source.openRead()).first;
      final root = await Directory.systemTemp.createTemp('mana-browse-');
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
        overrides: _Local(),
      );
      final reader = link.identity!.pin;
      try {
        manager.roots.add(corpus);
        manager.registerDownload(source);
        final file = manager.files.single;
        await host.start();
        await link.start();
        await host.allowPairing();
        final pair = link.pair('https://127.0.0.1:${host.boundPort}/');
        for (var i = 0; i < 250 && host.pending == null && link.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(host.pending, isNotNull, reason: link.status);
        host.approve(host.pending!, library: false, folders: [corpus]);
        await pair;
        await link.confirmPair();
        link.option('automatic', false);
        expect(link.catalog, isNotEmpty, reason: link.status);
        // ignore: avoid_print
        print(
          'Shared titles: ${link.catalog.length}, skipped: ${link.skipped}',
        );
        expect(link.skipped, 0);
        expect(tablet.books, isEmpty);
        final choice = link.catalog.singleWhere((e) => e.name == file.filename);
        expect(link.queued(choice), isFalse);
        host.share(reader, false, []);
        host.queueBooks(reader, [file]);
        expect(host.pendingCount(reader), 1);
        await link.sync(manual: true, browseOnly: true);
        expect(link.catalog.single.ticket, isNotNull);
        expect(tablet.books, isEmpty);
        link.option('limit', 1);
        await link.sync(manual: true);
        expect(link.status, contains('Storage limit'));
        expect(host.pendingCount(reader), 1);
        expect(tablet.books, isEmpty);
        manager.setPrivacy([source.path], private: true);
        expect(() => host.queueBooks(reader, [file]), throwsFormatException);
        await link.sync(manual: true);
        expect(link.catalog, isEmpty);
        expect(tablet.books, isEmpty);
        expect(host.pendingCount(reader), 0);
        host.cancelDeliveries(reader);
        manager.setPrivacy([source.path], private: false);
        host.queueBooks(reader, [file]);
        link.option('limit', 4 << 30);
        var interrupted = false;
        void pause() {
          if (!interrupted && link.status.startsWith('Downloading ')) {
            interrupted = true;
            link.didChangeAppLifecycleState(AppLifecycleState.paused);
          }
        }

        link.addListener(pause);
        await link.sync(manual: true);
        link.removeListener(pause);
        expect(interrupted, isTrue);
        expect(host.pendingCount(reader), 1);
        expect(tablet.books, isEmpty);
        link.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await link.sync(manual: true);
        expect(tablet.books, hasLength(1), reason: link.status);
        expect(host.pendingCount(reader), 0, reason: link.status);
        expect(
          await sha256.bind(File(tablet.books.single.path).openRead()).first,
          original,
        );
        await link.sync(manual: true);
        expect(link.catalog, isEmpty, reason: link.status);
        host.queueBooks(reader, [file]);
        await link.sync(manual: true);
        expect(host.pendingCount(reader), 0, reason: link.status);
        expect(tablet.books, hasLength(1));
        host.share(reader, false, [corpus]);
        await link.sync(manual: true, browseOnly: true);
        expect(
          link.local(link.catalog.singleWhere((b) => b.id == choice.id)),
          isNotNull,
        );
        final second = link.catalog
            .where(
              (e) =>
                  e.id != choice.id &&
                  e.name.toLowerCase().endsWith('.cbz') &&
                  e.size < 15 << 20,
            )
            .firstOrNull;
        if (second != null) {
          await link.downloadBooks([second, second]);
          expect(link.local(second), isNotNull, reason: link.status);
          expect(tablet.books, hasLength(2), reason: link.status);
          final page = await link.local(second)!.page(0, 512);
          expect(page.width, greaterThan(0));
          page.dispose();
        }
        expect(await sha256.bind(source.openRead()).first, original);
      } finally {
        link.dispose();
        host.dispose();
        manager.dispose();
        await tablet.retrySharingViolation(() => root.delete(recursive: true));
      }
    },
    skip: skipWithoutManga,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'Paired phones and tablets open Mana Server from the branded button',
    (t) async {
      final root = Directory.systemTemp.createTempSync('reader-toolbar-');
      final shelf = Shelf(root);
      shelf.books.add(
        Book(root.createTempSync('local'), {
          'series': 'Local',
          'issue': 'Vol. 1',
          'name': 'Local.cbz',
          'added': 1,
          'count': 10,
        }),
      );
      final link = _OfflineLink(shelf);
      link.settings['pc'] = 'a' * 64;
      link.settings['automatic'] = false;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      try {
        for (final (width, scale) in [
          (320.0, 1.0),
          (390.0, 1.0),
          (500.0, 1.0),
          (620.0, 1.0),
          (820.0, 1.0),
          (1024.0, 1.0),
          (360.0, 1.5),
          (820.0, 1.5),
        ]) {
          t.view.physicalSize = Size(width, 800);
          await t.pumpWidget(
            WifiScope(
              node: link,
              child: MaterialApp(
                theme: readerTheme,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Library(shelf),
              ),
            ),
          );
          await t.pumpAndSettle();
          final button = find.widgetWithText(TextButton, 'Mana Server');
          expect(
            find.descendant(of: button, matching: _serverLogo),
            findsOneWidget,
          );
          expect(find.byTooltip('Receive over Wi-Fi'), findsNothing);
          expect(
            t.takeException(),
            isNull,
            reason: 'width $width, scale $scale',
          );
          await t.tap(button);
          await t.pumpAndSettle();
          expect(find.byType(PcLibrary), findsOneWidget);
          expect(find.widgetWithText(AppBar, 'Mana Server'), findsOneWidget);
          expect(
            find.descendant(of: find.byType(AppBar), matching: _serverLogo),
            findsOneWidget,
          );
          expect(
            t.takeException(),
            isNull,
            reason: 'width $width, scale $scale',
          );
          if (width == 390) {
            await t.tap(find.byTooltip('Wi-Fi sync settings'));
            await t.pumpAndSettle();
            final browse = find.widgetWithText(FilledButton, 'Mana Server');
            expect(
              find.descendant(of: browse, matching: _serverLogo),
              findsOneWidget,
            );
            await t.tap(browse);
            await t.pumpAndSettle();
            expect(find.byType(PcLibrary), findsOneWidget);
          }
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
        }
        await t.pumpWidget(const SizedBox());
      } finally {
        link.dispose();
        root.deleteSync(recursive: true);
      }
    },
  );

  testWidgets('Paired library shortcut and IP-only fallback on small screens', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('reader-entry-');
    final link = ReaderLink(Shelf(root), network: false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    try {
      await tester.pumpWidget(MaterialApp(home: WifiPage(link)));
      await tester.tap(find.text('Enter server address manually'));
      await tester.pumpAndSettle();
      expect(find.text('https://'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'https://192.168.1.25');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '192.168.1.25',
      );
      await tester.pumpWidget(const SizedBox());
      link.settings['pc'] = 'a' * 64;
      link.settings['address'] = '192.168.1.25:$shelfPort';
      link.settings['automatic'] = false;
      await tester.pumpWidget(
        WifiScope(
          node: link,
          child: MaterialApp(home: Library(link.shelf)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mana Server'), findsOneWidget);
      expect(_serverLogo, findsOneWidget);
      expect(find.text('Get Mana Server for Windows'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      link.dispose();
      root.deleteSync(recursive: true);
    }
  });
  testWidgets(
    'Mana Server sends a selected real file to a paired reader without a code',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('reader-send-ui-');
      final manager = Manager(root)..registerDownload(mangaSource());
      final host = _UiHost(Shelf(root), manager);
      final reader = 'b' * 64;
      host.settings['enabled'] = true;
      host.devices[reader] = {'library': false, 'folders': <String>[]};
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1330, 880);
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          WifiScope(
            node: host,
            child: MaterialApp(home: DesktopManager(manager, host.shelf)),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(Checkbox).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Send to device'));
        await tester.pumpAndSettle();
        expect(find.text('One-time transfer with a code'), findsOneWidget);
        await tester.tap(find.text('Mana Reader ${shortId(reader)}'));
        await tester.pumpAndSettle();
        expect(host.pendingCount(reader), 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        host.dispose();
        manager.dispose();
        root.deleteSync(recursive: true);
      }
    },
    skip: skipWithoutManga != false,
  );
  testWidgets(
    'Mana Server shows a long real title beside a bad row and supports search and multi-select',
    (tester) async {
      final source = mangaSource();
      final name = p.basename(source.path);
      final data = <String, dynamic>{
        'id': sha256.convert(source.path.codeUnits).toString(),
        'name': name,
        'series': p.basename(source.parent.path),
        'issue': source.path.padRight(138),
        'size': source.lengthSync(),
      };
      final parsed = RemoteCatalog.fromJson({
        'books': [
          data,
          {...data, 'id': null},
          data,
        ],
      });
      expect(parsed.skipped, 1);
      expect(parsed.books, hasLength(1));
      final root = Directory.systemTemp.createTempSync('reader-ui-');
      final link = ReaderLink(Shelf(root), network: false);
      try {
        link.settings['pc'] = data['id'];
        link.catalog.addAll(parsed.books);
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(home: PcLibrary(link, settings: () {})),
        );
        await tester.pumpAndSettle();
        expect(find.text('Download'), findsOneWidget);
        await tester.enterText(find.byType(TextField), name);
        await tester.pumpAndSettle();
        expect(find.text('Download'), findsOneWidget);
        await tester.tap(find.text('Select books'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byType(Checkbox));
        await tester.tap(find.byType(Checkbox));
        await tester.pumpAndSettle();
        expect(find.textContaining('Download 1'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        link.dispose();
        root.deleteSync(recursive: true);
      }
    },
    skip: skipWithoutManga != false,
  );
}
