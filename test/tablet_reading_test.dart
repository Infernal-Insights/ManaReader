import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/reader.dart';

class _Art extends Book {
  _Art(Book book, this.image) : super(book.dir, book.data);
  final ui.Image image;
  @override
  Future<ui.Image> page(int i, int width, {Object? pdf}) async => image.clone();
}

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('tablet-reader-');
  });
  tearDown(() => root.deleteSync(recursive: true));
  Book make({bool comic = false, String title = 'Aster'}) =>
      Book(root.createTempSync(), {
        'series': title,
        'issue': 'Vol. 1',
        'name': comic ? 'Aster.cbz' : 'Aster.txt',
        'count': 8,
        'pages': List.generate(
          8,
          (i) => comic ? 'Part ${i ~/ 4 + 1}/$i.png' : '${textPrefix}Page $i',
        ),
      });
  Future<void> open(
    WidgetTester t,
    Book book, {
    bool guide = false,
    Size size = const Size(720, 1000),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(home: Reader(book, firstOpen: guide)));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('touch map and hidden controls use safe top and bottom zones', (
    t,
  ) async {
    final b = make();
    await open(t, b, guide: true);
    expect(find.text('Drag to seek'), findsOneWidget);
    await tap(t, find.text('Got it'));
    await tap(t, find.byType(PageView));
    expect(find.byType(Slider), findsNothing);
    await t.tapAt(const Offset(38, 40));
    await t.pumpAndSettle();
    expect(b.index, 0);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    await tap(t, find.byType(PageView));
    expect(find.byType(Slider), findsOneWidget);
    await tap(t, find.byType(PageView));
    expect(find.byType(Slider), findsNothing);
    await t.tapAt(const Offset(640, 960));
    await t.pumpAndSettle();
    expect(b.index, 0);
    final g = await t.startGesture(const Offset(60, 955));
    await g.moveTo(const Offset(360, 955));
    await t.pump();
    await g.moveTo(const Offset(520, 955));
    await t.pump();
    expect(b.index, 0);
    await g.up();
    await t.pumpAndSettle();
    expect(b.index, 5);
    await tap(t, find.text('Back to page 1'));
    expect(b.index, 0);
  });
  test(
    'series preferences apply only inside the same shelf and can be overridden',
    () {
      final b = make(comic: true);
      final prefs = ReadingOptions(b)..load();
      prefs.mode = 'Scroll';
      prefs.save(applySeries: true, rtl: true);
      final second = make(comic: true);
      final secondPrefs = ReadingOptions(second)..load();
      expect(second.rtl, isTrue);
      expect(secondPrefs.scroll, isTrue);
      secondPrefs.mode = 'One page';
      secondPrefs.save(applySeries: false, rtl: false);
      expect((ReadingOptions(second)..load()).mode, 'One page');
      expect(second.rtl, isFalse);
      expect(
        (ReadingOptions(make(comic: true, title: 'Another'))..load()).mode,
        'Auto',
      );
      expect(
        (ReadingOptions(
          Book(
            root.createTempSync().createTempSync(),
            Map.of(b.data)..remove('rtl'),
          ),
        )..load()).mode,
        'Auto',
      );
    },
  );
  testWidgets('bookmark and page number jump preserve place until Go', (
    t,
  ) async {
    final b = make();
    await open(t, b);
    await tap(t, find.text('Page 1 / 8'));
    await tap(t, find.text('Bookmark page 1'));
    await t.enterText(find.byType(TextFormField), '6');
    expect(b.index, 0);
    await tap(t, find.text('Go'));
    expect(b.index, 5);
    expect(b.data['bookmarks'], [0]);
    await tap(t, find.text('Back to page 1'));
    expect(b.index, 0);
    await tap(t, find.byTooltip('Text settings'));
    await tap(t, find.text('Warm'));
    await tap(t, find.text('Apply'));
    expect((ReadingOptions(make())..load()).theme, 'Warm');
  });
  testWidgets(
    'two page reader respects cover, right-to-left order, wide pages and rotation',
    (t) async {
      final image = (await t.runAsync(
        () => createTestImage(width: 100, height: 170),
      ))!;
      addTearDown(image.dispose);
      final b = _Art(make(comic: true), image);
      b.data['rtl'] = true;
      b.data['mana'] = {
        'pages': [
          for (var i = 0; i < 8; i++)
            {'width': i == 3 ? 300 : 100, 'height': 170, 'id': '$i'},
        ],
      };
      await open(t, b, size: const Size(1280, 720));
      List<int> pages() =>
          t.widgetList<Sheet>(find.byType(Sheet)).map((s) => s.i).toList();
      expect(pages(), [0]);
      Future<void> next() async {
        await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await t.pumpAndSettle();
      }

      await next();
      expect(pages(), [1, 2]);
      expect(
        t.getCenter(find.byType(Sheet).first).dx,
        greaterThan(t.getCenter(find.byType(Sheet).last).dx),
      );
      await next();
      expect(pages(), [3]);
      await next();
      expect(pages(), [4, 5]);
      t.view.physicalSize = const Size(720, 1280);
      await t.pumpAndSettle();
      expect(pages(), [4]);
      expect(b.index, 4);
      expect(await b.chapters(), {0: 'Part 1', 4: 'Part 2'});
    },
  );
  testWidgets(
    'English is available only on a translated page and zoom stays on the page',
    (t) async {
      final image = (await t.runAsync(
        () => createTestImage(width: 140, height: 200),
      ))!;
      addTearDown(image.dispose);
      final b = _Art(make(comic: true), image);
      b.saveTranslations({'0': 'See you at the station.'});
      await open(t, b);
      await tap(t, find.text('English'));
      expect(find.text('See you at the station.'), findsOneWidget);
      await tap(t, find.byType(CloseButton));
      final viewer = find.byType(InteractiveViewer);
      final transform = t
          .widget<InteractiveViewer>(viewer.first)
          .transformationController!;
      Future<void> doubleTap() async {
        final spot = t.getTopLeft(viewer.first) + const Offset(145, 150);
        await t.tapAt(spot);
        await t.pump(const Duration(milliseconds: 90));
        await t.tapAt(spot);
        await t.pumpAndSettle();
      }

      await doubleTap();
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
      expect(b.index, 0);
      await doubleTap();
      expect(transform.value.getMaxScaleOnAxis(), 1);
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(b.index, 1);
      expect(find.text('English'), findsNothing);
      expect(b.translationAt(0), 'See you at the station.');
    },
  );
  testWidgets('an ordinary comic can scroll and resume within a long page', (
    t,
  ) async {
    final image = (await t.runAsync(
      () => createTestImage(width: 100, height: 420),
    ))!;
    addTearDown(image.dispose);
    final b = _Art(make(comic: true), image);
    await open(t, b);
    await tap(t, find.byTooltip('View settings'));
    await tap(t, find.text('Scroll'));
    await tap(t, find.text('Apply'));
    final list = find.byType(ListView);
    expect(list, findsOneWidget);
    await t.drag(list, const Offset(0, -720));
    await t.pumpAndSettle();
    final offset = t.widget<ListView>(list).controller!.offset;
    expect(b.data['stripPosition'], isNotNull);
    await t.pumpWidget(const SizedBox());
    await open(t, b);
    expect(t.widget<ListView>(list).controller!.offset, closeTo(offset, 2));
  });
}
