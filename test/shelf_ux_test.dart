import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/manager.dart';
import 'package:path/path.dart' as p;

void main() {
  late Manager manager;
  late Directory root;
  late Shelf shelf;

  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-server-ux-');
    manager = Manager(root);
    shelf = Shelf(root);
  });
  tearDown(() {
    manager.dispose();
    root.deleteSync(recursive: true);
  });

  DesktopFile add(String name) {
    final book = DesktopFile('$name.cbz', 1500000, 1, 'Test');
    manager.files.add(book);
    return book;
  }

  Future<void> open(
    WidgetTester t, {
    Size size = const Size(1280, 760),
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        theme: readerTheme,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: DesktopManager(manager, shelf),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String text) async {
    final item = find.text(text).last;
    await t.ensureVisible(item);
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
  }

  Future<void> filter(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField), text);
    await t.pumpAndSettle();
  }

  Future<void> scan(WidgetTester t) async {
    await t.runAsync(manager.scan);
    await t.pumpAndSettle();
  }

  testWidgets(
    'a scan reports only the three lost selections and leaves them off after reconnect',
    (t) async {
      final local = root.createTempSync('local-');
      final drive = root.createTempSync('drive-');
      for (final name in ['Fir', 'Pine', 'Oak', 'Maple', 'Ash']) {
        final source = ['Fir', 'Pine'].contains(name) ? local : drive;
        File(p.join(source.path, '$name.cbz')).writeAsStringSync(name);
      }
      manager.roots.addAll([local.path, drive.path]);
      await scan(t);
      await open(t);
      await tap(t, 'Select all matches');
      expect(find.text('5 selected'), findsOneWidget);
      if (Platform.isWindows || Platform.isMacOS) {
        expect(
          find.text('Select one CBZ or image ZIP to optimize for tablet'),
          findsOneWidget,
        );
      }
      await tap(t, 'Connections');
      final offline = drive.renameSync('${drive.path}-offline');
      await scan(t);
      expect(
        find.textContaining('Skipped 1 inaccessible folder'),
        findsOneWidget,
      );
      expect(find.textContaining('3 books deselected'), findsOneWidget);
      expect(find.text('Send 2 selected books'), findsOneWidget);
      await tap(t, 'Show list');
      expect(
        find.textContaining('won’t select them again automatically'),
        findsOneWidget,
      );
      for (final name in ['Ash', 'Maple', 'Oak']) {
        await t.scrollUntilVisible(
          find.text('$name.cbz'),
          140,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(find.text(p.join(drive.path, '$name.cbz')), findsOneWidget);
      }
      expect(find.text('Fir.cbz'), findsNothing);
      await tap(t, 'Close');
      await t.tap(find.byTooltip('Dismiss selection notice'));
      await t.pumpAndSettle();
      await scan(t);
      expect(find.text('Show list'), findsNothing);
      expect(
        find.textContaining('Skipped 1 inaccessible folder'),
        findsOneWidget,
      );
      offline.renameSync(drive.path);
      await scan(t);
      await tap(t, 'Files');
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Show list'), findsNothing);
      await tap(t, 'Show selected');
      expect(find.text('Fir'), findsOneWidget);
      expect(find.text('Pine'), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(2));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'changed file loses its selection until explicitly chosen again',
    (t) async {
      final source = root.createTempSync();
      final book = File(p.join(source.path, 'Dawn.cbz'))
        ..writeAsStringSync('old');
      manager.roots.add(source.path);
      await scan(t);
      await open(t, size: const Size(360, 580), scale: 1.3);
      await tap(t, 'Select all matches');
      await tap(t, 'Show selected');
      book.writeAsStringSync('replacement');
      await scan(t);
      expect(find.textContaining('1 book deselected'), findsOneWidget);
      expect(find.text('Back to results'), findsNothing);
      expect(t.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      await tap(t, 'Show list');
      expect(find.text('Dawn.cbz'), findsWidgets);
      await tap(t, 'Close');
      await tap(t, 'Select all matches');
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Show list'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('6,000 books · filter, see linked books and select matches', (
    t,
  ) async {
    for (var i = 1; i <= 6000; i++) {
      add('Example Series v$i');
    }
    shelf.books.add(
      Book(root.createTempSync(), {
        'linkedPath': manager.files[58].path,
        'name': manager.files[58].filename,
      }),
    );
    await open(t);
    expect(find.textContaining('6000 books'), findsOneWidget);
    await filter(t, 'Example Series v59');
    expect(find.text('Linked in Mana Reader'), findsOneWidget);
    await tap(t, 'Select all matches');
    expect(find.text('111 selected'), findsOneWidget);
    await filter(t, 'Example Series v6000');
    expect(find.text('111 hidden'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('offline Review explains how to recover pending suggestions', (
    t,
  ) async {
    manager.roots.add(root.path);
    manager.pending['1/1/path.cbz'] = (series: 'Night Market', issue: '');
    await open(t);
    await tap(t, 'Review');
    expect(find.text('Waiting for your books'), findsOneWidget);
    expect(find.text('Scan now'), findsOneWidget);
    await tap(t, 'Open connections');
    expect(find.text('Watched folders'), findsWidgets);
  });

  testWidgets(
    'choose across searches, include hidden items and return from Review',
    (t) async {
      final first = add('Blue River');
      add('Green Valley');
      add('Green Forest');
      add('Red Sky');
      manager.pending[first.stamp] = (series: 'The Blue River', issue: '');
      await open(t);
      await filter(t, 'Blue');
      await tap(t, 'Blue River');
      await filter(t, 'Green');
      expect(find.text('1 hidden'), findsOneWidget);
      await tap(t, 'Select all matches');
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('4.5 MB'), findsOneWidget);
      await tap(t, 'Show selected');
      expect(find.text('Red Sky'), findsNothing);
      expect(find.byType(Checkbox), findsNWidgets(3));
      await tap(t, 'Back to results');
      await tap(t, 'Review');
      await filter(t, 'River');
      await tap(t, 'Connections');
      expect(find.text('Send 3 selected books'), findsOneWidget);
      await tap(t, 'Files');
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Green',
      );
      expect(find.text('3 selected'), findsOneWidget);
      await tap(t, 'Deselect matches');
      expect(find.text('1 selected'), findsOneWidget);
      await tap(t, 'Review');
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'River',
      );
      await tap(t, 'Use suggested');
      expect(manager.label(first).series, 'The Blue River');
      await tap(t, 'Files');
      await tap(t, 'Show selected');
      expect(find.text('The Blue River'), findsOneWidget);
      await t.tap(find.byTooltip('Clear selection'));
      await t.pumpAndSettle();
      expect(find.byType(Checkbox), findsNWidgets(2));
      expect(find.text('Show selected'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'file edit starts with the active title and Review compares a proposal',
    (t) async {
      final f = add('Willow');
      manager.pending[f.stamp] = (series: 'Willow Bridge', issue: '');
      await open(t);
      expect(find.text('Suggestion in Review'), findsOneWidget);
      await t.tap(find.byTooltip('Edit title'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<TextField>(
              find
                  .descendant(
                    of: find.byType(AlertDialog),
                    matching: find.byType(TextField),
                  )
                  .first,
            )
            .controller!
            .text,
        'Willow',
      );
      await tap(t, 'Cancel');
      await tap(t, 'Review');
      expect(find.text('Current  ·  Willow'), findsOneWidget);
      expect(find.text('Suggested  ·  Willow Bridge'), findsOneWidget);
      expect(find.textContaining('Series title'), findsOneWidget);
      expect(
        find.textContaining('1 checked (including 1 awaiting a decision)'),
        findsOneWidget,
      );
      await tap(t, 'Keep current');
      expect(manager.approved, isEmpty);
      expect(manager.reviewed, contains(f.stamp));
      expect(find.text('1 checked  ·  0 unchecked'), findsOneWidget);
      expect(find.text('All available titles checked'), findsOneWidget);
    },
  );

  testWidgets(
    'Review counts next batches of 12, 12 and 1 with no unwanted edits',
    (t) async {
      for (var i = 0; i < 25; i++) {
        add('Volume-${String.fromCharCode(65 + i)}');
      }
      manager.method = TitleMethod.paste;
      await open(t);
      await tap(t, 'Review');
      for (final remaining in [25, 13, 1]) {
        final batch = manager.unreviewed;
        expect(manager.uncheckedCount, remaining);
        await tap(t, remaining == 1 ? 'Check 1 title' : 'Check next 12 titles');
        await t.enterText(
          find.widgetWithText(TextField, 'Paste reply'),
          jsonEncode([
            for (final (i, f) in batch.indexed)
              {'id': i, 'series': f.guess.series, 'issue': f.guess.issue},
          ]),
        );
        await tap(t, 'Review reply');
        expect(find.textContaining('No changes suggested'), findsOneWidget);
      }
      expect(manager.uncheckedCount, 0);
      expect(manager.pending, isEmpty);
      expect(find.textContaining('25 checked'), findsOneWidget);
      expect(find.text('All available titles checked'), findsOneWidget);
    },
  );

  testWidgets('Short Review keeps its next actions fully visible', (t) async {
    for (var i = 0; i < 9; i++) {
      add('Sample v$i');
    }
    await open(t, size: const Size(520, 360));
    await tap(t, 'Review');
    expect(find.text('Check all 9 titles').hitTestable(), findsOneWidget);
    final browse = find.widgetWithText(FilledButton, 'Browse files');
    expect(t.getRect(browse).bottom, lessThanOrEqualTo(348));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Review adapts to a short window and keeps the proposal accessible',
    (t) async {
      final book = add('One');
      manager.pending[book.stamp] = (
        series: 'An Evening in the Park',
        issue: '',
      );
      add('Two');
      manager.reviewed.add(add('Three').stamp);
      manager.automatic = true;
      manager.pauseAutomatic();
      await open(t, size: const Size(360, 580), scale: 1.3);
      await tap(t, 'Review');
      expect(find.text('Check 1 title'), findsOneWidget);
      expect(
        find.text(
          '2 checked (including 1 awaiting a decision)  ·  1 unchecked',
        ),
        findsOneWidget,
      );
      expect(find.text('Keep current'), findsOneWidget);
      expect(find.text('Use suggested'), findsOneWidget);
      t.view.physicalSize = const Size(760, 380);
      await t.pumpAndSettle();
      expect(find.text('Use suggested'), findsOneWidget);
      await tap(t, 'Use suggested');
      expect(manager.label(book).series, 'An Evening in the Park');
      expect(find.text('2 checked  ·  1 unchecked'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'compact controls keep the next batch and transfer actions visible at large type',
    (t) async {
      for (var i = 0; i < 30; i++) {
        add('Series v$i');
      }
      await open(t, size: const Size(375, 670), scale: 1.4);
      await tap(t, 'Select all matches');
      expect(find.text('Add to Mana Reader'), findsOneWidget);
      expect(find.text('Send to device'), findsOneWidget);
      await tap(t, 'Review');
      expect(find.text('Check all 30 titles'), findsOneWidget);
      await tap(t, 'Files');
      await tap(t, 'Show selected');
      expect(find.text('30 selected'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Files and Review keep independent scroll positions across tabs',
    (t) async {
      for (var i = 0; i < 45; i++) {
        final f = add('Series v$i');
        manager.pending[f.stamp] = (series: 'The Series', issue: f.guess.issue);
      }
      await open(t);
      double position() =>
          t.widget<ListView>(find.byType(ListView)).controller!.offset;
      await t.drag(find.byType(ListView), const Offset(0, -390));
      await t.pumpAndSettle();
      final files = position();
      expect(files, greaterThan(0));
      await tap(t, 'Review');
      expect(position(), 0);
      await t.drag(find.byType(ListView), const Offset(0, -200));
      await t.pumpAndSettle();
      final review = position();
      expect(review, greaterThan(0));
      await tap(t, 'Connections');
      await tap(t, 'Files');
      expect(position(), closeTo(files, 1));
      await tap(t, 'Review');
      expect(position(), closeTo(review, 1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('paused checks stay visible and opening settings needs opt-in', (
    t,
  ) async {
    add('Frost');
    manager.automatic = true;
    manager.pauseAutomatic();
    await open(t);
    expect(
      find.textContaining('Automatic title checks paused'),
      findsOneWidget,
    );
    await tap(t, 'Resume');
    expect(find.text('Suggest titles with'), findsOneWidget);
    await tap(t, 'Cancel');
    expect(manager.automatic, isFalse);
    expect(find.text('Resume'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'offline proposals stay separate from available titles on Review',
    (t) async {
      add('Snow');
      final missing = DesktopFile('Offline.cbz', 1, 1, 'Test');
      manager.pending[missing.stamp] = (series: 'Offline book', issue: '');
      await open(t);
      await tap(t, 'Review');
      expect(find.textContaining('1 pending offline'), findsOneWidget);
      expect(find.text('0 checked  ·  1 unchecked'), findsOneWidget);
      expect(find.text('Check 1 title'), findsOneWidget);
      expect(find.text('Use suggested'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
