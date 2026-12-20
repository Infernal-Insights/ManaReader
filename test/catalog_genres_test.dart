import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/connections.dart';
import 'package:mana_reader/services.dart';

void main() {
  test('Title and list lookups read named genres in the same request', () async {
    var requests = 0;
    final mock = MockClient((request) async {
      requests++;
      final uri = request.url;
      expect(request.headers.containsKey('Authorization'), isFalse);
      if (uri.host == 'graphql.anilist.co') {
        final query = jsonDecode(request.body)['query'] as String;
        final list = query.contains('mediaList(');
        expect(query, contains('genres'));
        final media = {
          'id': 1,
          'title': {'english': 'A test title'},
          'genres': [' Comedy ', 'comedy', 42, null, 'Slice of Life'],
        };
        final rows = list
            ? [
                {'media': media, 'status': 'CURRENT', 'progress': 3},
              ]
            : [media];
        return http.Response(
          jsonEncode({
            'data': {
              'Page': {list ? 'mediaList' : 'media': rows},
            },
          }),
          200,
        );
      }
      if (uri.host == 'api.myanimelist.net') {
        expect(uri.queryParameters['fields']!.split(','), contains('genres'));
        return http.Response(
          '{"data":[{"node":{"id":2,"title":"Test","genres":[{"name":"Comedy"},{"name":"Slice of Life"},{"id":7},null]}}]}',
          200,
        );
      }
      expect(uri.host, 'api.mangadex.org');
      expect(uri.queryParameters['contentRating[]'], 'safe');
      return http.Response(
        '{"data":[{"id":"3","attributes":{"title":{"en":"Test"},"tags":['
        '{"attributes":{"group":"theme","name":{"en":"Theme"}}},'
        '{"attributes":{"group":"format","name":{"en":"Web Comic"}}},'
        '{"attributes":{"group":"genre","name":{"en":"Comedy"}}},'
        '{"attributes":{"group":"genre","name":{"en":"Slice of Life"}}}'
        ']}}]}',
        200,
      );
    });
    addTearDown(mock.close);
    for (final service in Catalog.values) {
      if (storeBuild && service != Catalog.aniList) {
        final before = requests;
        await expectLater(
          lookup(mock, service, 'example'),
          throwsFormatException,
        );
        expect(requests, before);
        continue;
      }
      for (final list in [false, if (service != Catalog.dex) true]) {
        final result = await lookup(
          mock,
          service,
          'example',
          list: list,
          clientId: 'test-id',
        );
        expect(result.single.genres, ['Comedy', 'Slice of Life']);
      }
    }
    expect(requests, storeBuild ? 2 : 5);
  });

  test(
    'Local MAL exports do not infer a genre from a title or personal tags',
    () async {
      final root = Directory.systemTemp.createTempSync('mana-offline-test-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/list.xml')
        ..writeAsStringSync(
          '<myanimelist><manga><manga_title>A Mystery</manga_title><manga_mangadb_id>1</manga_mangadb_id><my_tags>Fantasy</my_tags></manga></myanimelist>',
        );
      expect((await readMalExport(file)).single.genres, isEmpty);
    },
  );

  testWidgets(
    'Matching lets readers choose only new genres or decline them all',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 640);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final book = Book(Directory.systemTemp, {
        'genres': ['Comedy'],
        'categories': ['Keep'],
      });
      MatchEntry? linked;
      Future<void> open(List<String> genres) async {
        final hit = (
          name: 'Test',
          link: 'https://anilist.co/manga/1',
          info: '',
          genres: genres,
        );
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    linked = await showDialog<MatchEntry>(
                      context: context,
                      builder: (_) =>
                          CatalogMatchDialog(Catalog.aniList, book, hit),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('Open'));
        await t.pumpAndSettle();
      }

      await open(['comedy', 'Action', 'Drama']);
      expect(find.byType(FilterChip), findsNWidgets(2));
      expect(
        t
            .widgetList<FilterChip>(find.byType(FilterChip))
            .every((chip) => chip.selected),
        isTrue,
      );
      await t.tap(find.text('Action'));
      await t.pumpAndSettle();
      await t.tap(find.text('Link book'));
      await t.pumpAndSettle();
      expect(linked!.genres, ['Drama']);
      await open(['Drama']);
      await t.tap(find.text('Drama'));
      await t.pumpAndSettle();
      await t.tap(find.text('Link book'));
      await t.pumpAndSettle();
      expect(linked!.genres, isEmpty);
      await open([]);
      expect(find.text('Choose genres'), findsOneWidget);
      expect(find.byType(FilterChip), findsNothing);
      await t.tap(find.text('Choose genres'));
      await t.pumpAndSettle();
      await t.tap(find.text('Action'));
      await t.pumpAndSettle();
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      expect(t.widget<FilterChip>(find.byType(FilterChip)).selected, isTrue);
      await t.tap(find.text('Link book'));
      await t.pumpAndSettle();
      expect(linked!.genres, ['Action']);
      await open(['Fantasy']);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(linked, isNull);
      expect(book.data['genres'], ['Comedy']);
      expect(book.data['categories'], ['Keep']);
      expect(t.takeException(), isNull);
    },
  );
}
