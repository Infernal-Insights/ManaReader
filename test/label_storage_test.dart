import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/categories.dart';
import 'package:path/path.dart' as p;

class _TrackedBook extends Book {
  _TrackedBook(super.dir, super.data);
  int writes = 0;

  @override
  void save() {
    writes++;
    super.save();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const genre = BookLabelKind.genre;
  const subgenre = BookLabelKind.subgenre;
  const category = BookLabelKind.category;

  test('Labels ignore malformed values and preserve display spelling', () {
    final boundary = '🐉' * maxCategoryLength;
    expect(
      normalizeCategories([
        null,
        4,
        {},
        '  ',
        '  Space   Opera ',
        'SPACE opera',
        'C++',
        'c',
        'Science-Fiction',
        'Science Fiction',
        '歴史',
        'x\u0000y',
        'a\nb',
        boundary,
        '$boundary!',
      ]),
      [
        'Space Opera',
        'C++',
        'c',
        'Science-Fiction',
        'Science Fiction',
        '歴史',
        boundary,
      ],
    );
    expect(categoryKey('  SCI-FI  '), categoryKey('Sci-Fi'));
    expect(categoryKey('Book  9'), categoryKey('book 9'));
  });

  late Directory temp;
  late Shelf shelf;
  late File original;
  const contents = 'A synthetic sample for storage tests.';
  setUp(() {
    temp = Directory.systemTemp.createTempSync('mana-labels-');
    shelf = Shelf(temp.createTempSync('library-'))..load();
    original = File(p.join(temp.path, 'Story.txt'))
      ..writeAsStringSync(contents);
  });
  tearDown(() async {
    await shelf.waitForRemovals();
    await shelf.retrySharingViolation(() => temp.delete(recursive: true));
  });

  _TrackedBook linked() => _TrackedBook(shelf.linkDir(original.path), {
    'name': 'Story.txt',
    'linkedPath': original.path,
    'series': 'Story',
    'issue': '',
    'added': 1,
    'customLabels': false,
  });

  Shelf reopen() => Shelf(shelf.root)..load();

  test(
    'Genre, subgenre and custom categories are independent after restart',
    () async {
      final book = (await shelf.add('Stored.txt', original.openRead()))!;
      book.data.addAll({
        'opened': 42,
        'stars': 4,
        'customLabels': true,
        'series': 'Saved label',
      });
      await shelf.updateLabels(genre, [book], ['Fantasy', 'Drama']);
      await shelf.updateLabels(subgenre, [book], ['Urban fantasy']);
      await shelf.updateLabels(category, [book], ['Drama', 'Read next']);
      await shelf.updateLabels(genre, [book], ['FANTASY', 'Action']);
      final restored = reopen().books.single;
      expect(restored.labels(genre), ['Fantasy', 'Drama', 'Action']);
      expect(restored.labels(subgenre), ['Urban fantasy']);
      expect(restored.labels(category), ['Drama', 'Read next']);
      expect(restored.touched, 42);
      expect(restored.stars, 4);
      expect(restored.series, 'Saved label');
      expect(restored.data['customLabels'], isTrue);
      await shelf.updateLabels(genre, [book], ['Mystery'], replace: true);
      await shelf.updateLabels(category, [book], [], replace: true);
      final replaced = reopen();
      expect(replaced.labels(genre), ['Mystery']);
      expect(replaced.labels(subgenre), ['Urban fantasy']);
      expect(replaced.labels(category), isEmpty);
      expect(original.readAsStringSync(), contents);
      expect(File(book.path).readAsStringSync(), contents);
    },
  );

  test(
    'A pre-index link saves only changes, even when duplicated or prepared later',
    () async {
      final link = linked();
      expect(await shelf.addLinks([link]), 1);
      final target = [link, link];
      final values = ['Mystery', 'Mystery', 'Action'];
      final pending = shelf.updateLabels(genre, target, values);
      target.clear();
      values.clear();
      expect(await pending, isEmpty);
      expect(link.writes, 1);
      expect(link.indexed, isFalse);
      await shelf.updateLabels(genre, [link], ['mystery', 'action']);
      expect(link.writes, 1);
      final restarted = reopen();
      final fresh = restarted.books.single;
      expect(fresh.indexed, isFalse);
      expect(fresh.labels(genre), ['Mystery', 'Action']);
      final preparing = fresh.prepare();
      expect(
        await restarted.updateLabels(category, [fresh], ['Favorite']),
        isEmpty,
      );
      await preparing;
      final loaded = reopen().books.single;
      expect(loaded.indexed, isTrue);
      expect(loaded.labels(genre), ['Mystery', 'Action']);
      expect(loaded.labels(category), ['Favorite']);
      expect(original.readAsStringSync(), contents);
      expect(File(p.join(link.dir.path, 'source')).existsSync(), isFalse);
    },
  );

  test(
    'Aggregate label list follows assigned books without its own limit',
    () async {
      final copy = (await shelf.add(
        'Stored.txt',
        Stream.value('Distinct library copy'.codeUnits),
      ))!;
      final link = linked();
      expect(await shelf.addLinks([link]), 1);
      final many = [for (var i = 0; i <= maxCategoriesPerBook; i++) 'Tag $i'];
      await shelf.updateLabels(category, [copy], ['Manual', ...many]);
      await shelf.updateLabels(category, [copy], ['Provider']);
      expect(copy.labels(category), hasLength(maxCategoriesPerBook));
      expect(copy.labels(category).first, 'Manual');
      expect(copy.labels(category), isNot(contains('Provider')));
      await shelf.updateLabels(category, [link], ['tag 2', 'Zulu', 'Action']);
      final labels = shelf.labels(category);
      expect(labels, hasLength(maxCategoriesPerBook + 2));
      expect(labels.first, 'Action');
      expect(labels.last, 'Zulu');
      expect(labels.indexOf('tag 2'), lessThan(labels.indexOf('Tag 10')));
      await shelf.remove(copy);
      expect(shelf.labels(category), ['Action', 'tag 2', 'Zulu']);
      await shelf.remove(link);
      expect(shelf.labels(category), isEmpty);
      expect(original.readAsStringSync(), contents);
    },
  );

  test(
    'A failed write restores old metadata without blocking the next book',
    () async {
      final copy = (await shelf.add(
        'Stored.txt',
        Stream.value('Distinct library copy'.codeUnits),
      ))!;
      final link = linked();
      expect(await shelf.addLinks([link]), 1);
      await shelf.updateLabels(genre, [copy, link], ['First']);
      final before = Map.of(copy.data);
      Directory(p.join(copy.dir.path, 'new.json')).createSync();
      expect(await shelf.updateLabels(genre, [copy, link], ['Second']), [copy]);
      expect(copy.data, before);
      expect(link.labels(genre), ['First', 'Second']);
      final restored = reopen();
      expect(restored.books.singleWhere((b) => !b.linked).labels(genre), [
        'First',
      ]);
      expect(restored.books.singleWhere((b) => b.linked).labels(genre), [
        'First',
        'Second',
      ]);
    },
  );

  test(
    'Queued updates cannot recreate a removed link or touch another shelf',
    () async {
      final link = linked();
      expect(await shelf.addLinks([link]), 1);
      final outside = _TrackedBook(temp, {'name': 'outside.txt'});
      shelf.books.add(outside);
      final remove = shelf.remove(link);
      final edit = shelf.updateLabels(subgenre, [link, outside], ['Thriller']);
      await remove;
      expect(await edit, [link, outside]);
      await shelf.waitForRemovals();
      expect(link.writes, 0);
      expect(outside.writes, 0);
      expect(link.dir.existsSync(), isFalse);
      expect(reopen().books, isEmpty);
      expect(original.readAsStringSync(), contents);
    },
  );
}
