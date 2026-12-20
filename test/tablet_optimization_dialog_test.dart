import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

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
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) async => p.dirname(path);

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

Future<void> _export(WidgetTester t, File file) async {
  if (Platform.isMacOS) {
    final field = find.byType(TextFormField);
    await t.ensureVisible(field);
    await t.enterText(field, p.basename(file.path));
    await t.pumpAndSettle();
  }
  await t.tap(find.text('Export copy…'));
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
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List page;
  late Directory root;
  late Manager manager;
  late Shelf shelf;
  late File original;
  setUpAll(() async {
    // Lossless mode leaves pages with transparent pixels untouched. Draw the
    // bundled artwork on an opaque page to exercise the conversion path.
    final codec = await ui.instantiateImageCodec(
      File('assets/storybook.png').readAsBytesSync(),
      targetWidth: 640,
    );
    final art = (await codec.getNextFrame()).image;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const ui.Color(0xfffffaf2), ui.BlendMode.src)
      ..drawImage(art, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    final image = await picture.toImage(art.width, art.height);
    page = Uint8List.sublistView(
      (await image.toByteData(format: ui.ImageByteFormat.png))!,
    );
    image.dispose();
    picture.dispose();
    art.dispose();
    codec.dispose();
  });
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-preview-');
    manager = Manager(root.createTempSync('sources'));
    shelf = Shelf(root.createTempSync('shelf'))..load();
    original = File(p.join(root.path, 'Book.ZIP'));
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
  final skip = !(Platform.isWindows || Platform.isMacOS) || encoder.isEmpty;
  testWidgets(
    'A cover-only book shows equal or higher size without claiming savings',
    (t) async {
      original.writeAsBytesSync(
        ZipEncoder().encode(
          Archive()..addFile(
            ArchiveFile.bytes(
              'cover.png',
              File('assets/manareader.png').readAsBytesSync(),
            ),
          ),
        ),
      );
      final source = DesktopFile(
        original.path,
        original.lengthSync(),
        original.lastModifiedSync().millisecondsSinceEpoch,
        root.path,
      );
      final destination = File(p.join(root.path, 'Cover.cbz'));
      FilePicker.platform = _Picker(destination.path);
      await t.pumpWidget(MaterialApp(home: TabletOptimizationDialog(source)));
      await _until(t, find.text('Estimated book size'));
      expect(find.text('No change in size'), findsOneWidget);
      expect(find.textContaining('Smaller file'), findsNothing);
      await _export(t, destination);
      await _until(t, find.text('Verified copy'));
      expect(destination.lengthSync(), greaterThan(source.size));
      expect(find.textContaining('larger'), findsOneWidget);
      expect(find.textContaining('Smaller file'), findsNothing);
      expect(find.text('Same image quality.'), findsOneWidget);
    },
    skip: skip,
  );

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
        final choice = t.widget<SegmentedButton<bool>>(
          find.byType(SegmentedButton<bool>),
        );
        expect(choice.selected, {true});
        expect(find.text('Same image quality'), findsOneWidget);
        expect(find.text('Page quality'), findsNothing);
        expect(find.text('Max width'), findsNothing);
        expect(
          find.text('Same quality. Smaller file expected.'),
          findsOneWidget,
        );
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
          await t.tap(find.text('More savings'));
          await t.pump();
          await _until(t, find.text('Estimated book size'));
          expect(find.text('Some detail may be lost.'), findsOneWidget);
          expect(find.text('Page quality'), findsOneWidget);
          expect(find.text('Max width'), findsOneWidget);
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

        await _export(t, occupied);
        await _until(t, find.textContaining('already in use'));
        expect(occupied.readAsStringSync(), 'keep');
        picker.path = destination.path;
        await _export(t, destination);
        await _until(t, find.text('Verified copy'));
        expect(
          find.text('Smaller file. Same image quality.'),
          enhanced ? findsOneWidget : findsNothing,
        );
        expect(destination.lengthSync(), lessThan(before.length));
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
      skip: skip,
    );
  }
}
