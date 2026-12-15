import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/reader.dart';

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
      expect(find.text('RTL'), findsOneWidget);
      await t.drag(slider, const Offset(-150, 0));
      await t.pumpAndSettle();
      expect(book.index, 6);
      expect(find.text('Finish'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
