import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/reader.dart';
import 'package:path/path.dart' as p;
import 'mac_access_stub.dart';

class _Files extends FilePicker {
  _Files(this.source);
  final File source;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(
      name: p.basename(source.path),
      path: source.path,
      size: source.lengthSync(),
    ),
  ]);
}

void main() {
  late Shelf shelf;
  void setup() {
    shelf = Shelf(Directory.systemTemp.createTempSync('reader-uat-'));
    addTearDown(
      () async =>
          shelf.retrySharingViolation(() => shelf.root.delete(recursive: true)),
    );
  }

  Book volume(
    int number, {
    String series = 'River',
    int pages = 1,
    String? issue,
  }) {
    final dir = Directory(
      p.join(
        shelf.root.path,
        (shelf.books.length + 1).toRadixString(16).padLeft(64, '0'),
      ),
    )..createSync();
    final book = Book(dir, {
      'series': series,
      'issue': issue ?? 'Vol. $number',
      'added': number,
      'name': 'River-$number.txt',
      'count': pages,
      'pages': [
        for (int i = 1; i <= pages; i++) '${textPrefix}Volume $number page $i',
      ],
    });
    File(book.path).writeAsStringSync('Text for volume $number');
    shelf.books.add(book);
    return book;
  }

  Future<void> show(WidgetTester t, Size size) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(ManaReader(shelf));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f.hitTestable());
    await t.pumpAndSettle();
  }

  testWidgets(
    'All four reading filters are reachable on a small phone without horizontal swiping',
    (t) async {
      setup();
      volume(1).data['done'] = true;
      volume(2);
      await show(t, const Size(320, 640));
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final width in [320.0, 390.0, 600.0, 800.0]) {
        t.view.physicalSize = Size(width, 780);
        for (final scale in [1.0, 1.5]) {
          t.platformDispatcher.textScaleFactorTestValue = scale;
          await t.pumpAndSettle();
          for (final status in ['All', 'Unread', 'Reading', 'Finished']) {
            final chip = find.widgetWithText(ChoiceChip, status);
            expect(
              chip.hitTestable(),
              findsOneWidget,
              reason: '$width $scale $status',
            );
          }
          expect(t.takeException(), isNull);
        }
      }
      await tap(t, find.widgetWithText(ChoiceChip, 'Finished'));
      expect(find.textContaining('Vol. 1'), findsOneWidget);
      expect(find.textContaining('Vol. 2'), findsNothing);
    },
  );
  testWidgets(
    'Continue reading identifies the volume and opens its saved page after restart',
    (t) async {
      setup();
      const series =
          'The Very Long Story of Two Friends Who Travel Through the Mountains and Beyond the Stars';
      final book = volume(2, series: series, pages: 5);
      book.data.addAll({'opened': 1, 'index': 3});
      book.save();
      volume(3, series: series).save();
      shelf = Shelf(shelf.root)..load();
      await show(t, const Size(360, 760));
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, scale) in [(320.0, 2.0), (820.0, 1.0), (360.0, 1.0)]) {
        t.view.physicalSize = Size(width, 760);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        final title = find.descendant(
          of: find.byTooltip(book.title),
          matching: find.text(series),
        );
        expect(title.hitTestable(), findsOneWidget);
        for (final label in ['Vol. 2', 'Page 4 of 5']) {
          final text = find.text(label);
          expect(text.hitTestable(), findsOneWidget);
          expect(
            t.renderObject<RenderParagraph>(text).didExceedMaxLines,
            isFalse,
          );
          expect(t.getRect(text).bottom, lessThan(t.getRect(title).top));
        }
        expect(t.takeException(), isNull);
      }
      await tap(t, find.text('Vol. 2'));
      expect(find.text('Volume 2 page 4'), findsOneWidget);
      expect(find.byTooltip('Reading controls'), findsOneWidget);
      expect(find.byTooltip('Dismiss reading tip'), findsNothing);
    },
  );
  testWidgets(
    'The direction tip is shown once per library and direction is saved per book',
    (t) async {
      setup();
      final first = volume(1, series: 'Moon', issue: '', pages: 3)..save();
      final other = volume(2, series: 'Sun', issue: '', pages: 3)..save();
      await show(t, const Size(320, 680));
      await tap(t, find.text(first.title));
      final close = find.byTooltip('Dismiss reading tip');
      expect(find.textContaining('Tap “Left to right”'), findsOneWidget);
      expect(find.byTooltip('Set this page as cover'), findsOneWidget);
      await tap(t, find.text('Left to right'));
      expect(find.textContaining('Tap “Right to left”'), findsOneWidget);
      expect(first.rtl, isTrue);
      await tap(t, close);
      expect(close, findsNothing);
      await tap(t, find.byType(BackButton));
      await t.pumpWidget(const SizedBox.shrink());
      shelf = Shelf(shelf.root)..load();
      await t.pumpWidget(ManaReader(shelf));
      await t.pumpAndSettle();
      await tap(t, find.byIcon(Icons.play_circle_fill_rounded));
      expect(find.text('Right to left'), findsOneWidget);
      expect(close, findsNothing);
      await tap(t, find.byType(BackButton));
      await tap(t, find.text(other.title));
      expect(find.text('Left to right'), findsOneWidget);
      expect(close, findsNothing);
    },
  );
  testWidgets(
    'A vertical strip or single page does not use up the direction tip',
    (t) async {
      setup();
      final strip = volume(1, series: 'Strip', issue: '', pages: 3);
      strip.data['mana'] = {
        'scrolled': true,
        'pages': [
          for (var i = 0; i < strip.count; i++) {'width': 400, 'height': 600},
        ],
      };
      final page = volume(2, series: 'Poster', issue: '');
      final comic = volume(3, series: 'Comic', issue: '', pages: 2);
      comic.data['rtl'] = true;
      await show(t, const Size(860, 780));
      for (final book in [strip, page]) {
        await tap(t, find.text(book.title));
        expect(find.byTooltip('Dismiss reading tip'), findsNothing);
        if (book.scrolled) expect(find.text('Left to right'), findsNothing);
        await tap(t, find.byType(BackButton));
      }
      await tap(t, find.text(comic.title));
      expect(find.textContaining('Tap “Right to left”'), findsOneWidget);
    },
  );
  testWidgets(
    'Finish and rate a volume, continue into the consecutive volume, then stop',
    (t) async {
      setup();
      final first = volume(1);
      final second = volume(2);
      await show(t, const Size(390, 780));
      await tap(t, find.text('River'));
      await tap(t, find.text(first.title));
      await tap(t, find.text('Finish'));
      expect(first.done, isTrue);
      await tap(t, find.byTooltip('4 stars'));
      await tap(t, find.text('Read next · Vol. 2'));
      expect(first.stars, 4);
      expect(t.widget<Reader>(find.byType(Reader)).book, second);
      await tap(t, find.text('Finish'));
      expect(find.textContaining('Read next'), findsNothing);
      await tap(t, find.text('Done'));
      expect(second.done, isTrue);
      expect(shelf.books, hasLength(2));
      expect(
        (Shelf(
          shelf.root,
        )..load()).books.singleWhere((b) => b.issue == 'Vol. 1').stars,
        4,
      );
    },
  );
  test(
    'Next volume skips gaps, ambiguous sequences, competing editions and completed books',
    () {
      setup();
      final first = volume(1), second = volume(2);
      expect(
        nextInSeries(first, [
          first,
          volume(3),
          volume(2, series: 'Rain'),
          volume(2, issue: 'Ch. 2'),
        ]),
        isNull,
      );
      expect(nextInSeries(first, [first, second]), second);
      expect(nextInSeries(first, [first, second, volume(2)]), isNull);
      expect(
        nextInSeries(first, [first, second, volume(1, issue: 'Vol. 1.5')]),
        isNull,
      );
      second.data['done'] = true;
      expect(nextInSeries(first, [first, second]), isNull);
    },
  );
  test('Whole-number decimal labels work in both directions', () {
    setup();
    final first = volume(1, issue: '#1');
    final second = volume(2, issue: '#2.0');
    final third = volume(3, issue: '#3');
    expect(nextInSeries(first, shelf.books), second);
    expect(nextInSeries(second, shelf.books), third);
  });
  test('Only a bonus chapter between consecutive volumes blocks Read next', () {
    setup();
    final first = volume(1), second = volume(2), third = volume(3);
    final bonus = volume(1, issue: 'Vol. 1.5');
    volume(3, issue: 'Vol. 3.5');
    expect(nextInSeries(first, shelf.books), isNull);
    expect(nextInSeries(bonus, shelf.books), isNull);
    expect(nextInSeries(second, shelf.books), third);
  });
  test(
    'Read next respects SE markers without requiring matching subtitles',
    () {
      setup();
      final first = volume(1, issue: identify('River 1 - SE01.cbz').issue);
      final otherSeason = volume(
        2,
        issue: identify('River 2 - SE02.cbz').issue,
      );
      final unmarked = volume(2, issue: '#2');
      expect(nextInSeries(first, [first, otherSeason]), isNull);
      expect(nextInSeries(first, [first, unmarked]), isNull);
      final second = volume(2, issue: identify('River 2 - SE01.cbz').issue);
      expect(nextInSeries(first, shelf.books), second);
      final dawn = volume(1, issue: 'Vol. 1 · Dawn');
      final dusk = volume(2, issue: 'Vol. 2 · Dusk');
      expect(nextInSeries(dawn, shelf.books), dusk);
    },
  );
  testWidgets(
    'A duplicate linked file keeps the current library filter',
    (t) async {
      stubMacAccess(t);
      setup();
      final first = volume(1);
      final file = File(p.join(shelf.root.path, first.name))
        ..writeAsStringSync('Volume 1');
      first.data['linkedPath'] = file.path;
      FilePicker.platform = _Files(file);
      await show(t, const Size(1130, 790));
      await tap(t, find.widgetWithText(ChoiceChip, 'Unread'));
      await t.enterText(find.byType(EditableText), 'River');
      await t.pumpAndSettle();
      await tap(t, find.text('Add books'));
      await tap(t, find.text('Choose files'));
      await tap(t, find.text('Add book'));
      expect(find.textContaining('1 already in your library'), findsOneWidget);
      await tap(t, find.text('Done'));
      expect(
        t.widget<EditableText>(find.byType(EditableText)).controller.text,
        'River',
      );
      expect(
        t
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Unread'))
            .selected,
        isTrue,
      );
      expect(shelf.books.single, first);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );
  testWidgets(
    'Canceling the selected file preview keeps search, status and series',
    (t) async {
      stubMacAccess(t);
      setup();
      volume(1);
      volume(2);
      final file = File(p.join(shelf.root.path, 'Another.txt'))
        ..writeAsStringSync('New title');
      FilePicker.platform = _Files(file);
      await show(t, const Size(1130, 790));
      await tap(t, find.text('River'));
      await tap(t, find.widgetWithText(ChoiceChip, 'Unread'));
      await t.enterText(find.byType(EditableText), 'River');
      await t.pumpAndSettle();
      await tap(t, find.text('Add books'));
      await tap(t, find.text('Choose files'));
      expect(find.text('Another.txt'), findsOneWidget);
      await tap(t, find.text('Cancel'));
      expect(find.byType(BackButton), findsOneWidget);
      expect(
        t.widget<EditableText>(find.byType(EditableText)).controller.text,
        'River',
      );
      expect(
        t
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Unread'))
            .selected,
        isTrue,
      );
      expect(shelf.books, hasLength(2));
    },
  );
}
