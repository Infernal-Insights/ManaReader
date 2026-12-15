import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/reader.dart';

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

Future<void> _waitFor(WidgetTester tester, bool Function() settled) async {
  for (var attempt = 0; attempt < 200 && !settled(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(settled(), isTrue);
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('A first-time reader can open and close the offline sample', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final shelf = Shelf(
      Directory.systemTemp.createTempSync('mana-onboarding-'),
    );
    addTearDown(() => shelf.root.deleteSync(recursive: true));
    await tester.pumpWidget(ManaReader(shelf));
    await tester.pumpAndSettle();

    final sample = find.text('Try sample comic');
    await tester.ensureVisible(sample);
    await tester.tap(sample);
    await _waitFor(tester, () => find.byType(Reader).evaluate().isNotEmpty);
    final book = tester.widget<Reader>(find.byType(Reader)).book;
    expect(book.series, 'The Last Lantern');
    expect(book.count, 3);
    expect(book.path, startsWith(Directory.systemTemp.path));
    expect(shelf.books, isEmpty);
    await tester.tap(find.byType(BackButton).last);
    await _waitFor(tester, () => !book.dir.existsSync());
    expect(find.text('Start your library'), findsOneWidget);
    expect(shelf.root.listSync(), isEmpty);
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
