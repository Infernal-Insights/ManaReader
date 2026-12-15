import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/main.dart';
import 'package:path/path.dart' as p;

// Exercise the UI independently of file-system locks and cleanup retries.
class _RemovalShelf extends Shelf {
  _RemovalShelf(super.root);
  final requests = <Book>[];
  Completer<void>? pending;
  Book? fail;

  @override
  Future<void> remove(Book book) async {
    requests.add(book);
    if (pending != null) await pending!.future;
    if (book == fail) throw const FileSystemException('Busy');
    books.remove(book);
  }
}

void main() {
  late _RemovalShelf shelf;
  setUp(() {
    shelf = _RemovalShelf(Directory.systemTemp.createTempSync('mana-removal-'));
  });
  tearDown(() async {
    await shelf.retrySharingViolation(() => shelf.root.delete(recursive: true));
  });

  Book volume(String title, int number, {bool linked = false}) {
    final name = 'volume-$number.txt';
    final original = p.join(shelf.root.path, 'originals', name);
    final dir = linked
        ? shelf.linkDir(original)
        : Directory(
            p.join(shelf.root.path, number.toRadixString(16).padLeft(64, '0')),
          );
    final book = Book(dir..createSync(), {
      'name': name,
      'series': title,
      'issue': 'Vol. $number',
      if (linked) 'linkedPath': original,
      'count': 1,
      'added': number,
      'pages': ['${textPrefix}Page one'],
    });
    shelf.books.add(book);
    return book;
  }

  Future<void> show(WidgetTester t, {Size size = const Size(1200, 760)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(ManaReader(shelf));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets(
    'A selected stack includes hidden books, confirms once and leaves other series alone',
    (t) async {
      final keep = [volume('Other', 1), volume('Other', 2)];
      final targets = [volume('River', 3), volume('River', 4)];
      await show(t);
      expect(find.byTooltip('Series options'), findsNWidgets(2));
      await tap(t, find.byTooltip('Series options').first);
      await tap(t, find.text('Select books in this series'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Group into series'), findsOneWidget);
      await t.enterText(find.byType(EditableText), 'other');
      await t.pumpAndSettle();
      await tap(t, find.text('Remove selected'));
      expect(find.textContaining('2 selected books hidden'), findsOneWidget);
      for (final b in targets) {
        expect(find.text(b.title), findsOneWidget);
      }
      await tap(t, find.text('Keep'));
      expect(shelf.requests, isEmpty);
      await tap(t, find.text('Remove selected'));
      shelf.pending = Completer<void>();
      await t.tap(find.text('Remove 2 books'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Removing 1 of 2…'), findsOneWidget);
      expect(shelf.requests, hasLength(1));
      await t.tap(find.text('Remove selected'), warnIfMissed: false);
      await t.pump();
      expect(find.text('Remove 2 books?'), findsNothing);
      shelf.pending!.complete();
      await t.pumpAndSettle();
      expect(shelf.requests, unorderedEquals(targets));
      expect(shelf.books, keep);
      expect(find.text('2 books removed from the library.'), findsOneWidget);
      expect(find.text('Remove selected'), findsNothing);
    },
  );

  testWidgets(
    'Direct series removal distinguishes links and retries only failed books',
    (t) async {
      volume('River', 1);
      final link = volume('River', 2, linked: true);
      shelf.fail = link;
      await show(t);
      await tap(t, find.byTooltip('Series options'));
      await tap(t, find.text('Remove 2 books…'));
      expect(
        find.textContaining('delete 1 library copy and remove 1 link'),
        findsOneWidget,
      );
      await tap(t, find.text('Remove 2 books'));
      expect(find.text('Could not update the library'), findsOneWidget);
      expect(
        find.textContaining('Close other Mana Reader windows'),
        findsOneWidget,
      );
      await tap(t, find.text('Close'));
      expect(find.text('1 selected'), findsOneWidget);
      shelf.fail = null;
      await tap(t, find.text('Remove selected'));
      expect(find.text('Remove from library?'), findsOneWidget);
      await tap(t, find.text('Remove'));
      expect(shelf.requests, hasLength(3));
      expect(shelf.requests.last, link);
      expect(shelf.books, isEmpty);
    },
  );

  testWidgets('Phone details keep delete visible for a long title', (t) async {
    volume('A very long title ' * 30, 1);
    await show(t, size: const Size(320, 620));
    await t.ensureVisible(find.byTooltip('Book details'));
    await tap(t, find.byTooltip('Book details'));
    await tap(t, find.byTooltip('Delete library copy').hitTestable());
    await tap(t, find.text('Delete').hitTestable());
    expect(shelf.books, isEmpty);
  });

  testWidgets('Finished book offers fixed removal without scrolling details', (
    t,
  ) async {
    final book = volume('River', 1);
    await show(t);
    await tap(t, find.text(book.title));
    await tap(t, find.text('Finish'));
    expect(find.text('Book finished'), findsOneWidget);
    await tap(t, find.text('Delete library copy').hitTestable());
    await tap(t, find.text('Delete'));
    expect(shelf.books, isEmpty);
  });
}
