import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/main.dart';
import 'package:mana_reader/transfer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

class LocalNetwork extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Shelf shelf;
  setUp(() {
    shelf = Shelf(Directory.systemTemp.createTempSync('mana-test'))..load();
  });
  tearDown(() => shelf.root.deleteSync(recursive: true));
  test('clean names and preserve fractional chapters', () {
    expect(identify('123456_(C99) [Creator] Example Story 02 [English].zip'), (
      series: 'Example Story',
      issue: '#2',
    ));
    expect(
      identify('1234567  [Name] C101 Summer Book.cbz').series,
      'C101 Summer Book',
    );
    expect(identify('123456 [Team].zip').series, '123456');
    expect(identify('Example 180 - SE01 (2023) (Digital).cbz'), (
      series: 'Example',
      issue: '#180 · SE01',
    ));
    expect(identify('[Team] Moon_River_v02_c003.5 (Digital).cbz'), (
      series: 'Moon River',
      issue: 'Vol. 2 · Ch. 3.5',
    ));
    expect(identify('Night-Walk 012.cbz').issue, '#12');
    expect(identify('Year 2024.pdf').series, 'Year 2024');
  });
  final png = File(
    'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
  ).readAsBytesSync();
  Book volume(String name) {
    final book = Book(shelf.root.createTempSync(), {
      'name': '$name.cbz',
      'series': name,
      'issue': '',
      'added': 1,
    });
    book.cover.writeAsBytesSync(png);
    return book;
  }

  final zip = ZipEncoder().encode(
    Archive()
      ..addFile(ArchiveFile.bytes('10.png', png))
      ..addFile(ArchiveFile.bytes('2.png', png))
      ..addFile(
        ArchiveFile.string(
          'ComicInfo.xml',
          '<ComicInfo><Series>Night</Series><Number>7</Number></ComicInfo>',
        ),
      ),
  );
  test(
    'import, metadata, numeric sort, duplicate detection and restart',
    () async {
      final b = (await shelf.add('junk.cbz', Stream.value(zip)))!;
      expect(b.title, 'Night  #7');
      expect(b.data['pages'], ['2.png', '10.png']);
      expect(b.cover.existsSync(), true);
      expect(await shelf.add('other.zip', Stream.value(zip)), isNull);
      b.data['index'] = 1;
      b.save();
      expect((Shelf(shelf.root)..load()).books.single.index, 1);
    },
  );
  test('invalid archive is cleaned up', () async {
    await expectLater(
      shelf.add('oops.cbz', Stream.value([0, 1])),
      throwsA(anything),
    );
    expect(shelf.root.listSync(), isEmpty);
  });
  testWidgets('tablet library and transfer action', (t) async {
    await t.pumpWidget(ManaReader(shelf));
    expect(find.text('Add books'), findsOneWidget);
    expect(find.text('Receive over Wi-Fi'), findsOneWidget);
  });
  testWidgets(
    'Windows can start in Mana Server and return to the same library',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1280, 800);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(ManaReader(shelf, startInManaServer: true));
      await t.pumpAndSettle();
      final desktop = t.widget<DesktopManager>(find.byType(DesktopManager));
      expect(find.text('Start your library'), findsNothing);
      expect(desktop.shelf, same(shelf));
      desktop.shelf.books.add(volume('River'));
      await t.tap(find.text('Back to Mana Reader'));
      await t.pumpAndSettle();
      expect(find.text('River'), findsOneWidget);
      expect(find.text('Connections'), findsNothing);
      await t.tap(find.text('Mana Server'));
      await t.pumpAndSettle();
      expect(
        t.widget<DesktopManager>(find.byType(DesktopManager)).manager,
        same(desktop.manager),
      );
      desktop.shelf.books.single.data['series'] = 'Moon River';
      await t.tap(find.text('Back to Mana Reader'));
      await t.pumpAndSettle();
      expect(find.text('Moon River'), findsOneWidget);
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows shows one Mana Server launcher and receives through Add books',
    (t) async {
      shelf.books.add(volume('River'));
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(480, 760);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(ManaReader(shelf));
      expect(find.text('Mana Server').hitTestable(), findsOneWidget);
      expect(find.byIcon(Icons.wifi_rounded), findsNothing);
      t.view.physicalSize = const Size(320, 640);
      await t.pumpAndSettle();
      expect(find.byTooltip('Open Mana Server').hitTestable(), findsOneWidget);
      await t.tap(find.byTooltip('More tools'));
      await t.pumpAndSettle();
      expect(find.text('Mana Server'), findsNothing);
      expect(find.text('Connections'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Add books'));
      await t.pumpAndSettle();
      expect(find.text('Receive over Wi-Fi'), findsOneWidget);
      expect(find.text('Connections'), findsNothing);
      expect(t.takeException(), isNull);
    },
    skip: !Platform.isWindows,
  );
  testWidgets('group mismatched books from the shelf', (t) async {
    shelf.books.addAll([volume('River'), volume('Rvr')]);
    await t.pumpWidget(ManaReader(shelf));
    await t.longPress(find.byType(Image).first);
    await t.pumpAndSettle();
    await t.tap(find.byType(Image).last);
    await t.pumpAndSettle();
    await t.tap(find.text('Group into series'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), 'Moon River');
    await t.tap(find.text('Save series'));
    await t.pumpAndSettle();
    expect(shelf.books.map((b) => b.series), everyElement('Moon River'));
  });
  test('upload over loopback requires session code', () async {
    final receiver = Receiver(shelf, (_) {});
    final url = await receiver.start(InternetAddress.loopbackIPv4);
    final client = LocalNetwork().createHttpClient(null);
    try {
      for (final code in ['wrong', receiver.code]) {
        final r = await client.postUrl(Uri.parse(url));
        r.headers.set('x-code', code);
        r.headers.set('x-file', 'test.cbz');
        r.contentLength = zip.length;
        r.add(zip);
        final res = await r.close();
        final msg = await res.transform(utf8.decoder).join();
        expect(res.statusCode, code == 'wrong' ? 403 : 200, reason: msg);
      }
      expect(shelf.books.single.count, 2);
    } finally {
      client.close();
      receiver.stop();
    }
  });
  test('PDF opens and generates a cover', () async {
    // flutter_tester does not link the app's PDFium XCFramework on macOS.
    // Exercise the same native library that ships with the release app.
    if (Platform.isMacOS) {
      final pdfium = File(
        'build/macos/Build/Products/Release/Mana Reader.app/'
        'Contents/Frameworks/PDFium.framework/PDFium',
      ).absolute;
      expect(
        pdfium.existsSync(),
        isTrue,
        reason: 'Build the macOS release app before running PDF tests.',
      );
      Pdfrx.pdfiumModulePath = pdfium.path;
    }
    Pdfrx.cacheDirectoryPath = shelf.root.path;
    await pdfrxFlutterInitialize();
    final pdf = StringBuffer('%PDF-1.4\n');
    final offsets = <int>[];
    for (final body in [
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 360] /Resources << >> >>',
    ]) {
      offsets.add(pdf.length);
      pdf.writeln('${offsets.length} 0 obj\n$body\nendobj');
    }
    final xref = pdf.length;
    pdf.writeln('xref\n0 4\n0000000000 65535 f ');
    for (final n in offsets) {
      pdf.writeln('${n.toString().padLeft(10, '0')} 00000 n ');
    }
    pdf.writeln('trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
    final b = (await shelf.add(
      'book.pdf',
      Stream.value(ascii.encode(pdf.toString())),
    ))!;
    expect(b.count, 1);
    expect(b.cover.lengthSync(), greaterThan(100));
  });
}
