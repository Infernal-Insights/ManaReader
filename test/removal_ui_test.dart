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
  final requests = <List<Book>>[];
  Completer<void>? pending;
  Book? fail;

  @override
  Future<List<Book>> removeBooks(Iterable<Book> targets) async {
    final batch = targets.toList();
    requests.add(batch);
    if (pending != null) await pending!.future;
    books.removeWhere((book) => batch.contains(book) && book != fail);
    return batch.where((book) => book == fail).toList();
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
    'Clear library covers every series and filter but excludes later arrivals',
    (t) async {
      final original = [
        volume('River', 1),
        volume('River', 2, linked: true),
        volume('Hills', 3),
      ];
      await show(t);
      await tap(t, find.text('River'));
      await t.enterText(find.byType(EditableText), 'volume-1');
      await t.pumpAndSettle();
      expect(find.text(original.first.title), findsOneWidget);
      expect(find.text(original.last.title), findsNothing);

      Future<void> confirm() async {
        await tap(t, find.byTooltip('Library settings'));
        expect(find.text('3 books on this device'), findsOneWidget);
        await tap(t, find.text('Clear library'));
        expect(find.text('Clear all 3 books?'), findsOneWidget);
        expect(
          find.textContaining('delete 2 library copies and remove 1 link'),
          findsOneWidget,
        );
        expect(
          find.textContaining('all books hidden by searches or filters'),
          findsOneWidget,
        );
      }

      await confirm();
      await tap(t, find.text('Keep'));
      expect(shelf.requests, isEmpty);
      await confirm();
      final arrival = volume('Stars', 4);
      await tap(t, find.text('Clear library'));
      expect(shelf.requests.single, original);
      expect(shelf.books, [arrival]);
      expect(find.text(arrival.title), findsOneWidget);
    },
  );

  testWidgets(
    'Clear library keeps failures selected for retry and disables the empty action',
    (t) async {
      volume('River', 1);
      final failed = volume('Hills', 2, linked: true);
      shelf.fail = failed;
      await show(t, size: const Size(360, 720));
      Future<void> settings() async {
        await tap(t, find.byTooltip('More tools'));
        await tap(t, find.text('Library settings'));
      }

      await settings();
      await tap(t, find.text('Clear library'));
      await tap(t, find.text('Clear library'));
      expect(find.text('Could not update the library'), findsOneWidget);
      await tap(t, find.text('Close'));
      expect(find.text('1 selected'), findsOneWidget);
      shelf.fail = null;
      await tap(t, find.text('Remove 1 book'));
      await tap(t, find.text('Remove'));
      expect(shelf.requests, hasLength(2));
      expect(shelf.requests.last, [failed]);
      expect(shelf.books, isEmpty);
      await settings();
      expect(find.text('Your library is empty.'), findsOneWidget);
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Clear library'),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'Select expands stacks and deletes exactly the chosen books as one batch',
    (t) async {
      final keep = volume('River', 1);
      final targets = [
        volume('River', 2),
        volume('Moon', 3),
        volume('Moon', 4),
      ];
      await show(t);
      expect(find.byTooltip('Series options'), findsNWidgets(2));
      await tap(t, find.text('Select'));
      expect(find.text(keep.title), findsOneWidget);
      for (final book in targets) {
        await tap(t, find.text(book.title));
      }
      expect(find.text('3 selected'), findsOneWidget);
      await tap(t, find.text('Delete 3 books'));
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Delete 3 books?'), findsOneWidget);
      expect(find.textContaining('delete 3 library copies'), findsOneWidget);
      expect(shelf.requests, isEmpty);
      await tap(t, find.text('Delete'));
      expect(shelf.requests.single, unorderedEquals(targets));
      expect(shelf.books, [keep]);
    },
  );

  testWidgets(
    'Phone keeps a counted button visible when selecting a mix of copies and links',
    (t) async {
      final first = volume('River', 1);
      final second = volume('River', 2, linked: true);
      await show(t, size: const Size(320, 620));
      await tap(t, find.text('Select').hitTestable());
      for (final book in [first, second]) {
        await t.ensureVisible(find.text(book.title));
        await t.pumpAndSettle();
        await tap(t, find.text(book.title).hitTestable());
      }
      await tap(t, find.text('Remove 2 books').hitTestable());
      expect(find.text('Remove 2 books?'), findsOneWidget);
      await tap(t, find.text('Remove'));
      expect(shelf.requests.single, unorderedEquals([first, second]));
    },
  );

  testWidgets(
    'Holding a stack lets the reader choose volumes without preselecting them',
    (t) async {
      final first = volume('River', 1);
      volume('River', 2);
      await show(t);
      await t.longPress(find.byType(Image).first);
      await t.pumpAndSettle();
      expect(find.text('Choose books'), findsOneWidget);
      await tap(t, find.text(first.title));
      expect(find.text('Delete 1 book'), findsOneWidget);
      await tap(t, find.byTooltip('Cancel selection'));
      expect(shelf.requests, isEmpty);
    },
  );

  testWidgets(
    'A selected stack includes hidden books, confirms once and leaves other series alone',
    (t) async {
      final keep = [volume('Other', 1), volume('Other', 2)];
      final targets = [volume('River', 3), volume('River', 4)];
      await show(t);
      expect(find.byTooltip('Series options'), findsNWidgets(2));
      await tap(t, find.byTooltip('Series options').first);
      await tap(t, find.text('Select all 2 books'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Group into series'), findsOneWidget);
      await t.enterText(find.byType(EditableText), 'other');
      await t.pumpAndSettle();
      await tap(t, find.text('Delete 2 books'));
      expect(find.textContaining('2 selected books hidden'), findsOneWidget);
      for (final b in targets) {
        expect(find.text(b.title), findsOneWidget);
      }
      await tap(t, find.text('Keep'));
      expect(shelf.requests, isEmpty);
      await tap(t, find.text('Delete 2 books'));
      shelf.pending = Completer<void>();
      await t.tap(find.text('Delete'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Removing 2 books…'), findsOneWidget);
      expect(shelf.requests, hasLength(1));
      await t.tap(find.text('Delete 2 books'), warnIfMissed: false);
      await t.pump();
      expect(find.text('Delete 2 books?'), findsNothing);
      shelf.pending!.complete();
      await t.pumpAndSettle();
      expect(shelf.requests.single, unorderedEquals(targets));
      expect(shelf.books, keep);
      expect(find.text('2 books removed from the library.'), findsOneWidget);
      expect(find.text('Delete 2 books'), findsNothing);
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
      await tap(t, find.text('Remove'));
      expect(find.text('Could not update the library'), findsOneWidget);
      expect(
        find.textContaining('Close other Mana Reader windows'),
        findsOneWidget,
      );
      await tap(t, find.text('Close'));
      expect(find.text('1 selected'), findsOneWidget);
      shelf.fail = null;
      await tap(t, find.text('Remove 1 book'));
      expect(find.text('Remove from library?'), findsOneWidget);
      await tap(t, find.text('Remove'));
      expect(shelf.requests, hasLength(2));
      expect(shelf.requests.last, [link]);
      expect(shelf.books, isEmpty);
    },
  );

  testWidgets('Phone details keep delete visible for a long title', (t) async {
    volume('A very long title ' * 30, 1);
    await show(t, size: const Size(320, 620));
    await t.ensureVisible(find.byTooltip('Book details'));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('Book details').hitTestable());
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
