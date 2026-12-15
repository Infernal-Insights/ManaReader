import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/mana_format.dart';
import 'package:mana_reader/tablet_optimization_dialog.dart';
import 'package:path/path.dart' as p;

class _Picker extends FilePicker {
  _Picker(this.path);
  String path;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async => path;
}

// Let file I/O and the encoder isolate run while pumping progress indicators.
Future<void> _until(WidgetTester t, Finder target) async {
  for (var i = 0; i < 250 && target.evaluate().isEmpty; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await t.pump(const Duration(milliseconds: 40));
  }
  expect(
    target,
    findsWidgets,
    reason: t
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data)
        .join(' / '),
  );
  await t.pumpAndSettle();
}

void main() {
  late Directory root;
  late Manager manager;
  late Shelf shelf;
  late File original;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-preview-');
    manager = Manager(root.createTempSync('sources'));
    shelf = Shelf(root.createTempSync('shelf'))..load();
    original = File(p.join(root.path, 'Book.ZIP'));
    final page = File('assets/storybook.png').readAsBytesSync();
    original.writeAsBytesSync(
      ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile.bytes('cover.png', page))
          ..addFile(ArchiveFile.bytes('page1.png', page))
          ..addFile(ArchiveFile.bytes('page2.png', page)),
      ),
    );
    manager.files.add(
      DesktopFile(
        original.path,
        original.lengthSync(),
        original.lastModifiedSync().millisecondsSinceEpoch,
        root.path,
      ),
    );
  });

  tearDown(() async {
    manager.dispose();
    await shelf.retrySharingViolation(() => root.delete(recursive: true));
  });

  testWidgets('Changed sources disable tablet export', (t) async {
    original.writeAsStringSync('changed');
    await t.pumpWidget(
      MaterialApp(home: TabletOptimizationDialog(manager.files.single)),
    );
    await _until(t, find.textContaining('original changed'));
    expect(
      t
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Export copy…'),
          )
          .onPressed,
      isNull,
    );
  });

  const encoder = String.fromEnvironment('MANA_TEST_CWEBP');
  for (final enhanced in [true, false]) {
    testWidgets(
      'Preview, compare and export a ${enhanced ? "Mana" : "standard"} CBZ',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1256, 680);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final before = original.readAsBytesSync();
        final destination = File(p.join(root.path, 'Tablet.cbz'));
        final occupied = File(p.join(root.path, 'Existing.cbz'))
          ..writeAsStringSync('keep');
        final picker = _Picker(occupied.path);
        FilePicker.platform = picker;

        await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
        await t.tap(find.byType(Checkbox));
        await t.pumpAndSettle();
        await t.tap(find.text('Optimize for tablet'));
        await _until(t, find.text('Estimated book size'));
        final views = t
            .widgetList<InteractiveViewer>(find.byType(InteractiveViewer))
            .toList();
        expect(views, hasLength(2));
        final transform = views.first.transformationController!;
        expect(views.last.transformationController, same(transform));
        await t.tap(find.byTooltip('Zoom in'));
        await t.pumpAndSettle();
        expect(transform.value.getMaxScaleOnAxis(), 2);
        await t.tap(find.text('Fit'));
        await t.pumpAndSettle();
        expect(transform.value.getMaxScaleOnAxis(), 1);

        if (!enhanced) {
          t.view.physicalSize = const Size(480, 600);
          await t.pumpAndSettle();
          expect(find.byType(InteractiveViewer), findsOneWidget);
          await t.ensureVisible(find.text('Original'));
          await t.tap(find.text('Original'));
          await t.pumpAndSettle();
          expect(find.textContaining('Original ·'), findsOneWidget);
          await t.ensureVisible(find.text('Standard CBZ'));
          await t.tap(find.text('Standard CBZ'));
          await t.pumpAndSettle();
        }

        await t.tap(find.text('Export copy…'));
        await _until(t, find.textContaining('already in use'));
        expect(occupied.readAsStringSync(), 'keep');
        picker.path = destination.path;
        await t.tap(find.text('Export copy…'));
        await _until(t, find.text('Verified copy'));
        expect(original.readAsBytesSync(), before);
        final archive = ZipDecoder().decodeBytes(destination.readAsBytesSync());
        expect(archive.findFile(manaMarker) != null, enhanced);
        expect(archive.findFile(manaManifestName) != null, enhanced);
        expect(archive.findFile('ComicInfo.xml'), isNotNull);
        expect(find.text('Send over Wi-Fi'), findsOneWidget);
        await t.tap(find.text('Done'));
        await t.pumpAndSettle();
        expect(find.byType(TabletOptimizationDialog), findsNothing);
        expect(t.takeException(), isNull);
      },
      skip: !Platform.isWindows || encoder.isEmpty,
    );
  }
}
