import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/brand.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/organizer.dart';
import 'package:mana_reader/review_labels.dart';
import 'package:path/path.dart' as p;

const _root = String.fromEnvironment('MANA_TEST_ROOT');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group(
    'Local title review',
    () {
      late List<DesktopFile> all, chapters;
      late Directory workspace;
      late Manager manager;
      setUpAll(() {
        // Exercise real, padded chapter numbers and tags. Never copy page data.
        all = discover([_root]).files;
        chapters = all
            .where((f) {
              final labels = reviewFilename(f.filename);
              return labels == f.guess &&
                  RegExp(r'^#\d+$').hasMatch(labels.issue) &&
                  !needsLocalModel(f.filename, labels) &&
                  f.filename.startsWith(
                    '${labels.series} ${labels.issue.substring(1).padLeft(3, '0')} ',
                  );
            })
            .take(40)
            .toList();
        expect(
          chapters.length,
          40,
          reason: 'Choose a library with numbered chapters.',
        );
      });
      setUp(() {
        workspace = Directory.systemTemp.createTempSync('mana-title-check-');
        manager = Manager(workspace)..files = chapters.toList();
      });
      tearDown(() {
        manager.dispose();
        workspace.deleteSync(recursive: true);
      });

      test(
        'old and incoming proposals cannot repeat the chapter in the series',
        () {
          final f = chapters.first;
          final issue = f.guess.issue;
          final repeated =
              '${f.guess.series} ${issue.substring(1).padLeft(3, '0')}';
          final other = chapters[1];
          final approved = chapters[2];
          manager.pending[f.stamp] = (series: repeated, issue: issue);
          manager.pending[other.stamp] = (
            series: other.guess.series,
            issue: other.guess.issue.substring(1),
          );
          manager.approved[approved.stamp] = approved.guess;
          manager.save();
          final again = Manager(workspace);
          addTearDown(again.dispose);
          expect(again.pending.keys, [other.stamp]);
          expect(again.reviewed, contains(f.stamp));
          expect(again.approved, manager.approved);
          again.applyReply(
            [f],
            jsonEncode([
              {'id': 0, 'series': repeated, 'issue': issue},
            ]),
          );
          expect(again.pending.keys, [other.stamp]);
          expect(again.label(f), f.guess);
          expect(repeatsIssue(f.guess, (series: repeated, issue: '')), isFalse);
          expect(repeatsIssue(f.guess, f.guess), isFalse);
        },
      );

      test(
        'automatic scans finish the backlog once and preserve decisions',
        () async {
          manager.roots.add(_root);
          manager.reviewed.addAll(
            all.where((f) => !chapters.contains(f)).map((f) => f.stamp),
          );
          final hidden = chapters.first,
              approved = chapters[1],
              waiting = chapters[2];
          manager.setPrivacy([hidden.path], private: true);
          manager.resolve(approved, approved.guess);
          manager.pending[waiting.stamp] = (
            series: waiting.guess.series,
            issue: waiting.guess.issue.substring(1),
          );
          manager.automatic = true;
          var starts = 0;
          manager.addListener(() {
            if (manager.reviewing && manager.titlesChecked == 0) starts++;
          });
          await manager.scan();
          expect(manager.reviewError, isNull);
          expect(manager.uncheckedCount, 0);
          expect(manager.titlesChecked, chapters.length - 3);
          expect(manager.titlesChecked, manager.titlesTotal);
          expect(manager.reviewed, isNot(contains(hidden.stamp)));
          expect(manager.pending.keys, [waiting.stamp]);
          expect(manager.approved[approved.stamp], approved.guess);
          await manager.scan();
          expect(starts, 1);
        },
      );

      test(
        'pause, reopen and continue across batch boundaries without rechecking',
        () async {
          manager.addListener(() {
            if (manager.titlesChecked == batchSize) manager.pauseTitleCheck();
          });
          await manager.reviewLocal();
          expect(manager.reviewed.length, batchSize);
          expect(manager.reviewError, isNull);
          expect(manager.reviewResult, contains('Paused'));
          final again = Manager(workspace)..files = chapters.toList();
          addTearDown(again.dispose);
          await again.reviewLocal();
          expect(again.titlesTotal, chapters.length - batchSize);
          expect(again.uncheckedCount, 0);
          expect(again.pending, isEmpty);
          expect(again.reviewed.length, chapters.length);
          expect(again.reviewError, isNull);
        },
      );

      test(
        'a selection larger than 12 respects private and approved books and new edits',
        () async {
          final selection = chapters.take(32).toList();
          final hidden = selection.last;
          final matched = selection[26];
          final first = selection.first;
          manager.resolve(first, first.guess);
          final run = manager.reviewLocal(selection: selection);
          expect(manager.reviewing, isTrue);
          expect(manager.busy, isFalse);
          await manager.reviewLocal();
          manager.setPrivacy([hidden.path], private: true);
          manager.resolve(matched, matched.guess);
          await run;
          expect(
            manager.approved.keys,
            containsAll([first.stamp, matched.stamp]),
          );
          expect(manager.reviewed, isNot(contains(hidden.stamp)));
          expect(manager.uncheckedCount, chapters.length - selection.length);
          expect(manager.titlesChecked, selection.length - 3);
          expect(manager.pending, isEmpty);
          expect(manager.reviewError, isNull);
        },
      );

      test(
        'failed save rolls back the batch and leaves a retryable queue',
        () async {
          final obstruction = Directory('${manager.settings.path}.new')
            ..createSync();
          await manager.reviewLocal();
          expect(manager.reviewed, isEmpty);
          expect(manager.reviewError, contains('save'));
          obstruction.deleteSync();
          await manager.reviewLocal();
          expect(manager.reviewError, isNull);
          expect(manager.uncheckedCount, 0);
        },
      );

      test(
        'another provider cannot run automatically or bypass the batch limit',
        () async {
          manager.method = TitleMethod.paste;
          await manager.reviewLocal();
          expect(manager.reviewed, isEmpty);
          expect(manager.unreviewed.length, batchSize);
        },
      );

      for (final width in [375.0, 1280.0]) {
        testWidgets(
          'Review shows progress and lets you pause from Files at $width',
          (t) async {
            t.view.devicePixelRatio = 1;
            t.view.physicalSize = Size(width, 730);
            addTearDown(t.view.resetPhysicalSize);
            addTearDown(t.view.resetDevicePixelRatio);
            await t.pumpWidget(
              MaterialApp(
                theme: readerTheme,
                home: DesktopManager(manager, Shelf(workspace)),
              ),
            );
            await t.pumpAndSettle();
            await t.tap(find.text('Review').last);
            await t.pumpAndSettle();
            await t.tap(find.text('Check all 40 titles'));
            await t.pump();
            expect(
              find.textContaining('Checking titles on this PC'),
              findsOneWidget,
            );
            await t.tap(find.text('Files').last);
            await t.pump();
            expect(find.byTooltip('Pause title check'), findsOneWidget);
            await t.tap(find.text('Pause'));
            await t.pumpAndSettle();
            expect(manager.reviewing, isFalse);
            expect(manager.uncheckedCount, greaterThan(0));
            await t.tap(find.text('Review').last);
            await t.pumpAndSettle();
            expect(find.textContaining('Paused after'), findsOneWidget);
            await t.tap(
              find.text('Check all ${manager.uncheckedCount} titles'),
            );
            await t.pumpAndSettle();
            expect(manager.uncheckedCount, 0);
            expect(find.text('All available titles checked'), findsOneWidget);
            expect(t.takeException(), isNull);
          },
        );
      }
    },
    skip: _root.isEmpty || !p.isAbsolute(_root)
        ? 'Set MANA_TEST_ROOT to a real local manga folder.'
        : false,
  );
}
