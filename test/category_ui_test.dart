import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/categories.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/services.dart';
import 'package:path/path.dart' as p;

void main() {
  late Shelf shelf;
  // Create the mutation queue inside the widget test's fake async zone.
  void createShelf() {
    shelf = Shelf(Directory.systemTemp.createTempSync('mana-browse-'));
  }

  tearDown(() async {
    await shelf.retrySharingViolation(() => shelf.root.delete(recursive: true));
  });

  Book volume(
    String title, {
    List<String> genres = const [],
    List<String> subgenres = const [],
    List<String> categories = const [],
  }) {
    final id = shelf.books.length + 1;
    final dir = Directory(
      p.join(shelf.root.path, id.toRadixString(16).padLeft(64, '0')),
    );
    final book = Book(dir..createSync(), {
      'name': 'volume-$id.txt',
      'series': title,
      'issue': 'Vol. $id',
      'count': 1,
      'added': id,
      'pages': ['${textPrefix}Page one'],
      'genres': genres,
      'subgenres': subgenres,
      'categories': categories,
    });
    shelf.books.add(book);
    return book;
  }

  Future<void> show(WidgetTester t, {Size size = const Size(1180, 760)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(ManaReader(shelf));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets('Leaving a series keeps the active Browse filters', (t) async {
    createShelf();
    volume('River', genres: ['Fantasy']);
    volume('River', genres: ['Fantasy']);
    final unseen = volume('Stars', genres: ['Sci-Fi']);
    await show(t);
    await tap(t, find.text('Genres & categories'));
    await tap(t, find.text('Fantasy'));
    await tap(t, find.text('River'));
    await tap(t, find.byTooltip('Back'));
    expect(find.text('Genres · Fantasy'), findsOneWidget);
    expect(find.text(unseen.title), findsNothing);
    await tap(t, find.text('River'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('My library'), findsOneWidget);
    expect(find.text('Genres · Fantasy'), findsOneWidget);
    expect(find.text(unseen.title), findsNothing);
  });

  testWidgets('An unlabeled library starts a focused category selection', (
    t,
  ) async {
    createShelf();
    final book = volume('River');
    final other = volume('Forest');
    await show(t, size: const Size(360, 720));
    await tap(t, find.text('Genres & categories'));
    await tap(t, find.text('Categories'));
    await tap(t, find.text('Choose books to add categories'));
    expect(find.text('Choose books'), findsOneWidget);
    await tap(t, find.text(book.title));
    await tap(t, find.text('Add categories'));
    await t.enterText(
      find.widgetWithText(TextField, 'New category'),
      'Weekend',
    );
    await tap(t, find.text('Add to 1 book'));
    expect(book.labels(BookLabelKind.category), ['Weekend']);
    expect(other.labels(BookLabelKind.category), isEmpty);
    expect(find.text('Select'), findsOneWidget);
  });

  testWidgets('Save labels directly from Book details and reuse a category', (
    t,
  ) async {
    createShelf();
    volume('River', categories: ['Personal']);
    final book = volume('Tower');
    await show(t, size: const Size(360, 640));
    await tap(t, find.byTooltip('Book details').first);
    await tap(t, find.text('Edit genres'));
    await tap(t, find.text('Fantasy'));
    await tap(t, find.text('Save genres'));
    expect(book.labels(BookLabelKind.genre), ['Fantasy']);
    await tap(t, find.text('Edit subgenres'));
    await tap(t, find.text('Isekai'));
    await tap(t, find.text('Save subgenres'));
    await tap(t, find.text('Edit categories'));
    await tap(t, find.widgetWithText(FilterChip, 'Personal'));
    final field = find.widgetWithText(TextField, 'New category');
    await t.enterText(field, '  Weekend   reads ');
    await t.pump();
    await tap(t, find.byTooltip('Add category'));
    await t.enterText(field, 'WEEKEND reads');
    await tap(t, find.text('Save categories'));
    expect(book.labels(BookLabelKind.category), ['Personal', 'Weekend reads']);
    expect(find.text('Weekend reads'), findsOneWidget);
    await tap(t, find.text('Edit categories'));
    await tap(t, find.widgetWithText(FilterChip, 'Personal'));
    await tap(t, find.text('Save categories'));
    await tap(t, find.text('Cancel'));
    expect(book.labels(BookLabelKind.category), ['Weekend reads']);
    expect(book.labels(BookLabelKind.subgenre), ['Isekai']);
    await t.enterText(find.byType(EditableText), 'weekend');
    await t.pumpAndSettle();
    expect(find.text(book.title), findsOneWidget);
    expect(find.text(shelf.books.first.title), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Browse combines labels and distinguishes missing values from literal names',
    (t) async {
      createShelf();
      final custom = volume(
        'Hills',
        genres: ['Fantasy'],
        subgenres: ['Isekai'],
        categories: ['Uncategorized'],
      );
      final plain = volume('River', genres: ['fantasy'], subgenres: ['Isekai']);
      final other = volume(
        'Books',
        genres: ['FANTASY'],
        categories: ['All categories'],
      );
      volume('Stars', genres: ['Sci-Fi'], subgenres: ['Mecha']);
      await show(t);
      await tap(t, find.text('Genres & categories'));
      expect(find.text('3'), findsOneWidget);
      await tap(t, find.text('Fantasy'));
      expect(find.text('3 books'), findsOneWidget);
      await tap(t, find.text('Genres & categories'));
      await tap(t, find.text('Subgenres'));
      expect(find.text('Mecha'), findsNothing);
      await tap(t, find.text('Isekai'));
      expect(find.text(other.title), findsNothing);
      await tap(t, find.text('Genres & categories'));
      await tap(t, find.text('Categories'));
      expect(find.text('Uncategorized (category)'), findsOneWidget);
      await tap(t, find.text('Uncategorized'));
      expect(find.text(plain.title), findsOneWidget);
      expect(find.text(custom.title), findsNothing);
      await tap(t, find.text('Uncategorized'));
      await tap(t, find.text('Uncategorized (category)'));
      expect(find.text(plain.title), findsNothing);
      expect(find.text(custom.title), findsOneWidget);
      await tap(t, find.byTooltip('Clear category filter'));
      expect(find.text(plain.title), findsOneWidget);
      await tap(t, find.byTooltip('Clear subgenre filter'));
      expect(find.text(other.title), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Bulk addition merges with hidden selections and leaves other books untouched',
    (t) async {
      createShelf();
      final a = volume('River', categories: ['Favourites']);
      final b = volume('Hills');
      final untouched = volume('Stars');
      await show(t);
      await tap(t, find.text('Select'));
      await tap(t, find.text(a.title));
      await tap(t, find.text(b.title));
      await t.enterText(find.byType(EditableText), 'Hills');
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('Add labels'));
      await tap(t, find.text('Add categories'));
      expect(find.textContaining('1 hidden by filters'), findsOneWidget);
      await t.enterText(
        find.widgetWithText(TextField, 'New category'),
        'Travel',
      );
      await tap(t, find.text('Add to 2 books'));
      expect(a.labels(BookLabelKind.category), ['Favourites', 'Travel']);
      expect(b.labels(BookLabelKind.category), ['Travel']);
      expect(untouched.labels(BookLabelKind.category), isEmpty);
      expect(find.text('Select'), findsOneWidget);
    },
  );

  testWidgets(
    'Reader book details keep local labels but leave catalogs in Mana Server',
    (t) async {
      createShelf();
      volume('River').data['catalogLink'] = 'https://anilist.co/manga/21';
      await show(t);
      await tap(t, find.byTooltip('Book details'));
      expect(find.text('Edit genres'), findsOneWidget);
      expect(find.text('Match a title'), findsNothing);
      expect(find.text('View catalog entry'), findsNothing);
      expect(find.byTooltip('View catalog entry'), findsNothing);
    },
  );

  testWidgets(
    'Matching in Mana Server merges only chosen genres into the selected Reader book',
    (t) async {
      createShelf();
      final other = volume('River');
      final book = volume(
        'TWR',
        genres: ['Drama'],
        subgenres: ['Time Travel'],
        categories: ['Travel'],
      );
      if (Platform.isWindows || Platform.isMacOS) {
        await show(t);
        expect(find.text('Connections'), findsNothing);
        await tap(t, find.text('Mana Server'));
      } else {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1180, 760);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final manager = Manager(shelf.root);
        addTearDown(manager.dispose);
        await t.pumpWidget(MaterialApp(home: DesktopManager(manager, shelf)));
      }
      await tap(t, find.text('Connections'));
      await tap(t, find.text('Match a title'));
      final search = find.widgetWithText(
        TextField,
        'Search by title or filename',
      );
      await t.enterText(search, 'missing');
      await t.pumpAndSettle();
      expect(find.text('No books match your search.'), findsOneWidget);
      await t.enterText(search, 'VOLUME-2');
      await t.pumpAndSettle();
      expect(find.text(other.title), findsNothing);
      await tap(t, find.text(book.title));
      expect(find.text('Choose a catalog'), findsOneWidget);
      expect(find.text('Servers'), findsNothing);
      await tap(t, find.text('AniList'));
      expect(
        t.widget<SearchCatalog>(find.byType(SearchCatalog)).book,
        same(book),
      );
      Navigator.of(t.element(find.byType(SearchCatalog))).pop<MatchEntry>((
        name: 'Tower',
        link: 'https://anilist.co/manga/21',
        info: 'Example',
        genres: ['drama', 'Action'],
      ));
      await t.pumpAndSettle();
      expect(book.series, 'Tower');
      expect(book.data['catalogLink'], 'https://anilist.co/manga/21');
      expect(book.labels(BookLabelKind.genre), ['Drama', 'Action']);
      expect(book.labels(BookLabelKind.subgenre), ['Time Travel']);
      expect(book.labels(BookLabelKind.category), ['Travel']);
      expect(other.labels(BookLabelKind.genre), isEmpty);
      expect(find.textContaining('1 genre added'), findsOneWidget);
      await tap(t, find.text('Match a title'));
      expect(find.byTooltip('View catalog entry'), findsOneWidget);
      await t.enterText(search, 'tower');
      await t.pumpAndSettle();
      expect(find.text(book.title), findsOneWidget);
      expect(find.text(other.title), findsNothing);
      if (Platform.isWindows || Platform.isMacOS) {
        await t.pageBack();
        await t.pumpAndSettle();
        await tap(t, find.text('Back to Mana Reader'));
        expect(find.text(book.title), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Compact browse search narrows many choices and survives tab changes',
    (t) async {
      createShelf();
      final book = volume(
        'Stars',
        genres: List.generate(20, (i) => 'Genre $i'),
      );
      volume('Hills');
      await show(t, size: const Size(320, 620));
      await tap(t, find.text('Genres & categories'));
      await t.enterText(
        find.widgetWithText(TextField, 'Search genres'),
        'genre 16',
      );
      await t.pumpAndSettle();
      expect(find.text('Genre 16'), findsOneWidget);
      expect(find.text('Genre 10'), findsNothing);
      await tap(t, find.text('Categories'));
      await tap(t, find.text('Genres'));
      await t.enterText(
        find.widgetWithText(TextField, 'Search genres'),
        'genre 16',
      );
      await t.pumpAndSettle();
      await tap(t, find.text('Genre 16'));
      expect(find.text(book.title), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
