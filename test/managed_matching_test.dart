import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/categories.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/services.dart';
import 'package:mana_reader/shelf_matching.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Manager manager;
  late File source;
  late DesktopFile file;
  late bool completed;
  const original = (series: 'LL', issue: 'Vol. 4');
  const hit = (
    name: 'Spy x Family',
    link: 'https://anilist.co/manga/42',
    info: '',
    genres: ['Drama', 'Action'],
  );
  const match = (
    link: 'https://anilist.co/manga/42',
    genres: ['Drama', 'Action'],
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-matching-');
    source = File(p.join(root.path, 'LL_v04.txt'))
      ..writeAsStringSync('A new chapter');
    manager = Manager(root)..registerDownload(source, labels: original);
    file = manager.files.single;
  });
  tearDown(() {
    manager.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> tap(WidgetTester t, String text) async {
    await t.ensureVisible(find.text(text));
    await t.pumpAndSettle();
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  Future<void> choose(WidgetTester t, Shelf shelf) async {
    completed = false;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                await chooseBookToMatch(context, shelf, manager);
                completed = true;
              },
              child: const Text('Choose'),
            ),
          ),
        ),
      ),
    );
    await tap(t, 'Choose');
    expect(find.textContaining(file.filename), findsOneWidget);
    await tap(t, displayTitle(original.series, original.issue));
    await tap(t, 'AniList');
  }

  Future<void> confirm(
    WidgetTester t, {
    String? decision,
    void Function()? beforeDecision,
  }) async {
    Navigator.of(t.element(find.byType(SearchCatalog))).pop<MatchEntry>(hit);
    await t.pumpAndSettle();
    if (decision != null) {
      expect(find.text('Update the linked book too?'), findsOneWidget);
      expect(find.textContaining('Earlier title'), findsOneWidget);
      expect(find.textContaining(displayTitle(hit.name, '#4')), findsOneWidget);
      beforeDecision?.call();
      await tap(t, decision);
    } else {
      expect(find.text('Update the linked book too?'), findsNothing);
    }
    // File.stat completes outside the widget test's fake clock.
    for (var i = 0; i < 50 && !completed; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(completed, isTrue);
  }

  testWidgets('Matching a file does not import it or change its source', (
    t,
  ) async {
    final shelf = Shelf(root);
    await choose(t, shelf);
    expect(
      t.widget<SearchCatalog>(find.byType(SearchCatalog)).book!.series,
      original.series,
    );
    await confirm(t);
    expect(find.textContaining('2 genres added'), findsOneWidget);
    expect(shelf.books, isEmpty);
    expect(shelf.linkDir(file.path).existsSync(), isFalse);
    expect(source.readAsStringSync(), 'A new chapter');
    expect(manager.label(file), (series: hit.name, issue: original.issue));
    await tap(t, 'Choose');
    expect(find.byTooltip('View catalog entry'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'family');
    await t.pumpAndSettle();
    expect(find.textContaining(file.filename), findsOneWidget);
    final reopened = Manager(root);
    addTearDown(reopened.dispose);
    expect(reopened.label(file), manager.label(file));
    expect(reopened.matches[file.stamp]!.link, hit.link);
    expect(reopened.matches[file.stamp]!.genres, hit.genres);
  });

  for (final action in [
    'Update both',
    'Mana Server only',
    'Cancel',
    'Disconnected',
    'Changed title',
    'Same series',
  ]) {
    testWidgets(
      'A linked edition keeps the Reader issue and labels · $action',
      (t) async {
        final shelf = Shelf(root);
        final originalSeries = action == 'Same series'
            ? original.series
            : 'Earlier title';
        final reader = Book(shelf.linkDir(file.path), {
          'linkedPath': file.path,
          'name': file.filename,
          'series': originalSeries,
          'issue': '#4',
          'genres': ['drama', 'Mystery'],
          'categories': ['Favorites'],
          'stars': 4,
          'index': 2,
        });
        shelf.books.add(reader);
        manager.pending[file.stamp] = (series: 'Other title', issue: '#4');
        await choose(t, shelf);
        await confirm(
          t,
          decision: switch (action) {
            'Same series' => null,
            'Disconnected' || 'Changed title' => 'Update both',
            _ => action,
          },
          beforeDecision: () {
            if (action == 'Disconnected') {
              source.renameSync('${source.path}.offline');
            }
            if (action == 'Changed title') reader.data['series'] = 'Newer edit';
          },
        );
        final both = action == 'Update both' || action == 'Same series';
        final linked = both || action == 'Mana Server only';
        final preserved = action == 'Changed title'
            ? 'Newer edit'
            : originalSeries;
        expect(shelf.books.single, same(reader));
        expect(reader.series, both ? hit.name : preserved);
        expect(reader.issue, '#4');
        expect(reader.labels(BookLabelKind.genre), [
          'drama',
          'Mystery',
          if (both) 'Action',
        ]);
        expect(reader.labels(BookLabelKind.category), ['Favorites']);
        expect(reader.data['catalogLink'], both ? hit.link : null);
        expect(reader.data['stars'], 4);
        expect(reader.data['index'], 2);
        expect(
          manager.label(file),
          linked ? (series: hit.name, issue: original.issue) : original,
        );
        expect(manager.matches.containsKey(file.stamp), linked);
        expect(manager.pending.isEmpty, linked);
        if (action == 'Mana Server only') {
          expect(find.textContaining('in Mana Server only'), findsOneWidget);
          expect(manager.matches[file.stamp]!.genres, hit.genres);
        }
        if (action == 'Disconnected') {
          expect(find.textContaining('is unavailable'), findsOneWidget);
        } else {
          expect(source.readAsStringSync(), 'A new chapter');
        }
      },
    );
  }

  testWidgets('A newer Mana Server title survives an open catalog search', (
    t,
  ) async {
    final shelf = Shelf(root);
    await choose(t, shelf);
    const recent = (series: 'Edited during search', issue: 'Vol. 8');
    manager.resolve(file, recent);
    Navigator.of(t.element(find.byType(SearchCatalog))).pop<MatchEntry>(hit);
    await t.pumpAndSettle();
    expect(find.textContaining('The book changed'), findsOneWidget);
    expect(manager.label(file), recent);
    expect(manager.matches, isEmpty);
    expect(
      find.text(displayTitle(recent.series, recent.issue)),
      findsOneWidget,
    );
    await t.pageBack();
    await t.pumpAndSettle();
  });

  for (final rescan in [true, false]) {
    testWidgets(
      'Cannot attach a match to a replacement file · rescan $rescan',
      (t) async {
        final shelf = Shelf(root);
        await choose(t, shelf);
        source.writeAsStringSync('A different book');
        if (rescan) manager.registerDownload(source);
        await confirm(t);
        expect(find.textContaining('This file changed'), findsOneWidget);
        expect(manager.matches, isEmpty);
        expect(shelf.books, isEmpty);
      },
    );
  }

  for (final link in [true, false]) {
    test(
      'Later ${link ? 'link' : 'copy'} keeps the approved match after reopening',
      () async {
        manager.resolve(file, (
          series: hit.name,
          issue: original.issue,
        ), match: match);
        final saved = Manager(root);
        addTearDown(saved.dispose);
        final scan = FolderScan([
          (
            path: source.path,
            relative: file.filename,
            name: file.filename,
            size: file.size,
            labels: file.guess,
          ),
        ], []);
        final report = await importFolder(
          Shelf(root),
          scan,
          link: link,
          cancelled: () => false,
          progress: (_, _) {},
          approved: saved.approved,
          matches: saved.matches,
        );
        expect(report.added, 1, reason: report.errors.toString());
        final reopened = Shelf(root)..load();
        final book = reopened.books.single;
        expect(book.linked, link);
        expect(book.series, hit.name);
        expect(book.issue, original.issue);
        expect(book.labels(BookLabelKind.genre), hit.genres);
        expect(book.data['catalogLink'], hit.link);
        expect(source.readAsStringSync(), 'A new chapter');
      },
    );
  }

  test('Failed writes roll back the title, catalog and pending review', () {
    manager.pending[file.stamp] = (series: 'Alternate', issue: '#4');
    Directory('${manager.settings.path}.new').createSync();
    expect(
      () => manager.resolve(file, (
        series: hit.name,
        issue: original.issue,
      ), match: match),
      throwsA(isA<FileSystemException>()),
    );
    expect(manager.matches, isEmpty);
    expect(manager.label(file), original);
    expect(manager.pending[file.stamp]!.series, 'Alternate');
    expect(manager.reviewed, isEmpty);
  });
}
