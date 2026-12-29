import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/comic_feed.dart';
import 'package:mana_reader/document_reader.dart';
import 'package:mana_reader/feed_download.dart';
import 'package:mana_reader/folder_import.dart';
import 'package:mana_reader/folder_dialog.dart';
import 'package:mana_reader/formats.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/remote.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

Uint8List _palmDoc() {
  final text = ascii.encode('PalmDOC sample');
  final data = ByteData(112 + text.length)
    ..setUint16(76, 2)
    ..setUint32(78, 96)
    ..setUint32(86, 112)
    ..setUint16(96, 1)
    ..setUint32(100, text.length)
    ..setUint16(104, 1)
    ..setUint16(106, 4096);
  return data.buffer.asUint8List()
    ..setAll(0, ascii.encode('An old book'))
    ..setAll(60, ascii.encode('TEXtREAd'))
    ..setAll(112, text);
}

const _dot =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
List<int> _umd(String text) {
  List<int> utf16(String s) => [
    for (final c in s.codeUnits) ...[c & 255, c >> 8],
  ];
  List<int> size(int n) => [n & 255, n >> 8 & 255, n >> 16 & 255, n >> 24];
  List<int> record(List<int> data) => [
    36,
    1,
    2,
    3,
    4,
    ...size(9 + data.length),
    ...data,
  ];
  final title = utf16('Paper Crane'), raw = utf16(text);
  return [
    0xde,
    0x9a,
    0x9b,
    0x89,
    35,
    1,
    0,
    0,
    8,
    1,
    0,
    0,
    35,
    2,
    0,
    0,
    5 + title.length,
    ...title,
    35,
    11,
    0,
    0,
    9,
    ...size(raw.length),
    35,
    0x83,
    0,
    1,
    9,
    1,
    2,
    3,
    4,
    ...record([0, 0, 0, 0]),
    35,
    0x84,
    0,
    1,
    9,
    1,
    2,
    3,
    4,
    ...record([2, 65, 0]),
    ...record(zlib.encode(raw.sublist(0, 4))),
    35,
    10,
    0,
    0,
    6,
    0,
    ...record(zlib.encode(raw.sublist(4))),
    35,
    0x81,
    0,
    1,
    9,
    1,
    2,
    3,
    4,
    ...record([1, 2, 3, 4]),
  ];
}

