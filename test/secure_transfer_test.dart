import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/private_access.dart';
import 'package:mana_reader/secure_transfer.dart';
import 'package:mana_reader/reading_sync.dart';
import 'package:mana_reader/transfer.dart';
import 'package:path/path.dart' as p;

class _Local extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'encrypted transfer checks the session identity and skips bytes only for matching copies',
    () async {
      final root = Directory.systemTemp.createTempSync('mana-tls-');
      final shelf = Shelf(root.createTempSync())..load();
      final receiver = Receiver(
        shelf,
        (_) {},
        secure: true,
        securePort: 0,
        availableBytes: (_) async => 1 << 30,
      );
      addTearDown(() async {
        receiver.stop();
        await shelf.retrySharingViolation(() => root.delete(recursive: true));
      });
      final url = Uri.parse(await receiver.start(InternetAddress.loopbackIPv4));
      expect(url.scheme, 'https');
      final peer = await TransferPeer.inspect(url);
      expect(verificationNumber(peer.fingerprint), receiver.verification);
      final file = File(p.join(root.path, 'sample.txt'))
        ..writeAsStringSync('A test book');
      var sent = 0;
      Future<String> send(TransferPeer pin, {bool private = false}) => sendBook(
        url,
        receiver.code,
        file,
        'Sample.txt',
        null,
        transport: pin.client(overrides: _Local()),
        preflight: true,
        private: private,
        onProgress: (bytes, _) => sent = bytes,
      );
      await expectLater(
        send(TransferPeer(url, 'invalid')),
        throwsA(isA<HandshakeException>()),
      );
      expect(sent, 0);
      expect(await send(peer), startsWith('Added'));
      expect(sent, file.lengthSync());
      final pc = Shelf(root.createTempSync())..load();
      final local = (await pc.add('sample.txt', file.openRead()))!;
      local.data.addAll({
        'opened': 20,
        'stars': 4,
        'favorite': true,
        'categories': ['Commuting'],
        'genres': ['Adventure'],
        'bookmarks': [0],
        'textPosition': {'page': 0, 'offset': 3, 'fraction': 0.4},
      });
      local.save();
      local.saveTranslations({'0': 'Meet me tomorrow.'});
      expect(
        () => local.saveTranslations({'-1': 'bad'}),
        throwsFormatException,
      );
      expect(
        () => local.saveTranslations({'0': '!' * 6001}),
        throwsFormatException,
      );
      Future<bool> sync(String? action) => syncReading(
        peer,
        receiver.code,
        p.basename(local.dir.path),
        local,
        (_, _) async => action,
        overrides: _Local(),
      );
      expect(await sync('pc'), isFalse);
      receiver.allowProgress = true;
      sent = 0;
      expect(await send(peer), 'Already in library');
      expect(sent, 0);
      expect(await sync(null), isTrue);
      expect(shelf.books.single.stars, 4);
      expect(shelf.books.single.translationAt(0), 'Meet me tomorrow.');
      expect(shelf.books.single.data['textPosition']['offset'], 3);
      expect(shelf.books.single.data['bookmarks'], [0]);
      expect(shelf.books.single.data['categories'], ['Commuting']);
      shelf.books.single.data['categories'] = ['commuting', 'Weekend'];
      shelf.books.single.data['subgenres'] = ['Space travel'];
      shelf.books.single.save();
      expect(await sync(null), isTrue);
      expect(local.data['categories'], ['Commuting', 'Weekend']);
      expect(local.data['subgenres'], ['Space travel']);
      expect(shelf.books.single.data['genres'], ['Adventure']);
      expect(
        () => checkedReading({
          ...readingState(local),
          'bookmarks': [-1],
        }, local.count),
        throwsFormatException,
      );
      shelf.books.single.data['stars'] = 2;
      shelf.books.single.save();
      expect(await sync(null), isFalse);
      expect(local.stars, 4);
      expect(await sync('tablet'), isTrue);
      expect(local.stars, 2);
      await PrivateAccess(shelf.root).create('532816');
      expect(await send(peer, private: true), 'Added private book');
      expect(shelf.books, isEmpty);
      expect(await sync('pc'), isFalse);
      expect(shelf.loadPrivateLibrary().books.single.name, 'Sample.txt');
    },
  );
}
