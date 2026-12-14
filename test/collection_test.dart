import 'dart:io';
import 'dart:convert';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class SourceBook extends Book {
  SourceBook(this.file, Scan result)
    : super(file.parent, {
        'name': p.basename(file.path),
        'pages': result.pages,
        'count': result.pages.length,
      });
  final File file;
  @override
  String get path => file.path;
}

void main() {
  const folder = String.fromEnvironment('COLLECTION');
  if (folder.isEmpty) {
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  final files =
      Directory(folder)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where(
            (f) => ['.cbz', '.zip'].contains(p.extension(f.path).toLowerCase()),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  test('index and decode covers', () async {
    const stride = int.fromEnvironment('STRIDE', defaultValue: 1);
    final log = File('build/${p.basename(folder)}.jsonl').openWrite();
    int errors = 0;
    try {
      for (final (i, f) in files.indexed) {
        final row = <String, dynamic>{
          'file': p.relative(f.path, from: folder),
          'size': f.lengthSync(),
        };
        try {
          final result = scan(f.path);
          final label = identify(p.basename(f.path), result.metadata);
          row.addAll({
            'series': label.series,
            'issue': label.issue,
            'pages': result.pages.length,
            'meta': result.metadata != null,
            'first': result.pages.first,
            'last': result.pages.last,
          });
          if (i % stride == 0) {
            final image = await SourceBook(f, result).page(0, 420);
            image.dispose();
            row['decoded'] = true;
          }
        } catch (e) {
          row['error'] = e.toString();
          errors++;
        }
        log.writeln(jsonEncode(row));
        if (i % 25 == 0) {
          await log.flush();
          stdout.writeln('$i / ${files.length}');
        }
      }
    } finally {
      await log.close();
    }
    expect(errors, 0);
  }, timeout: const Timeout(Duration(minutes: 40)));
  test(
    'import representative books, render and resume',
    () async {
      final lengths = {for (final f in files) f: f.lengthSync()};
      final sorted = files.toList()
        ..sort((a, b) => lengths[a]!.compareTo(lengths[b]!));
      final samples = {
        sorted.first,
        sorted.lastWhere(
          (f) => f.lengthSync() <= 1073741824,
          orElse: () => sorted.last,
        ),
        sorted[sorted.length ~/ 2],
        for (final ext in ['.zip', '.cbz'])
          ...sorted
              .where(
                (f) =>
                    p.extension(f.path).toLowerCase() == ext &&
                    f.lengthSync() > 2000000,
              )
              .take(1),
        for (final depth in {for (final f in files) p.split(f.path).length})
          ...files
              .where(
                (f) =>
                    p.split(f.path).length == depth &&
                    f.lengthSync() > 3000000 &&
                    f.lengthSync() < 50000000,
              )
              .take(1),
        ...const String.fromEnvironment('SAMPLES')
            .split('|')
            .where((s) => s.isNotEmpty)
            .map(
              (s) => files
                  .where((f) => p.basename(f.path).startsWith(s))
                  .firstOrNull,
            )
            .nonNulls,
      };
      final temp = Directory.systemTemp.createTempSync('mana-check-');
      try {
        final shelf = Shelf(temp)..load();
        for (final f in samples) {
          final b = await shelf.add(p.basename(f.path), f.openRead());
          if (b == null) {
            continue;
          }
          for (final i in {0, b.count ~/ 2, b.count - 1}) {
            final img = await b.page(i, 1800);
            expect(img.height, greaterThan(0));
            img.dispose();
          }
          b.data['index'] = b.count ~/ 2;
          b.save();
          stdout.writeln('${f.lengthSync()} bytes, ${b.count} pages');
        }
        expect(await shelf.add('renamed.cbz', sorted.first.openRead()), isNull);
        final restored = Shelf(temp)..load();
        expect(restored.books.length, shelf.books.length);
        expect(restored.books, isNotEmpty);
        for (final b in restored.books) {
          expect(b.index, b.count ~/ 2);
        }
      } finally {
        await Shelf(
          temp,
        ).retrySharingViolation(() => temp.delete(recursive: true));
      }
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
  testWidgets('search and group the complete filename list', (t) async {
    final root = Directory.systemTemp.createTempSync('mana-names-');
    addTearDown(() => root.deleteSync());
    final shelf = Shelf(root);
    final labels = <String>{};
    final ids = RegExp(r'^\d{5,}[_ ]+');
    var prefixed = 0, retained = 0;
    for (final (n, f) in files.indexed) {
      final name = p.basename(f.path);
      final label = identify(name);
      expect(label.series.trim(), isNotEmpty);
      if (ids.hasMatch(name)) {
        prefixed++;
        if (ids.hasMatch(label.series)) {
          retained++;
        }
      }
      labels.add(keyFor(label.series));
      shelf.books.add(
        Book(Directory(p.join(root.path, '$n')), {
          'series': label.series,
          'issue': label.issue,
          'name': name,
          'count': 1,
          'added': n,
        }),
      );
    }
    stdout.writeln(
      'Files ${files.length}, filename groups ${labels.length}, ID prefixes $prefixed, retained $retained',
    );
    await t.pumpWidget(ManaReader(shelf));
    await t.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(SearchBar),
      matching: find.byType(EditableText),
    );
    await t.enterText(field, 'nonexistent-mana-test-93a744');
    await t.pumpAndSettle();
    expect(find.text('No books match this search or filter.'), findsOneWidget);
    await t.enterText(field, shelf.books.first.name);
    await t.pumpAndSettle();
    expect(find.byType(Image), findsWidgets);
  });
  test('detect same-size duplicates by file content', () async {
    final bySize = <int, List<File>>{};
    for (final f in files) {
      final size = f.lengthSync();
      if (size < 10000000) {
        bySize.putIfAbsent(size, () => []).add(f);
      }
    }
    final pairs = bySize.values.where((g) => g.length > 1).take(5);
    final root = Directory.systemTemp.createTempSync('mana-duplicate-test-');
    final shelf = Shelf(root)..load();
    try {
      int skipped = 0, total = 0;
      for (final group in pairs) {
        final first = await shelf.add(
          p.basename(group.first.path),
          group.first.openRead(),
        );
        for (final next in group.skip(1)) {
          final identical = listEquals(
            await group.first.readAsBytes(),
            await next.readAsBytes(),
          );
          final added = await shelf.add(p.basename(next.path), next.openRead());
          if (first != null) {
            expect(added == null, identical);
          }
          total++;
          if (added == null) {
            skipped++;
          }
        }
      }
      stdout.writeln('Additional files $total, skipped $skipped');
    } finally {
      await shelf.retrySharingViolation(() => root.delete(recursive: true));
    }
  });
  testWidgets('read from shelf and resume after swipe', (t) async {
    final root = Directory.systemTemp.createTempSync('mana-reader-ui-');
    final shelf = Shelf(root)..load();
    addTearDown(
      () => shelf.retrySharingViolation(() => root.delete(recursive: true)),
    );
    final f = files.firstWhere(
      (f) => f.lengthSync() > 3000000 && f.lengthSync() < 20000000,
    );
    final b = (await t.runAsync(
      () => shelf.add(p.basename(f.path), f.openRead()),
    ))!;
    expect(b.count, greaterThan(1));
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    await t.runAsync(
      () => precacheImage(FileImage(b.cover), t.element(find.byType(Scaffold))),
    );
    await t.pumpWidget(ManaReader(shelf));
    await t.tap(find.byType(Image).first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(Reader), findsOneWidget);
    for (
      int i = 0;
      i < 60 &&
          find
              .descendant(
                of: find.byType(Sheet),
                matching: find.byType(RawImage),
              )
              .evaluate()
              .isEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await t.pump();
    }
    expect(
      find.descendant(of: find.byType(Sheet), matching: find.byType(RawImage)),
      findsWidgets,
    );
    await t.drag(find.byType(PageView), const Offset(-240, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(b.index, 1);
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('CONTINUE READING'), findsOneWidget);
    expect((Shelf(root)..load()).books.single.index, 1);
    await t.pumpWidget(const SizedBox.shrink());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
  });
}
