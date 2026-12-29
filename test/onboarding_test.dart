import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/library_welcome.dart';
import 'package:mana_reader/main.dart';

class _FolderPicker extends FilePicker {
  int opened = 0;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async {
    opened++;
    return null;
  }
}

void main() {
  testWidgets('A standalone Reader can receive without opening Mana Server', (
    tester,
  ) async {
    var received = false;
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryWelcome(
            addBooks: () {},
            addFolder: () {},
            transfer: () => received = true,
            openShelf: () => opened = true,
            hasManaServer: false,
          ),
        ),
      ),
    );
    final receive = find.text('Receive over Wi-Fi');
    expect(find.text('Get Mana Server for Windows'), findsOneWidget);
    expect(find.textContaining('Optional. Organize books'), findsOneWidget);
    expect(find.text('Add books'), findsOneWidget);
    expect(find.text('Add a folder'), findsOneWidget);
    expect(find.text('Open Mana Server'), findsNothing);
    expect(find.text('Connections'), findsNothing);
    await tester.ensureVisible(receive);
    await tester.tap(receive);
    expect(received, isTrue);
    expect(opened, isFalse);
  });

  testWidgets('Welcome art meets the toolbar and actions fit larger text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1120);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final shelf = Shelf(Directory.systemTemp.createTempSync('mana-welcome-'));
    addTearDown(() => shelf.root.deleteSync(recursive: true));
    await tester.pumpWidget(ManaReader(shelf));
    await tester.pumpAndSettle();

    final art = find.image(const AssetImage('site/assets/night-reader.webp'));
    final toolbar = find
        .ancestor(of: find.text('Mana Reader'), matching: find.byType(Material))
        .first;
    expect(tester.getRect(art).top, tester.getRect(toolbar).bottom);
    expect(
      tester.getRect(art).bottom,
      lessThan(tester.getRect(find.text('Start your library')).top),
    );

    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    await tester.pumpAndSettle();
    for (final label in ['Add books', 'Add a folder', 'Receive over Wi-Fi']) {
      final action = find.text(label);
      await tester.ensureVisible(action);
      expect(action.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('An empty library opens the whole-folder picker directly', (
    tester,
  ) async {
    final picker = _FolderPicker();
    FilePicker.platform = picker;
    final shelf = Shelf(
      Directory.systemTemp.createTempSync('mana-first-folder-'),
    );
    addTearDown(() => shelf.root.deleteSync(recursive: true));
    await tester.pumpWidget(ManaReader(shelf));
    await tester.pumpAndSettle();

    final folder = find.text('Add a folder');
    await tester.ensureVisible(folder);
    await tester.tap(folder);
    await tester.pumpAndSettle();

    expect(picker.opened, 1);
    expect(find.byType(Dialog), findsNothing);
    expect(shelf.books, isEmpty);
  });
}
