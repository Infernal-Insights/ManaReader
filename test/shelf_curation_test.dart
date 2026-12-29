import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:mana_reader/catalog.dart';
import 'package:mana_reader/collection_health.dart';
import 'package:mana_reader/curation_page.dart';
import 'package:mana_reader/desktop.dart';
import 'package:mana_reader/local_librarian.dart';
import 'package:mana_reader/manager.dart';
import 'package:mana_reader/reading_account.dart';
import 'package:mana_reader/reading_accounts_page.dart';
import 'package:mana_reader/services.dart';
import 'package:path/path.dart' as p;
import 'manga_corpus.dart';

class _Local extends HttpOverrides {}

const _root = String.fromEnvironment('MANA_TEST_ROOT');
http.Response reply(Map data) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (storeBuild) {
    test('Store builds keep MyAnimeList sign-in disabled', () async {
      final account = ReadingAccount(Catalog.mal);
      addTearDown(account.dispose);
      expect(account.available, isFalse);
      await account.signIn(
        '123',
        open: (_) async => fail('Unexpected browser launch'),
      );
      expect(account.connected, isFalse);
      expect(account.token, isEmpty);
      await expectLater(account.read(42), throwsFormatException);
    });
  }
  for (final provider in [Catalog.aniList, if (!storeBuild) Catalog.mal]) {
    test(
      '${provider.label} browser callback, account, selective changes and stale list refusal',
      () async {
        final ani = provider == Catalog.aniList;
        var challenge = '', writes = 0, chapters = 3, score = 40;
        Map row() => ani
            ? {'score': score, 'progress': chapters, 'progressVolumes': 0}
            : {
                'score': score ~/ 10,
                'num_chapters_read': chapters,
                'num_volumes_read': 0,
              };
        final account = ReadingAccount(
          provider,
          callbackPort: 0,
          client: MockClient((req) async {
            if (req.url.path.endsWith('/token')) {
              expect(req.bodyFields['code_verifier'], challenge);
              expect(challenge, isNotEmpty);
              return reply({'access_token': 'local.test.access'});
            }
            expect(req.headers['Authorization'], 'Bearer local.test.access');
            if (ani) {
              final query = jsonDecode(req.body)['query'] as String;
              if (query.contains('Viewer')) {
                return reply({
                  'data': {
                    'Viewer': {'name': 'tester'},
                  },
                });
              }
              if (query.startsWith('mutation')) {
                writes++;
                expect(jsonDecode(req.body)['variables'], {
                  'mediaId': 42,
                  'scoreRaw': 80,
                  'progress': 6,
                });
                score = 80;
                chapters = 6;
                return reply({
                  'data': {'SaveMediaListEntry': row()},
                });
              }
              return reply({
                'data': {
                  'Media': {'mediaListEntry': row()},
                },
              });
            }
            if (req.url.path.endsWith('@me')) return reply({'name': 'tester'});
            if (req.method == 'PATCH') {
              writes++;
              expect(req.bodyFields, {'score': '8', 'num_chapters_read': '6'});
              score = 80;
              chapters = 6;
              return reply(row());
            }
            return reply({'my_list_status': row()});
          }),
        );
        addTearDown(account.dispose);
        final browser = IOClient(
          _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
        );
        addTearDown(browser.close);
        await account
            .signIn(
              '123',
              open: (uri) async {
                final state = uri.queryParameters['state']!;
                challenge = uri.queryParameters['code_challenge'] ?? '';
                final dest = Uri.parse(account.callback);
                Future<http.Response> deliver(String nonce) => ani
                    ? browser.post(
                        dest,
                        headers: {'Origin': dest.origin},
                        body: 'state=$nonce&access_token=local.test.access',
                      )
                    : browser.get(
                        dest.replace(
                          queryParameters: {
                            'state': nonce,
                            'code': 'test-code',
                          },
                        ),
                      );
                expect((await deliver('wrong')).statusCode, 400);
                expect((await deliver(state)).statusCode, 200);
                return true;
              },
            )
            .timeout(const Duration(seconds: 8));
        expect(account.user, 'tester');
        final before = await account.read(42);
        expect(before, (score: 40, chapters: 3, volumes: 0));
        expect(writes, 0);
        chapters++;
        await expectLater(
          account.publish(42, before, stars: 4),
          throwsFormatException,
        );
        expect(writes, 0);
        final after = await account.publish(
          42,
          await account.read(42),
          stars: 4,
          chapters: 6,
        );
        expect(after, (score: 80, chapters: 6, volumes: 0));
        expect(writes, 1);
        account.disconnect();
        expect(account.token, isEmpty);
        await expectLater(account.read(42), throwsFormatException);
      },
    );
  }

  group('Mana Server', () {
    late Directory temp;
    late Manager m;
    late Shelf shelf;
    late List<DesktopFile> all;
    late List<DesktopFile> files;
    setUpAll(() {
      all = discover([_root]).files;
      files = all
          .where(
            (f) =>
                f.path.endsWith('.cbz') &&
                RegExp(r'^#\d+$').hasMatch(f.guess.issue),
          )
          .take(6)
          .toList();
      expect(files.length, 6);
    });
    setUp(() {
      temp = Directory.systemTemp.createTempSync('mana-curation-');
      shelf = Shelf(temp);
      m = Manager(temp, reader: shelf)..files = files.toList();
    });
    tearDown(() {
      m.dispose();
      temp.deleteSync(recursive: true);
    });
    test(
      'review batch persists, undo respects later edits, hidden paths and stale previews',
      () {
        final a = files.first, b = files[1];
        final c = m.curation;
        final title = a.guess.series.toUpperCase();
        final batch = [
          for (final f in [a, b])
            c.change(
              f,
              (series: title, issue: f.guess.issue),
              match: (
                link: 'https://anilist.co/manga/42',
                genres: ['Adventure'],
              ),
            ),
        ];
        m.setPrivacy([b.path], private: true);
        expect(() => c.apply(batch), throwsFormatException);
        expect(m.matches, isEmpty);
        m.setPrivacy([b.path], private: false);
        c.apply(batch);
        expect(m.matches, hasLength(2));
        expect(() => c.apply(batch), throwsFormatException);
        m.dispose();
        m = Manager(temp, reader: shelf)..files = files;
        m.resolve(b, b.guess);
        expect(m.curation.undo(), 1);
        expect(m.label(a), a.guess);
        expect(m.matches.containsKey(a.stamp), isFalse);
        expect(m.approved[b.stamp], b.guess);
        expect(m.curation.undo(), 0);
      },
    );
    test('a failed write restores the entire batch and pending state', () {
      final f = files.first;
      m.pending[f.stamp] = f.guess;
      Directory('${m.settings.path}.new').createSync();
      expect(
        () => m.curation.apply([m.curation.change(f, f.guess)]),
        throwsA(isA<FileSystemException>()),
      );
      expect(m.approved, isEmpty);
      expect(m.pending[f.stamp], f.guess);
      expect(m.curation.canUndo, isFalse);
    });
    test(
      'group suggestions guard numbers, and issue ranges close only the right gap',
      () {
        final name = files.first.guess.series;
        expect(spellingPairs([name, '$name.', '$name 2'])[name], {'$name.'});
        final labels = ['Vol. 1–3', 'Vol. 4', 'Vol. 6 · $name', 'Ch. 1'];
        final gaps = reviewNumbers(
          files.take(4).toList(),
          (f) => (series: name, issue: labels[files.indexOf(f)]),
        );
        expect(gaps.single.reason, contains('5 between'));
        m.files = all;
        expect(seriesGroups(m), isNotEmpty);
        final pairs = spellingPairs(seriesGroups(m).keys);
        final issues = reviewNumbers(all, m.label);
        debugPrint(
          '${all.length} books, ${seriesGroups(m).length} series, ${pairs.length} similar names, ${issues.length} numbering checks',
        );
      },
    );
    test(
      'first completed list seeds history, RSS and new downloads link once and exclude private books',
      () async {
        final a = files[0], b = files[1], c = files[2], d = files[3];
        m.setPrivacy([d.path], private: true);
        m.curation.configure(link: true);
        await m.curation.onScan([a], [], []);
        expect(shelf.books, isEmpty);
        await m.curation.onScan([a, b, d], [c], []);
        expect(shelf.books.map((e) => e.path).toSet(), {b.path, c.path});
        expect(shelf.books.every((e) => e.linked), isTrue);
        m.dispose();
        m = Manager(temp, reader: shelf)..files = files.toList();
        await m.curation.onScan([a, b, d], [c], []);
        expect(shelf.books, hasLength(2));
        const link = 'https://anilist.co/manga/42';
        m.resolve(b, b.guess, match: (link: link, genres: []));
        expect(publicMatches(m, Catalog.aniList)[42], hasLength(1));
        final book = publicMatches(m, Catalog.aniList)[42]!.single;
        final number = int.parse(book.issue.substring(1));
        final index = book.index;
        importListState(
          [book],
          (score: 80, chapters: number, volumes: 0),
          rate: book,
          chapters: true,
        );
        expect(book.done, isFalse);
        expect(book.stars, 4);
        importListState(
          [book],
          (score: 80, chapters: number, volumes: 0),
          chapters: true,
          numberedChapters: true,
        );
        expect(book.done, isTrue);
        expect(book.index, index);
        expect(
          finishedThrough([book], number - 1, false, numberedChapters: true),
          number,
        );
        expect(
          finishedThrough([book], number - 2, false, numberedChapters: true),
          number - 2,
        );
        m.setPrivacy([b.path], private: true);
        expect(publicMatches(m, Catalog.aniList), isEmpty);
      },
    );
    if (const bool.fromEnvironment('MANA_FULL_VISUAL')) {
      test(
        'complete visual scan of local collection',
        () async {
          var checked = 0, skipped = 0, issues = 0, done = 0, total = 0;
          final watch = Stopwatch()..start();
          final result = await findDuplicates(
            all,
            visual: true,
            onSkip: (file, reason) {
              issues++;
              debugPrint('Skipped ${file.size} bytes · $reason');
            },
            artworkProgress: (i, n) {
              done = i;
              total = n;
            },
            cancelled: () => false,
            progress: (i, s) {
              checked = i;
              skipped = s;
            },
          );
          expect(checked, all.length);
          expect(issues, skipped);
          expect(done, total);
          debugPrint('$done artwork comparisons');
          debugPrint(
            'Checked $checked in ${watch.elapsed.inSeconds}s, skipped $skipped',
          );
          for (final kind in [
            'Identical files',
            'Identical pages',
            'Similar artwork',
          ]) {
            debugPrint(
              '$kind groups ${result.where((g) => g.title == kind).length}',
            );
          }
          debugPrint('Identical bytes ${identicalBytes(result)}');
        },
        timeout: const Timeout(Duration(minutes: 10)),
      );
    }

    test(
      'automatic metadata only searches new public downloads and keeps sanitized covers after restart',
      () async {
        final a = files[0], b = files[1], hidden = files[2];
        m.setPrivacy([hidden.path], private: true);
        final title = b.guess.series;
        var calls = 0;
        final client = MockClient((req) async {
          calls++;
          if (req.url.host == 's4.anilist.co') {
            expect(req.headers.containsKey('Authorization'), isFalse);
            return http.Response.bytes(
              extract(b.path, scan(b.path).pages.first),
              200,
            );
          }
          expect(req.url.host, 'graphql.anilist.co');
          expect(jsonDecode(req.body)['variables']['term'], title);
          return reply({
            'data': {
              'Page': {
                'media': [
                  {
                    'id': 42,
                    'title': {'english': title},
                    'genres': ['Action'],
                    'coverImage': {
                      'medium': 'https://s4.anilist.co/cover?temporary=url',
                    },
                  },
                ],
              },
            },
          });
        });
        await m.curation.onScan([a], [], [], metadataClient: client);
        expect(calls, 0);
        m.curation.configure(details: true);
        await m.curation.onScan([a], [], [], metadataClient: client);
        expect(calls, 0);
        await m.curation.onScan([a, b, hidden], [], [], metadataClient: client);
        while (m.curation.searching) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(calls, 2);
        expect(m.approved, isEmpty);
        expect(m.matches, isEmpty);
        expect(m.settings.readAsStringSync(), isNot(contains('temporary=url')));
        m.dispose();
        m = Manager(temp, reader: shelf);
        final hit = m.curation.suggestions[seriesKey(title)]!;
        expect(
          m.curation.cachedCover(hit.entry.link)!.lengthSync(),
          greaterThan(20),
        );
        expect(hit.entry.genres, ['Action']);
        m.curation.configure(details: false);
        expect(m.curation.suggestions, isEmpty);
      },
    );
    test(
      'MangaDex and MyAnimeList return localized titles and cover references',
      () async {
        final title = files.first.guess.series;
        for (final provider in [Catalog.dex, Catalog.mal]) {
          final client = MockClient((req) async {
            if (provider == Catalog.dex) {
              expect(req.headers.containsKey('Authorization'), isFalse);
              return reply({
                'data': [
                  {
                    'id': 'id',
                    'attributes': {
                      'title': {'en': title},
                      'altTitles': [
                        {'ja': title.toUpperCase()},
                      ],
                      'tags': [],
                    },
                    'relationships': [
                      {
                        'type': 'cover_art',
                        'attributes': {'fileName': 'art.jpg'},
                      },
                    ],
                  },
                ],
              });
            }
            expect(req.headers['X-MAL-CLIENT-ID'], 'public-client');
            return reply({
              'data': [
                {
                  'node': {
                    'title': title,
                    'id': 42,
                    'alternative_titles': {'en': title.toUpperCase()},
                    'main_picture': {
                      'medium': 'https://cdn.myanimelist.net/cover.jpg',
                    },
                  },
                },
              ],
            });
          });
          final hits = await lookup(
            client,
            provider,
            title,
            clientId: 'public-client',
            details: (link, aliases, cover) {
              expect(aliases, contains(title.toUpperCase()));
              expect(cover, startsWith('https://'));
            },
          );
          expect(hits.single.name, title);
        }
      },
    );
    test(
      'metadata aliases, genres, cover host filtering, no live requests',
      () async {
        final name = files.first.guess.series;
        var requests = 0;
        final client = MockClient((req) async {
          requests++;
          expect(req.url.host, 'graphql.anilist.co');
          expect(jsonDecode(req.body)['variables']['term'], name);
          return reply({
            'data': {
              'Page': {
                'media': [
                  {
                    'id': 42,
                    'title': {'english': name, 'romaji': name.toUpperCase()},
                    'synonyms': [name.toLowerCase()],
                    'genres': ['Adventure'],
                    'coverImage': {'medium': 'https://example.invalid/cover'},
                  },
                ],
              },
            },
          });
        });
        final hit = (await m.curation.search(
          Catalog.aniList,
          name,
          client: client,
        )).single;
        expect(hit.aliases, contains(name.toLowerCase()));
        expect(hit.entry.genres, ['Adventure']);
        await m.curation.preview(hit, client: client);
        expect(requests, 1);
        expect(m.curation.thumbnails, isEmpty);
      },
    );
    test(
      'three real page samples detect re-encoded pages, skip unrelated pages and count exact bytes once',
      () async {
        final source = mangaSource();
        final samples = await visualSamples(source.path, () => false);
        expect(samples.length, 3);
        final pages = scan(source.path).pages;
        final other = await visualSamples(files.first.path, () => false);
        expect(sameArtwork(samples, other), isFalse);
        final output = p.join(temp.path, p.basename(source.path));
        final zip = ZipFileEncoder()..create(output);
        final original = ZipFileEncoder()..create('$output.orig.cbz');
        for (final i in [1, 2, 3]) {
          final page = pages[pages.length * i ~/ 4];
          original.addArchiveFile(
            ArchiveFile.bytes(
              '$i${p.extension(page)}',
              extract(source.path, page),
            ),
          );
          final codec = await ui.instantiateImageCodec(
            extract(source.path, page),
            targetWidth: 750,
          );
          final image = (await codec.getNextFrame()).image;
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          zip.addArchiveFile(
            ArchiveFile.bytes('$i.png', data!.buffer.asUint8List()),
          );
          image.dispose();
          codec.dispose();
        }
        zip.closeSync();
        original.closeSync();
        final reencoded = await visualSamples(output, () => false);
        expect(
          sameArtwork(
            [samples[1], samples[1], samples[1]],
            [samples[1], samples[1], samples[1]],
          ),
          isFalse,
        );
        expect(sameArtwork(samples, reencoded), isTrue);
        final copy = File(output).copySync('$output.zip');
        final groups = await findDuplicates(
          discover([temp.path]).files,
          visual: true,
          cancelled: () => false,
          progress: (_, _) {},
        );
        expect(identicalBytes(groups), copy.lengthSync());
        expect(groups.where((g) => g.title == 'Similar artwork'), hasLength(1));
      },
    );
    test(
      'rank an existing local series on CPU and close the model',
      () async {
        final local = LocalLibrarian(
          client: IOClient(
            _Local().createHttpClient(null)..findProxy = (_) => 'DIRECT',
          ),
        );
        addTearDown(local.close);
        final titles = all.map((f) => f.guess.series).toSet().take(3).toList();
        final pick = await local.rankSeries(titles[1], titles);
        expect(pick, 1);
      },
      skip: !const bool.fromEnvironment('MANA_LOCAL_MODEL'),
      timeout: const Timeout(Duration(seconds: 70)),
    );
    for (final width in [375.0, 1100.0]) {
      testWidgets(
        'collection, matching, imports, accounts and bulk review at $width',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(width, 780));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          for (final page in [
            CollectionHealth(m),
            SeriesPage(m),
            AutomationPage(m),
            AccountPage(m, m.accounts[Catalog.aniList]!),
            DesktopManager(m, shelf),
          ]) {
            await tester.pumpWidget(MaterialApp(home: page));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          final ctx = tester.element(find.byType(DesktopManager));
          final f = files.first;
          final result = previewBatch(ctx, m, [m.curation.change(f, f.guess)]);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Apply 1'));
          await tester.pumpAndSettle();
          expect(await result, isTrue);
          expect(m.curation.canUndo, isTrue);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }, skip: _root.isEmpty || mangaPath.isEmpty);
}
