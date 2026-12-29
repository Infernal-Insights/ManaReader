import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/reader.dart';
import 'package:path/path.dart' as p;

class _IllustratedBook extends Book {
  _IllustratedBook(Book book, this.art) : super(book.dir, book.data);
  final ui.Image art;

  @override
  Future<ui.Image> page(int i, int width, {Object? pdf}) async => art.clone();
}

void main() {
  late Shelf shelf;

  setUp(() {
    shelf = Shelf(Directory.systemTemp.createTempSync('mana-ui-'));
  });

  tearDown(() async {
    await shelf.retrySharingViolation(() => shelf.root.delete(recursive: true));
  });

  void resize(WidgetTester t, Size size) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
  }

  Book volume(int n) {
    final book = Book(shelf.root.createTempSync(), {
      'series': 'The Very Long Title of a Series of Adventures $n',
      'issue': 'Vol. $n',
      'name': 'adventures-$n.txt',
      'count': 7,
      'added': n,
      'opened': n,
      'stars': 4,
      'pages': List.generate(7, (i) => '${textPrefix}Page $i'),
    });
    shelf.books.add(book);
    return book;
  }

  testWidgets(
    'Resume cards, selection and clearing a search adapt to resizing',
    (t) async {
      resize(t, const Size(1220, 820));
      for (int i = 1; i <= 4; i++) {
        volume(i);
      }
      await t.pumpWidget(ManaReader(shelf));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(3));
      await t.tap(find.text('Select'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
      await t.tap(find.byType(Image).first);
      await t.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      for (final size in [const Size(620, 640), const Size(320, 620)]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('1 selected'), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      await t.tap(find.byTooltip('Cancel selection'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsOneWidget);
      await t.enterText(find.byType(EditableText), 'missing title');
      await t.pumpAndSettle();
      expect(
        find.text('No books match this search or filter.'),
        findsOneWidget,
      );
      await t.tap(find.text('Clear search and filters'));
      await t.pumpAndSettle();
      expect(find.byType(Image), findsWidgets);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Large type keeps the full direction and toolbar actions reachable',
    (t) async {
      resize(t, const Size(320, 640));
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      final book = volume(1);
      await t.pumpWidget(
        MaterialApp(home: Reader(book, showDirectionTip: true)),
      );
      await t.pumpAndSettle();
      for (final size in [const Size(320, 640), const Size(640, 320)]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        final label = book.rtl ? 'Right to left' : 'Left to right';
        final button = find.text(label);
        expect(button.hitTestable(), findsOneWidget);
        expect(find.byType(Slider).hitTestable(), findsOneWidget);
        expect(
          find.bySemanticsLabel('Reading direction, $label'),
          findsOneWidget,
        );
        expect(t.getRect(find.text(book.title)).width, greaterThan(200));
        for (final action in [
          'Reading controls',
          'Set this page as cover',
          'Dismiss reading tip',
        ]) {
          expect(find.byTooltip(action).hitTestable(), findsOneWidget);
        }
        final before = book.rtl;
        await t.tap(button);
        await t.pumpAndSettle();
        expect(book.rtl, !before);
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets('The first line of a text page clears the toolbar', (t) async {
    resize(t, const Size(320, 640));
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final book = volume(1);
    await t.pumpWidget(MaterialApp(home: Reader(book)));
    for (final width in [320.0, 640.0]) {
      t.view.physicalSize = Size(width, 640);
      for (final scale in [1.0, 1.5, 2.0]) {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        final firstLine = find.text('Page 0');
        expect(firstLine.hitTestable(), findsOneWidget);
        expect(
          t.getRect(firstLine).top,
          greaterThan(t.getRect(find.text('Left to right')).bottom),
        );
      }
    }
    final page = find.byType(PageView);
    await t.tapAt(t.getRect(page).centerRight - const Offset(16, 0));
    await t.pumpAndSettle();
    expect(find.text('Left to right'), findsNothing);
    expect(find.text('Page 1').hitTestable(), findsOneWidget);
    await t.tap(page);
    await t.pumpAndSettle();
    expect(find.text('Left to right'), findsOneWidget);
    expect(find.text('Page 1').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'Paging between text and artwork keeps the displayed page in sync',
    (t) async {
      resize(t, const Size(320, 640));
      final art = (await t.runAsync(createTestImage))!;
      addTearDown(art.dispose);
      final book = _IllustratedBook(volume(1), art);
      (book.data['pages'] as List)[1] = 'illustration.png';
      await t.pumpWidget(MaterialApp(home: Reader(book)));
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(book.index, 1);
      expect(find.byType(RawImage), findsOneWidget);
      final page = t.getRect(find.byType(PageView));
      expect(
        page.top,
        greaterThanOrEqualTo(t.getRect(find.text('Left to right')).bottom),
      );
      expect(
        page.bottom,
        lessThanOrEqualTo(t.getRect(find.byType(Slider)).top),
      );
      await t.tap(find.byType(PageView));
      // Wait out the artwork's double-tap zoom gesture.
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(t.getSize(find.byType(PageView)), const Size(320, 640));
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(book.index, 2);
      expect(find.text('Page 2').hitTestable(), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
    },
  );

  for (final ext in ['epub', 'txt']) {
    testWidgets('$ext resumes within the page across relaunch and reflow', (
      t,
    ) async {
      resize(t, const Size(360, 720));
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final book = volume(1);
      book.data['name'] = 'Journal.$ext';
      final text = List.generate(
        20,
        (i) => 'Day $i. A walk through the forest and a picnic by the river.',
      ).join('\n\n');
      (book.data['pages'] as List)[0] = '$textPrefix$text';
      Future<void> open(Book b) async {
        await t.pumpWidget(MaterialApp(home: Reader(b)));
        await t.pumpAndSettle();
      }

      ScrollPosition position() => t
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position;
      Book reload() => Book(
        book.dir,
        jsonDecode(File(p.join(book.dir.path, 'book.json')).readAsStringSync()),
      );
      await open(book);
      position().jumpTo(832);
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
      final reopened = reload();
      final offset = reopened.data['textPosition']['offset'] as int;
      expect(offset, greaterThan(0));
      await open(reopened);
      expect(position().pixels, closeTo(832, 1));
      t.view.physicalSize = const Size(740, 360);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      await t.pumpAndSettle();
      final render = t.renderObject<RenderParagraph>(find.text(text));
      final line = render.getOffsetForCaret(
        TextPosition(offset: offset),
        Rect.zero,
      );
      final viewport = t.getRect(find.byType(PageView));
      expect(render.localToGlobal(line).dy, closeTo(viewport.top, 85));
      t.view.physicalSize = const Size(360, 720);
      t.platformDispatcher.textScaleFactorTestValue = 1;
      await t.pumpAndSettle();
      expect(position().pixels, closeTo(832, 1));
      await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await t.pumpAndSettle();
      expect(reload().data.containsKey('textPosition'), isFalse);
      expect(position().pixels, 0);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'Mobile library shows actual archive type, optional companion in settings and explicit last page',
    (t) async {
      resize(t, const Size(1230, 900));
      final book = volume(1);
      book.data.addAll({'name': 'Sample.zip', 'index': 6});
      volume(2).data.addAll({'series': 'Short', 'name': 'Short.cbz'});
      for (var i = 3; i <= 35; i++) {
        volume(i).data.remove('opened');
      }
      await t.pumpWidget(MaterialApp(home: Library(shelf)));
      await t.pumpAndSettle();
      expect(find.text('Last page'), findsOneWidget);
      expect(find.text('Get the Windows app'), findsNothing);
      final icons = find.byIcon(Icons.play_circle_fill_rounded);
      expect(
        t.getCenter(icons.first).dy,
        closeTo(t.getCenter(icons.last).dy, 1),
      );
      await t.tap(find.byTooltip('Library settings'));
      await t.pumpAndSettle();
      expect(find.text('Mana Server for Windows'), findsOneWidget);
      await t.tap(find.text('Close'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(EditableText), 'cbz');
      await t.pumpAndSettle();
      expect(find.text('ZIP'), findsOneWidget);
      expect(find.text('CBZ'), findsOneWidget);
      expect(find.text('Last page'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(book.done, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Keyboard paging follows book order in right-to-left manga', (
    t,
  ) async {
    resize(t, const Size(1050, 720));
    final book = volume(1);
    book.data['rtl'] = true;
    await t.pumpWidget(MaterialApp(home: Reader(book)));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    expect(book.index, 1);
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    expect(book.index, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets('Divina strips scroll vertically and save the visible page', (
    t,
  ) async {
    resize(t, const Size(900, 620));
    final book = volume(1);
    book.data['mana'] = {
      'scrolled': true,
      'pages': [
        for (var n = 0; n < book.count; n++)
          {'width': 900, 'height': 300, 'id': 'page-$n'},
      ],
    };
    await t.pumpWidget(MaterialApp(home: Reader(book)));
    await t.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
    final scroll = t.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scroll.position.jumpTo(610);
    await t.pumpAndSettle();
    expect(book.index, 2);
    expect(book.data['lastPageId'], 'page-2');
    await t.tap(find.byTooltip('Next page'));
    await t.pumpAndSettle();
    expect(book.index, 3);
    expect(scroll.position.pixels, closeTo(900, 1));
    t.view.physicalSize = const Size(620, 580);
    await t.pumpAndSettle();
    expect(book.index, 3);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Reader keeps controls while dragging and mirrors navigation for manga',
    (t) async {
      resize(t, const Size(900, 620));
      final book = volume(1);
      await t.pumpWidget(MaterialApp(home: Reader(book)));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Next page'));
      await t.pumpAndSettle();
      expect(book.index, 1);
      final slider = find.byType(Slider);
      final box = t.getRect(slider);
      final gesture = await t.startGesture(box.center);
      await t.pump();
      await gesture.moveBy(Offset(box.width * .22, 0));
      await t.pump();
      expect(book.index, 1);
      expect(slider, findsOneWidget);
      await gesture.up();
      await t.pumpAndSettle();
      expect(book.index, greaterThan(1));
      expect(slider, findsOneWidget);
      await t.tap(find.text('Left to right'));
      await t.pumpAndSettle();
      expect(book.rtl, isTrue);
      expect(
        t.getCenter(find.byTooltip('Next page')).dx,
        lessThan(t.getCenter(find.byTooltip('Previous page')).dx),
      );
      t.view.physicalSize = const Size(320, 580);
      await t.pumpAndSettle();
      expect(find.text('Right to left'), findsOneWidget);
      await t.drag(slider, const Offset(-150, 0));
      await t.pumpAndSettle();
      expect(book.index, 6);
      expect(find.text('Finish'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
