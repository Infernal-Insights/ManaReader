import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/desktop_access.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final access = MacLibraryAccess(enabled: true);

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(MacLibraryAccess.channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'restore' => ['/Volumes/Disconnected'],
        'remember' => call.arguments == '/Books',
        'rememberDownloads' => call.arguments == '/Inbox',
        'freeBytes' => 123456,
        _ => null,
      };
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(MacLibraryAccess.channel, null);
  });

  test('non-Mac file access never invokes the Mac channel', () async {
    final other = MacLibraryAccess(enabled: false);
    expect(await other.restore(), isTrue);
    expect(await other.remember('book.cbz'), isTrue);
    expect(await other.freeBytes('/Books'), isNull);
    expect(calls, isEmpty);
  });

  test('an unavailable volume does not prevent reauthorizing a path', () async {
    expect(await access.restore(), isFalse);
    expect(await access.remember('/Books'), isTrue);
    expect(await access.remember('/Removed'), isFalse);
    expect(await access.freeBytes('/Books'), 123456);
  });

  test('retain watched folders and linked originals only', () async {
    final root = Directory.systemTemp.createTempSync('grants-');
    addTearDown(() => root.deleteSync(recursive: true));
    final shelf = Shelf(root)..load();
    shelf.books.add(Book(root, {'linkedPath': '/One.cbz'}));
    shelf.books.add(Book(root, {}));
    await access.prune(shelf, ['/Books']);
    expect(calls.single.method, 'prune');
    expect(calls.single.arguments, {
      'sources': ['/Books', '/One.cbz'],
      'downloads': null,
    });
    shelf.failed++;
    await access.prune(shelf, []);
    expect(calls.length, 1);
  });

  test(
    'retain private links and scope writes to the download folder',
    () async {
      final root = Directory.systemTemp.createTempSync('private-grants-');
      addTearDown(() => root.deleteSync(recursive: true));
      final shelf = Shelf(root)..load();
      final link = shelf.loadPrivateLibrary().linkDir('/Private/Two.cbz')
        ..createSync();
      final record = File('${link.path}/book.json')
        ..writeAsStringSync('{"linkedPath":"/Private/Two.cbz"}');
      expect(await access.remember('/Inbox', downloads: true), isTrue);
      await access.prune(shelf, ['/Inbox'], downloads: '/Inbox');
      expect(calls.last.arguments, {
        'sources': ['/Inbox', '/Private/Two.cbz'],
        'downloads': '/Inbox',
      });
      record.writeAsStringSync('[]');
      await access.prune(shelf, []);
      expect(calls, hasLength(2));
    },
  );

  test('missing native bridge fails closed for persistent links', () async {
    messenger.setMockMethodCallHandler(MacLibraryAccess.channel, null);
    expect(await access.remember('/Books'), isFalse);
    expect(await access.restore(), isFalse);
    expect(await access.freeBytes('/Books'), isNull);
  });
}
