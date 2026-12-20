import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/main.dart';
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

  Future<void> tap(WidgetTester t, String text) async {
    if (find.text(text).hitTestable().evaluate().isEmpty) {
      await t.ensureVisible(find.text(text));
      await t.pumpAndSettle();
    }
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  testWidgets(
    'Add books explains ZIP comics and links to transfers and servers',
    (t) async {
      await t.pumpWidget(ManaReader(shelf));
      await tap(t, 'Add books');
      expect(find.textContaining('ZIP and CBZ'), findsOneWidget);
      await tap(t, 'Wi-Fi or server');
      expect(find.text('Wi-Fi transfer'), findsOneWidget);
      expect(find.text('Komga'), findsOneWidget);
    },
  );

  testWidgets(
    'Connections opens watched sources and returns directly to Reader',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1100, 700);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(ManaReader(shelf));
      expect(find.text('CBZ / ZIP'), findsOneWidget);
      await tap(t, 'Connections');
      expect(find.text('Import from a server'), findsOneWidget);
      expect(find.text('Explore manga catalogs'), findsOneWidget);
      expect(find.text('AI cleanup'), findsNothing);
      await tap(t, 'ManaShelf');
      expect(find.text('Watch folders'), findsOneWidget);
      expect(find.text('Connect qBittorrent'), findsOneWidget);
      expect(find.text('AI cleanup'), findsOneWidget);
      await tap(t, 'Back to Mana Reader');
      expect(find.byType(Connections), findsNothing);
      expect(find.text('Start your library'), findsOneWidget);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  testWidgets('Compact layout keeps catalog search separate from importing', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(ManaReader(shelf));
    await t.tap(find.byTooltip('More tools'));
    await t.pumpAndSettle();
    await tap(t, 'Connections');
    expect(find.text('Komga'), findsOneWidget);
    await tap(t, 'Catalogs');
    expect(find.text('Komga'), findsNothing);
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

  testWidgets('MyAnimeList starts offline and separates its access methods', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(home: SearchCatalog(Catalog.mal, null)),
    );
    expect(find.text('Choose list file'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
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
    await t.pumpWidget(MaterialApp(home: Browse(Server.komga, shelf)));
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
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      for (final server in Server.values) {
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
              child: Browse(server, shelf, key: ValueKey(server)),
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
