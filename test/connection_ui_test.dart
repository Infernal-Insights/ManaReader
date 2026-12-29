import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/remote.dart';
import 'package:mana_reader/services.dart';

void main() {
  late Directory root;
  late Shelf shelf;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-ui-');
    shelf = Shelf(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  Manager createManager() {
    final manager = Manager(root);
    addTearDown(manager.dispose);
    return manager;
  }

  void resize(WidgetTester t, Size size) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
  }

  Future<void> tap(WidgetTester t, String text) async {
    if (find.text(text).hitTestable().evaluate().isEmpty) {
      await t.ensureVisible(find.text(text));
      await t.pumpAndSettle();
    }
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  testWidgets(
    'Reader explains ZIP comics and offers local receiving without external services',
    (t) async {
      await t.pumpWidget(ManaReader(shelf));
      expect(find.text('Connections'), findsNothing);
      expect(find.byTooltip('Connections'), findsNothing);
      await tap(t, 'Add books');
      expect(find.textContaining('ZIP and CBZ'), findsOneWidget);
      expect(
        find.widgetWithText(SimpleDialog, 'Receive over Wi-Fi'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Receive books from Mana Server'),
        findsOneWidget,
      );
      expect(find.text('Wi-Fi or server'), findsNothing);
      expect(find.text('Komga'), findsNothing);
      await tap(t, 'Cancel');
    },
  );

  testWidgets(
    'The compact Reader menu shows local tools and an installed Mana Server',
    (t) async {
      resize(t, const Size(360, 740));
      await t.pumpWidget(ManaReader(shelf));
      await t.tap(find.byTooltip('More tools'));
      await t.pumpAndSettle();
      expect(find.text('Library settings'), findsOneWidget);
      expect(find.text('Connections'), findsNothing);
      expect(
        find.text('Mana Server'),
        Platform.isWindows || Platform.isMacOS ? findsOneWidget : findsNothing,
      );
    },
  );

  testWidgets(
    'Desktop keeps one Mana Server manager when returning to Reader',
    (t) async {
      resize(t, const Size(1100, 760));
      await t.pumpWidget(ManaReader(shelf));
      expect(find.text('CBZ / ZIP'), findsOneWidget);
      expect(find.text('Connections'), findsNothing);
      await tap(t, 'Open Mana Server');
      final manager = t
          .widget<DesktopManager>(find.byType(DesktopManager))
          .manager;
      manager.roots.add(root.path);
      await tap(t, 'Connections');
      expect(find.text('Servers'), findsOneWidget);
      expect(find.text('Manga catalogs'), findsOneWidget);
      await tap(t, 'Watched folders');
      expect(find.text('Watch folders'), findsOneWidget);
      expect(find.textContaining('qBittorrent'), findsNothing);
      expect(find.text('AI cleanup'), findsNothing);
      await tap(t, 'Back to Mana Reader');
      expect(find.byType(Connections), findsNothing);
      expect(find.text('Start your library'), findsOneWidget);
      expect(find.text('Connections'), findsNothing);
      await tap(t, 'Open Mana Server');
      await tap(t, 'Connections');
      expect(
        t.widget<Connections>(find.byType(Connections)).manager,
        same(manager),
      );
      expect(find.textContaining('1 watched folder'), findsOneWidget);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  testWidgets('Compact layout keeps catalog search separate from importing', (
    t,
  ) async {
    resize(t, const Size(360, 740));
    await t.pumpWidget(
      MaterialApp(home: DesktopManager(createManager(), shelf)),
    );
    await t.tap(find.text('Connections'));
    await t.pumpAndSettle();
    expect(find.text('Komga'), findsOneWidget);
    expect(find.text('Manga catalogs'), findsOneWidget);
    await tap(t, 'AniList');
    expect(find.byType(TextField), findsOneWidget);
    await tap(t, 'Reading list');
    expect(find.text('Username'), findsOneWidget);
    await tap(t, 'View list');
    expect(find.textContaining('Enter a username'), findsOneWidget);
    await tap(t, 'Access token');
    expect(find.text('OAuth access token'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, 'test token');
    await tap(t, 'Find a title');
    expect(find.byType(TextField), findsOneWidget);
    await tap(t, 'Reading list');
    await tap(t, 'Access token');
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Mana Server Connections shares sources, sessions and the Files selection',
    (t) async {
      resize(t, const Size(1280, 820));
      final manager = createManager();
      manager.files.add(DesktopFile('Book.cbz', 1234, 1, 'Books'));
      manager.roots.add(root.path);
      manager.downloads = CompletedDownloads(8080, '', '', '');
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
      await tap(t, 'Review');
      await tap(t, 'Connections');
      expect(find.text('RSS feeds'), findsOneWidget);
      expect(
        find.text('Choose books in Files to send to Mana Reader'),
        findsOneWidget,
      );
      await tap(t, 'Send over Wi-Fi');
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      await tap(t, 'Connections');
      final desktop = t.widget<Connections>(find.byType(Connections));
      expect(desktop.manager, same(manager));
      expect(desktop.manager.sessions, same(manager.sessions));
      expect(
        find.text('Set up for this session · All categories'),
        findsOneWidget,
      );
      expect(find.text('Send 1 selected book'), findsOneWidget);
      expect(find.text('Receive over Wi-Fi'), findsNothing);
      expect(find.text('AniList'), findsOneWidget);
      expect(find.text('WebDAV'), findsOneWidget);

      manager.disconnect();
      await t.pumpAndSettle();
      expect(find.textContaining('1 watched folder'), findsOneWidget);
      await tap(t, 'Send over Wi-Fi');
      expect(find.text('Send 1 book over Wi-Fi'), findsOneWidget);
      await tap(t, 'Cancel');
      expect(find.text('1 selected'), findsOneWidget);
      await tap(t, 'Connections');
      await tap(t, 'Files');
      expect(find.text('1 selected'), findsOneWidget);
      await tap(t, 'Connections');
      await tap(t, 'Watched folders');
      expect(find.text('Watch folders'), findsOneWidget);
      expect(find.byType(DesktopManager, skipOffstage: false), findsOneWidget);
      await tap(t, 'Connections');
      expect(find.textContaining('1 watched folder'), findsOneWidget);
      expect(
        find.text('Set up for this session · All categories'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Connections shows setup and saved sessions without polling them',
    (t) async {
      resize(t, const Size(1280, 820));
      final manager = createManager();
      var requests = 0;
      MockClient client() => MockClient((request) async {
        requests++;
        return http.Response('', 503);
      });
      manager.roots.add(root.path);
      manager.feeds['https://books.example.org/rss'] = 'Books';
      manager.downloads = CompletedDownloads(
        8080,
        '',
        '',
        'Manga',
        client: client(),
      );
      final remote = Remote(
        Server.komga,
        Uri.parse('https://books.example.org'),
        '',
        'secret',
        client: client(),
      );
      manager.sessions.keep(remote);
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
      await tap(t, 'Connections');
      expect(find.textContaining('Services may be offline'), findsOneWidget);
      expect(find.textContaining('1 watched folder'), findsOneWidget);
      expect(find.textContaining('1 saved feed'), findsOneWidget);
      expect(find.text('Set up for this session · Manga'), findsOneWidget);
      expect(
        find.text('Session saved until you quit · books.example.org'),
        findsOneWidget,
      );
      expect(find.textContaining('Connected'), findsNothing);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      await tap(t, 'qBittorrent');
      expect(
        find.textContaining('Set up for this session on port 8080'),
        findsOneWidget,
      );
      await tap(t, 'Close');
      manager.sessions.release(remote);
      await remote.close();
      await t.pumpAndSettle();
      expect(find.textContaining('books.example.org'), findsNothing);
      expect(requests, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Compact Mana Server opens Connections without losing its tab', (
    t,
  ) async {
    resize(t, const Size(390, 780));
    await t.pumpWidget(
      MaterialApp(home: DesktopManager(createManager(), shelf)),
    );
    await tap(t, 'Review');
    await t.tap(find.text('Connections'));
    await t.pumpAndSettle();
    expect(find.text('AniList'), findsOneWidget);
    await tap(t, 'Match a title');
    expect(find.text('No books to match yet'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('AniList'), findsOneWidget);
    await tap(t, 'Review');
    expect(find.text('No titles to review'), findsOneWidget);
  });

  testWidgets(
    'Only Mana Server Connections offers outside services, with equal weight',
    (t) async {
      resize(t, const Size(1280, 720));
      final manager = createManager();
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
      const labels = [
        'RSS feeds',
        'qBittorrent',
        'SMB',
        'SFTP',
        'WebDAV',
        'Komga',
        'AniList',
        'MyAnimeList',
        if (!storeBuild) 'MangaDex',
      ];
      for (final label in labels) {
        expect(find.textContaining(label), findsNothing);
      }
      await tap(t, 'Browse connections');
      expect(find.text('Mana Server'), findsOneWidget);
      expect(find.text('Back to Mana Reader'), findsOneWidget);
      for (final label in labels) {
        expect(find.widgetWithText(ListTile, label), findsOneWidget);
      }
      if (storeBuild) expect(find.text('MangaDex'), findsNothing);
      expect(find.text('Connect qBittorrent'), findsNothing);
      await tap(t, 'qBittorrent');
      expect(find.text('Connect qBittorrent'), findsOneWidget);
      await tap(t, 'Cancel');
      await tap(t, 'Watched folders');
      expect(find.textContaining('qBittorrent'), findsNothing);
      await tap(t, 'Back to connections');
      expect(find.text('Servers'), findsOneWidget);
      await tap(t, 'RSS feeds');
      expect(find.text('Preview feed'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('Manga catalogs'), findsOneWidget);
      await tap(t, 'Review');
      expect(find.textContaining('qBittorrent'), findsNothing);
    },
  );

  testWidgets(
    'Filters and book selections survive folders, service details and resizes',
    (t) async {
      resize(t, const Size(1260, 720));
      final manager = createManager();
      manager.files.addAll([
        DesktopFile('Book.cbz', 123, 1, 'Books'),
        DesktopFile('Tale.zip', 123, 2, 'Books'),
      ]);
      await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
      await t.enterText(find.byType(TextField), 'Tale');
      await t.pumpAndSettle();
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      await tap(t, 'Connections');
      await tap(t, 'SFTP');
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, 'Watched folders');
      t.view.physicalSize = const Size(375, 730);
      await t.pumpAndSettle();
      await tap(t, 'Back to connections');
      await tap(t, 'Files');
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Tale',
      );
      expect(find.byType(Checkbox), findsOneWidget);
      expect(find.text('1 selected'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('MyAnimeList starts offline and separates its access methods', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(home: SearchCatalog(Catalog.mal, null)),
    );
    expect(find.text('Choose list file'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    if (storeBuild) {
      expect(find.text('Find a title'), findsNothing);
      expect(find.text('Reading list'), findsNothing);
      expect(find.text('Access token'), findsNothing);
      return;
    }
    await tap(t, 'Find a title');
    expect(find.text('MyAnimeList client ID'), findsOneWidget);
    expect(find.text('Search the website without a key'), findsOneWidget);
    await tap(t, 'Access token');
    expect(find.text('MyAnimeList client ID'), findsNothing);
    expect(find.text('OAuth access token'), findsOneWidget);
    await tap(t, 'Local export');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('Server setup checks the address and clears hidden credentials', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(home: Browse(Server.komga, createManager())),
    );
    await t.enterText(find.byType(TextField).last, 'test password');
    await tap(t, 'API key');
    expect(find.text('Username'), findsNothing);
    final key = t.widget<TextField>(find.byType(TextField).last);
    expect(key.obscureText, isTrue);
    expect(key.controller!.text, isEmpty);
    await tap(t, 'Connect');
    expect(
      find.textContaining('Enter the full server address'),
      findsOneWidget,
    );
    await tap(t, 'Account');
    expect(find.text('Username'), findsOneWidget);
    expect(find.textContaining('Enter the full server address'), findsNothing);
  });

  testWidgets(
    'All server forms keep their address example visible at large text sizes',
    (t) async {
      resize(t, const Size(320, 640));
      final manager = createManager();
      for (final server in Server.values) {
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
              child: Browse(server, manager, key: ValueKey(server)),
            ),
          ),
        );
        expect(find.text(server.example), findsOneWidget);
        await t.ensureVisible(find.text('Connect'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
    },
  );
}