List<int> _mht(String title) => ascii.encode(
  [
    'MIME-Version: 1.0',
    'Content-Type: multipart/related;',
    ' boundary="mana-sections"',
    '',
    '--mana-sections',
    'Content-Location: https://example.org/read.html',
    'Content-Type: text/html; charset=utf-8',
    'Content-Transfer-Encoding: quoted-printable',
    '',
    '<html><head><title>$title</title></head><body>Start=20here=',
    '!<img src=3D"cid:dot"><script>ignored()</script>End</body></html>',
    '--mana-sections',
    'Content-ID: <dot>',
    'Content-Type: image/png',
    'Content-Transfer-Encoding: base64',
    '',
    _dot,
    '--mana-sections--',
    '',
  ].join('\r\n'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, folder;
  late Shelf reader;
  setUp(() {
    root = Directory.systemTemp.createTempSync('mana-formats-');
    folder = root.createTempSync('source-');
    reader = Shelf(root.createTempSync('library-'))..load();
  });
  tearDown(() async {
    await reader.retrySharingViolation(() => root.delete(recursive: true));
  });
  File write(String name, List<int> bytes) =>
      File(p.join(folder.path, name))..writeAsBytesSync(bytes);
  Future<void> render(Book b, int page) async {
    final image = await b.page(page, 320);
    expect(image.width, greaterThan(0));
    image.dispose();
  }

  test(
    'Mana Server, Reader folder picker and browser upload agree on every extension',
    () async {
      final dir = folder.createTempSync('nested-');
      for (final ext in documentExtensions) {
        File(
          p.join(dir.path, 'One${ext.toUpperCase()}'),
        ).writeAsStringSync('a');
        expect(uploadPage, contains(ext));
      }
      write('ignore.exe', [1]);
      final found = discover([folder.path]);
      expect(found.files.length, documentExtensions.length);
      final scan = await scanFolder(folder.path, reader.root);
      expect(
        scan.files.map((f) => f.name),
        unorderedEquals(found.files.map((f) => f.filename)),
      );
    },
  );
  test('Text UMD preserves multiblock UTF-16 and paragraph marks', () async {
    final b = await reader.add(
      'scan.umd',
      Stream.value(_umd('東京\u2029Chapter two 📚')),
    );
    expect(b!.series, 'Paper Crane');
    expect(b.textAt(0), '東京\nChapter two 📚');
    expect(b.cover.existsSync(), isTrue);
  });
  test(
    'Saved pages preserve text, embedded images and titles after reload',
    () async {
      for (final ext in ['mht', 'mhtml']) {
        final b = await reader.add(
          'page.$ext',
          Stream.value(_mht('Saved $ext')),
        );
        expect(b!.series, 'Saved $ext');
        expect(b.count, 3);
        final saved = (Shelf(
          reader.root,
        )..load()).books.firstWhere((v) => v.name == b.name);
        expect(saved.textAt(0), 'Start here!');
        await render(saved, 1);
        saved.releaseText();
        expect(saved.textAt(2), 'End');
        await render(saved, 1);
      }
    },
  );
  test(
    'HTML and Markdown import locally, excluding remote resources and scripts',
    () async {
      final input = utf8.encode(
        '<html><body dir="rtl">Start<script>unsafe()</script><img src="file:///private.png"><img src="https://example.org/secret.png"><img src="data:image/png;base64,$_dot">End</body></html>',
      );
      final html = (await reader.add('hello.htm', Stream.value(input)))!;
      expect(html.rtl, isTrue);
      expect(html.count, 3);
      expect(html.textAt(0), 'Start');
      await render(html, 1);
      final md = await reader.add(
        'story.md',
        Stream.value(utf8.encode('# Story\n\nA **message**')),
      );
      expect(md!.textAt(0), contains('A message'));
    },
  );
  test('Long documents preserve complete Unicode scalars and word order', () {
    final pages = <String>[];
    final text = '${'a' * 1299}📖${'b' * 30000}';
    appendText(pages, text);
    expect(pages.map((s) => s.substring(textPrefix.length)).join(), text);
    for (final page in pages) {
      expect(utf8.decode(utf8.encode(page)), page);
    }
  });
  test(
    'Bad documents fail cleanly and leave no saved book or partial file',
    () async {
      for (final ext in [
        '.mobi',
        '.azw',
        '.azw3',
        '.prc',
        '.fb2',
        '.djvu',
        '.docx',
        '.odt',
        '.chm',
        '.mht',
        '.umd',
        '.rtf',
      ]) {
        await expectLater(
          reader.add('bad$ext', Stream.value([10, 11, 12])),
          throwsA(isA<FormatException>()),
          reason: ext,
        );
      }
      expect(reader.books, isEmpty);
      expect(reader.root.listSync().whereType<Directory>(), isEmpty);
    },
  );
  test(
    'Malformed UMD and oversized documents are rejected before indexing',
    () async {
      final bad = write('broken.umd', _umd('Book')..removeRange(30, 37));
      await expectLater(
        readDocument(bad.path, '.umd'),
        throwsA(isA<FormatException>()),
      );
      final large = write('large.docx', []);
      large.openSync(mode: FileMode.write)
        ..truncateSync((64 << 20) + 1)
        ..closeSync();
      await expectLater(
        readDocument(large.path, '.docx'),
        throwsA(isA<FormatException>()),
      );
    },
  );
  test(
    'Mana Server validates actual feed attachments and rejects HTML error pages',
    () async {
      final feeds = FeedDownloader(
        client: MockClient(
          (req) async => http.Response(
            '<html><body>Read here</body></html>',
            200,
            headers: {'content-type': 'text/html'},
          ),
        ),
      );
      addTearDown(feeds.close);
      Future<File> get(String ext) => feeds.download(
        ComicEntry(
          id: ext,
          title: 'A story',
          enclosure: Uri.parse('https://example.org/a.$ext'),
        ),
        folder,
        'News',
      );
      final file = await get('html');
      expect(
        (await reader.add(p.basename(file.path), file.openRead()))!.textAt(0),
        'Read here',
      );
      await expectLater(get('azw3'), throwsA(isA<FormatException>()));
    },
  );
  test(
    'Komga file recovery handles MIME parameters and book format names',
    () async {
      final mock = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'last': true,
            'content': [
              for (final (idx, type) in [
                'application/x-mobipocket-ebook',
                'TEXT/MARKDOWN; charset=utf-8',
                'AZW3',
                'image/vnd.djvu',
              ].indexed)
                {
                  'id': idx,
                  'name': 'Book $idx',
                  'media': {'mediaType': type},
                },
            ],
          }),
          200,
        ),
      );
      addTearDown(mock.close);
      final remote = Remote(
        Server.komga,
        Uri.parse('https://example.org'),
        '',
        '',
        client: mock,
      );
      final items = await remote.list('0');
      expect(
        items.map((item) => p.extension(item.name)),
        unorderedEquals(['.mobi', '.md', '.azw3', '.djvu']),
      );
    },
  );
  Future<void> roundTrip(Directory input) async {
    final manager = Manager(root.createTempSync('manager-'));
    final server = Receiver(reader, (_) {});
    addTearDown(() {
      server.stop();
      manager.dispose();
    });
    manager.roots.add(input.path);
    await manager.scan();
    expect(manager.files, isNotEmpty);
    final linked = Shelf(root.createTempSync('links-'));
    final report = await importFolder(
      linked,
      await scanFolder(input.path, linked.root),
      link: true,
      cancelled: () => false,
      progress: (_, _) {},
    );
    expect(report.added, manager.files.length);
    final url = Uri.parse(await server.start(InternetAddress.loopbackIPv4));
    for (final file in manager.files) {
      final original = File(file.path);
      final book = linked.books.singleWhere((b) => b.path == original.path);
      await book.openLink();
      expect(book.count, greaterThan(0));
      await render(book, 0);
      book.releaseText();
      expect(book.data['pages'], isNull);
      final result = await sendBook(
        url,
        server.code,
        original,
        file.filename,
        null,
        transport: _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
      );
      expect(result, startsWith('Added'), reason: file.filename);
      final copy = reader.books.first;
      expect(copy.count, book.count);
      final last = copy.count - 1;
      copy.data['index'] = last;
      copy.save();
      final reopened = (Shelf(
        reader.root,
      )..load()).books.singleWhere((b) => b.name == file.filename);
      expect(reopened.index, last);
      expect(
        await File(reopened.path).readAsBytes(),
        orderedEquals(await original.readAsBytes()),
      );
      await render(reopened, last);
      if (djvuExtensions.contains(p.extension(file.path))) {
        await render(reopened, reopened.count ~/ 2);
      } else {
        final illustration = List.generate(
          reopened.count,
          (i) => i,
        ).where((i) => reopened.textAt(i) == null).firstOrNull;
        if (illustration != null) await render(reopened, illustration);
      }
      reopened.releaseText();
    }
  }

  test(
    'Linked and Wi-Fi copies open offline, render illustrations and resume',
    () async {
      write('story.umd', _umd('Story text'));
      write('story.mhtml', _mht('Saved Story'));
      write('story.md', utf8.encode('# Title\n\nNew book'));
      write('story.html', utf8.encode('<html><body>Welcome</body></html>'));
      write('story.rtf', ascii.encode(r'{\rtf1\ansi A new page.}'));
      await roundTrip(folder);
    },
  );
  testWidgets('Reader format help is reachable and returns to Add books', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => chooseSource(c),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Supported files'));
    await t.tap(find.text('Supported files'));
    await t.pumpAndSettle();
    expect(find.textContaining('AZW3'), findsOneWidget);
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    expect(find.text('Add books'), findsOneWidget);
  });
  test('PalmDOC opens from a PRC file with its original metadata', () async {
    final b = await reader.add('paper.prc', Stream.value(_palmDoc()));
    expect(b!.textAt(0), contains('PalmDOC sample'));
    expect(b.series, 'An old book');
  });
  const corpus = String.fromEnvironment('MANA_FORMAT_FIXTURES');
  if (corpus.isNotEmpty) {
    test(
      'External document corpus through Mana Server, links and receiver',
      () async {
        // The public Mobipocket and DjVu fixtures also exercise the legacy
        // AZW and DJV filename aliases without modifying the corpus.
        for (final input in Directory(corpus).listSync().whereType<File>()) {
          final name = switch (p.basename(input.path)) {
            'alice-old-pg.mobi' => 'alice-old-pg.azw',
            'boy-iw44.djvu' => 'boy-iw44.djv',
            final name => name,
          };
          input.copySync(p.join(folder.path, name));
        }
        write('palm.prc', _palmDoc());
        write('paper.umd', _umd('A paper crane'));
        write('notes.md', utf8.encode('# Reading notes'));
        write('weekly.markdown', utf8.encode('**A new issue**'));
        write('page.htm', utf8.encode('<html><body>Page</body></html>'));
        write('book.html', utf8.encode('<html><body>Book</body></html>'));
        write('chapter.mht', _mht('Chapter'));
        write('comic.mhtml', _mht('Comic'));
        expect(
          discover([
            folder.path,
          ]).files.map((f) => p.extension(f.filename)).toSet(),
          documentExtensions,
        );
        await roundTrip(folder);
      },
      timeout: const Timeout(Duration(minutes: 6)),
    );
  }
}
