import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mana_reader/local_librarian.dart';
import 'package:mana_reader/organizer.dart';

const qwen = {'name': LocalLibrarian.model, 'digest': LocalLibrarian.digest};

http.Response reply(Object value) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response ready() => reply({
  'models': [qwen],
});

LocalLibrarian local(Future<http.Response> Function(http.Request) handle) {
  final librarian = LocalLibrarian(
    client: MockClient((request) async {
      expect(request.url.origin, 'http://127.0.0.1:11434');
      expect(request.followRedirects, isFalse);
      expect(request.headers.containsKey('authorization'), isFalse);
      return handle(request);
    }),
  );
  addTearDown(librarian.close);
  return librarian;
}

void main() {
  test(
    'pull is explicit, reports progress and verifies the downloaded model',
    () async {
      final requests = <String>[];
      final updates = <double>[];
      var pulled = false;
      final librarian = local((request) async {
        requests.add(request.url.path);
        if (request.url.path == '/api/tags') {
          return pulled ? ready() : reply({'models': []});
        }
        expect(request.method, 'POST');
        expect(jsonDecode(request.body), {
          'model': 'qwen3:0.6b',
          'stream': true,
        });
        pulled = true;
        return http.Response(
          '{"total":522000000,"completed":261000000}\n'
          '{"total":522000000,"completed":522000000}\n'
          '{"status":"verifying sha256 digest"}\n{"status":"success"}\n',
          200,
        );
      });
      expect(await librarian.installed(), isFalse);
      await expectLater(
        librarian.suggest('', ['Comic.cbz']),
        throwsFormatException,
      );
      expect(requests, ['/api/tags', '/api/tags']);
      await librarian.install(onProgress: updates.add);
      expect(updates, [0.5, 0.99, 1]);
      expect(requests.skip(2), ['/api/tags', '/api/pull', '/api/tags']);
      await librarian.install();
      expect(requests.where((r) => r == '/api/pull'), hasLength(1));
    },
  );

  test('an interrupted or unverified download never reports ready', () async {
    for (final result in [
      '{"error":"failed"}\n',
      '{"status":"downloading"}\n',
      '{"status":"success"}\n',
    ]) {
      final updates = <double>[];
      final librarian = local(
        (request) async => request.url.path == '/api/tags'
            ? reply({'models': []})
            : http.Response(result, 200),
      );
      await expectLater(
        librarian.install(onProgress: updates.add),
        throwsFormatException,
      );
      expect(updates.contains(1), isFalse);
    }
  });

  test(
    'rejects remote aliases and unrecognized models before sending filenames',
    () async {
      for (final entry in [
        {...qwen, 'remote_host': 'https://example.invalid'},
        {...qwen, 'remote_model': 'other:cloud'},
        {...qwen, 'digest': 'different'},
      ]) {
        final librarian = local((request) async {
          expect(request.url.path, '/api/tags');
          expect(request.body, isEmpty);
          return reply({
            'models': [entry],
          });
        });
        await expectLater(librarian.install(), throwsFormatException);
        await expectLater(
          librarian.suggest('', ['Comic.cbz']),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'one filename at a time, small CPU context, unload on last title',
    () async {
      final names = ['Blue_River v02 Ch.3.5.cbz', '花の夢.zip', '茜色 第7話.pdf'];
      final series = ['Blue River', '花の夢', '茜色'];
      var count = 0;
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        final i = count++;
        expect(request.url.path, '/api/chat');
        final body = jsonDecode(request.body);
        expect(body['model'], 'qwen3:0.6b');
        expect(body['stream'], false);
        expect(body['think'], false);
        expect(body['keep_alive'], i == names.length - 1 ? 0 : '20s');
        expect(body['format']['required'], ['series', 'issue']);
        expect(body['options']['temperature'], 0);
        expect(body['options']['num_ctx'], 2048);
        expect(body['options']['num_gpu'], 0);
        expect(body['options']['num_thread'], 2);
        expect(body['messages'][0]['content'], contains('Keep native titles.'));
        expect(jsonDecode(body['messages'][1]['content']), {
          'filename': names[i],
        });
        return reply({
          'done': true,
          'message': {
            'content': jsonEncode({'series': series[i], 'issue': 'Ch. 7'}),
          },
        });
      });
      final result = parseSuggestions(
        await librarian.suggest('Keep native titles.', names),
        names.length,
      );
      expect(count, names.length);
      expect(result[0], (series: 'Blue River', issue: 'Vol. 2 · Ch. 3.5'));
      expect(result[1], (series: '花の夢', issue: ''));
      expect(result[2], (series: '茜色', issue: 'Ch. 7'));
    },
  );

  test(
    'local titles normalize separators and explicit Japanese issue markers',
    () async {
      const cases = [
        (
          'Dream_Garden__v03_(Digital).cbz',
          'Dream_Garden',
          'Dream Garden',
          'Vol. 3',
        ),
        (
          'Morning_Train_vol_05_[2023].zip',
          'Morning__Train',
          'Morning Train',
          'Vol. 5',
        ),
        ('[ABC] 星空の旅 第04巻.zip', '星空の旅', '星空の旅', 'Vol. 4'),
        ('星空の旅第04話.zip', '星空の旅', '星空の旅', 'Ch. 4'),
        ('星空の旅 第4.5話.cbz', '星空の旅', '星空の旅', 'Ch. 4.5'),
        ('星空の旅 第02巻第4.5話.cbz', '星空の旅', '星空の旅', 'Vol. 2 · Ch. 4.5'),
      ];
      var i = 0;
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        return reply({
          'done': true,
          'message': {
            'content': jsonEncode({
              'series': cases[i++].$2,
              'issue': 'Vol. 04 · Ch. 04',
            }),
          },
        });
      });
      final result = parseSuggestions(
        await librarian.suggest('', cases.map((c) => c.$1).toList()),
        cases.length,
      );
      for (final (id, entry) in cases.indexed) {
        expect(result[id], (
          series: entry.$3,
          issue: entry.$4,
        ), reason: entry.$1);
      }
    },
  );

  test(
    'local review keeps full titles when Qwen drops or invents words',
    () async {
      const title = 'Backstabbed in a Backwater Dungeon';
      const cases = [
        (
          '$title v07 [J-Novel Club] [CleanBookGuy].epub',
          'Backwater',
          title,
          'Vol. 7',
        ),
        (
          'Backstabbed in Backwater Dungeon v02.cbz',
          'Backwater Dungeon',
          'Backstabbed in Backwater Dungeon',
          'Vol. 2',
        ),
        (
          'A Hero Who Is Not a Hero Vol. 4.zip',
          'A Hero Who Is a Hero',
          'A Hero Who Is Not a Hero',
          'Vol. 4',
        ),
        ('86 Eighty-Six v04.epub', 'Eighty-Six', '86 Eighty-Six', 'Vol. 4'),
        (
          'Star and Moon Ch.3.5.cbz',
          'Moon and Star',
          'Star and Moon',
          'Ch. 3.5',
        ),
        ('[Team] 星空の旅 第02巻第4.5話.cbz', '星空', '星空の旅', 'Vol. 2 · Ch. 4.5'),
        ('April in the Rain [2023].cbz', 'Blue River', 'April in the Rain', ''),
        ('[Group] night_train_v01.cbz', 'Night Train', 'Night Train', 'Vol. 1'),
      ];
      var i = 0;
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        return reply({
          'done': true,
          'message': {
            'content': jsonEncode({
              'series': cases[i++].$2,
              'issue': 'Vol. 2023',
            }),
          },
        });
      });
      final result = parseSuggestions(
        await librarian.suggest(defaultPrompt, cases.map((c) => c.$1).toList()),
        cases.length,
      );
      for (final (id, entry) in cases.indexed) {
        expect(result[id], (
          series: entry.$3,
          issue: entry.$4,
        ), reason: entry.$1);
      }
    },
  );

  test(
    'a token limit keeps that book intact without losing the next suggestion',
    () async {
      var first = true;
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        if (first) {
          first = false;
          expect(
            jsonDecode(request.body)['format']['properties']['issue']['enum'],
            ['Vol. 2'],
          );
          return reply({
            'done': true,
            'done_reason': 'length',
            'message': {'content': '{"series":"River","issue":"2.00.00.0'},
          });
        }
        return reply({
          'done': true,
          'message': {'content': '{"series":"Night Train","issue":""}'},
        });
      });
      final result = parseSuggestions(
        await librarian.suggest('', ['A Long River v2.cbz', 'night_train.zip']),
        2,
      );
      expect(result[0], (series: 'A Long River', issue: 'Vol. 2'));
      expect(result[1], (series: 'Night Train', issue: ''));
    },
  );

  test(
    'dates, title numbers, download IDs and extensions are not issues',
    () async {
      const cases = [
        ('[Team] A Day Away [2023].zip', 'A Day Away', 'Vol. 2023'),
        ('9123456_[Team] Night Sky.cbz', 'Night Sky', 'Ch. 9123456'),
        ('The Garden.cb7', 'The Garden', 'Vol. 7'),
        ('Year 2024.pdf', 'Year 2024', 'Vol. 2024'),
        ('86 Eighty-Six.zip', '86 Eighty-Six', 'Vol. 86'),
      ];
      var i = 0;
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        final entry = cases[i++];
        expect(
          jsonDecode(request.body)['format']['properties']['issue']['enum'],
          [''],
        );
        return reply({
          'done': true,
          'message': {
            'content': jsonEncode({'series': entry.$2, 'issue': entry.$3}),
          },
        });
      });
      final result = parseSuggestions(
        await librarian.suggest(defaultPrompt, cases.map((c) => c.$1).toList()),
        cases.length,
      );
      for (final (id, entry) in cases.indexed) {
        expect(result[id], (series: entry.$2, issue: ''), reason: entry.$1);
      }
    },
  );

  test(
    'a possible credit gives the model just two complete series choices',
    () async {
      const original = 'A Walk in the Park {Lighthouse}';
      const full = 'A Walk in the Park';
      final replies = [original, full, 'Park'];
      final librarian = local((request) async {
        if (request.url.path == '/api/tags') return ready();
        final options = jsonDecode(
          request.body,
        )['format']['properties']['series'];
        expect(options['enum'], [original, full]);
        return reply({
          'done': true,
          'message': {
            'content': jsonEncode({'series': replies.removeAt(0), 'issue': ''}),
          },
        });
      });
      final result = parseSuggestions(
        await librarian.suggest('', [
          '[Team] $original.zip',
          '[Team] $original.cbz',
          '[Team] $original.cbr',
        ]),
        3,
      );
      expect(result[0]!.series, original);
      expect(result[1]!.series, full);
      expect(result[2]!.series, original);
    },
  );

  test('invalid inputs never reach the model', () async {
    final librarian = local((_) async => fail('Unexpected model access'));
    for (final list in <List<String>>[
      [],
      List.filled(batchSize + 1, 'Comic.cbz'),
      [r'E:\Books\Comic.cbz'],
      ['/path/Comic.cbz'],
      [''],
      ['a' * 769],
    ]) {
      await expectLater(librarian.suggest('', list), throwsFormatException);
    }
    await expectLater(
      librarian.suggest('あ' * 257, ['Comic.cbz']),
      throwsFormatException,
    );
  });

  test(
    'redirect, incomplete or excessive responses never yield partial changes',
    () async {
      for (final response in [
        http.Response(
          '',
          302,
          headers: {'location': 'https://example.invalid'},
        ),
        http.Response('x' * 70000, 200),
        reply({'done': false}),
        reply({
          'done': true,
          'message': {'content': '{}'},
        }),
        reply({
          'done': true,
          'message': {'content': '{"series":"","issue":""}'},
        }),
        reply({
          'done': true,
          'message': {'content': '{"series":"X","issue":"","extra":0}'},
        }),
      ]) {
        final librarian = local(
          (request) async =>
              request.url.path == '/api/tags' ? ready() : response,
        );
        await expectLater(
          librarian.suggest('', ['Comic.cbz']),
          throwsFormatException,
        );
      }
    },
  );
}
