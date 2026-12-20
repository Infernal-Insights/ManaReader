import 'dart:convert';
import 'dart:io';
import 'package:xml/xml.dart';
import 'package:http/http.dart' as http;
import 'categories.dart';

const storeBuild = bool.fromEnvironment('MANA_STORE_BUILD');

enum Catalog {
  aniList('AniList'),
  mal('MyAnimeList'),
  dex('MangaDex');

  const Catalog(this.label);
  final String label;
}

typedef MatchEntry = ({
  String name,
  String link,
  String info,
  List<String> genres,
});

// Consume only genres supplied in the current response. MangaDex also sends
// format, content and theme tags in the same array.
List<String> _genres(Catalog catalog, Object? values) {
  if (values is! List) return const [];
  return normalizeCategories(
    values.map(
      (value) => switch ((catalog, value)) {
        (Catalog.aniList, String label) => label,
        (Catalog.mal, {'name': String label}) => label,
        (Catalog.dex, {'attributes': {'group': 'genre', 'name': Map names}}) =>
          names['en'] ?? names.values.whereType<String>().firstOrNull,
        _ => null,
      },
    ),
  );
}

Future<List<MatchEntry>> readMalExport(File file) async {
  Stream<List<int>> bytes = file.openRead();
  if (file.path.toLowerCase().endsWith('.gz')) {
    bytes = bytes.transform(gzip.decoder);
  }
  var size = 0;
  final body = await utf8.decodeStream(
    bytes.map((chunk) {
      size += chunk.length;
      if (size > 32 << 20) {
        throw const FormatException('List exceeds 32 MiB.');
      }
      return chunk;
    }),
  );
  final xml = XmlDocument.parse(body);
  final entries = <MatchEntry>[];
  for (final row in xml.findAllElements('manga')) {
    String field(String name) => row.getElement(name)?.innerText.trim() ?? '';
    final id = int.tryParse(field('manga_mangadb_id'));
    final name = field('manga_title');
    if (id == null || name.isEmpty) {
      continue;
    }
    entries.add((
      name: name,
      link: 'https://myanimelist.net/manga/$id',
      genres: const <String>[],
      info:
          "${field('my_status')} · ${field('my_read_chapters')} chapters read",
    ));
  }
  if (entries.isEmpty) {
    throw const FormatException('No manga found in this export.');
  }
  return entries;
}

Future<List<MatchEntry>> lookup(
  http.Client client,
  Catalog service,
  String query, {
  String clientId = '',
  String token = '',
  bool list = false,
  int page = 1,
  void Function(String link, List<String> aliases, String? cover)? details,
}) async {
  if (storeBuild && service != Catalog.aniList) {
    throw const FormatException('This catalog is unavailable in this build.');
  }
  final headers = {
    'Accept': 'application/json',
    'User-Agent': 'ManaReader/1.0',
    if (token.isNotEmpty && service != Catalog.dex)
      'Authorization': 'Bearer $token',
  };
  Future<dynamic> send(Uri uri, [Map? body]) async {
    final req = http.Request(body == null ? 'GET' : 'POST', uri)
      ..followRedirects = false;
    req.headers.addAll(headers);
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final res = await client.send(req).timeout(const Duration(seconds: 18));
    final text = await res.stream
        .bytesToString(utf8)
        .timeout(const Duration(seconds: 18));
    if (res.statusCode != 200) {
      throw FormatException(
        '${service.label} returned HTTP ${res.statusCode}. Check access or try later.',
      );
    }
    return jsonDecode(text);
  }

  if (service == Catalog.dex) {
    final result = await send(
      Uri.https('api.mangadex.org', '/manga', {
        'title': query,
        'limit': '20',
        'offset': '${(page - 1) * 20}',
        'contentRating[]': 'safe',
        if (details != null) 'includes[]': 'cover_art',
        'order[relevance]': 'desc',
      }),
    );
    if (details != null) {
      for (final row in result['data']) {
        final a = row['attributes'];
        final id = row['id'];
        final file = (row['relationships'] as List? ?? [])
            .where((r) => r['type'] == 'cover_art')
            .firstOrNull?['attributes']?['fileName'];
        details(
          'https://mangadex.org/title/$id',
          [
            ...a['title'].values.whereType<String>(),
            for (final title in a['altTitles'] ?? [])
              ...title.values.whereType<String>(),
          ],
          file is String && RegExp(r'^[\w.-]+$').hasMatch(file)
              ? 'https://uploads.mangadex.org/covers/$id/$file.256.jpg'
              : null,
        );
      }
    }
    return [
      for (final row in result['data'])
        (
          name:
              (row['attributes']['title']['en'] ??
                      row['attributes']['title'].values.first)
                  .toString(),
          link: 'https://mangadex.org/title/${row['id']}',
          genres: _genres(service, row['attributes']['tags']),
          info:
              '${row['attributes']['status'] ?? ''}  ${row['attributes']['year'] ?? ''}',
        ),
    ];
  }
  if (service == Catalog.mal) {
    if (token.isEmpty && clientId.isEmpty) {
      throw const FormatException(
        'Enter a MyAnimeList client ID or access token.',
      );
    }
    if (token.isEmpty) {
      headers['X-MAL-CLIENT-ID'] = clientId;
    }
    if (list && query.isEmpty && token.isEmpty) {
      throw const FormatException(
        'Enter a username or provide your access token.',
      );
    }
    final path = list
        ? '/v2/users/${query.isEmpty ? '@me' : query}/mangalist'
        : '/v2/manga';
    final data = await send(
      Uri.https('api.myanimelist.net', path, {
        'limit': '20',
        'offset': '${(page - 1) * 20}',
        if (!list) 'q': query,
        'fields': list
            ? 'list_status,num_chapters,genres'
            : 'num_chapters,status,genres,alternative_titles,main_picture',
      }),
    );
    if (details != null) {
      for (final row in data['data']) {
        final node = row['node'];
        final alt = node['alternative_titles'];
        details(
          'https://myanimelist.net/manga/${node['id']}',
          [
            if (alt?['en'] is String) alt['en'],
            if (alt?['ja'] is String) alt['ja'],
            ...(alt?['synonyms'] as List? ?? []).whereType<String>(),
          ],
          node['main_picture']?['medium'],
        );
      }
    }
    return [
      for (final row in data['data'])
        (
          name: row['node']['title'].toString(),
          link: 'https://myanimelist.net/manga/${row['node']['id']}',
          genres: _genres(service, row['node']['genres']),
          info: list
              ? '${row['list_status']?['status'] ?? ''} · ${row['list_status']?['num_chapters_read'] ?? 0} chapters read'
              : '${row['node']['status'] ?? ''}',
        ),
    ];
  }
  const host = 'https://graphql.anilist.co';
  String user = query;
  if (list && user.isEmpty) {
    if (token.isEmpty) {
      throw const FormatException(
        'Enter a username or provide an access token.',
      );
    }
    final viewer = await send(Uri.parse(host), {
      'query': 'query { Viewer { name } }',
    });
    user = viewer['data']['Viewer']['name'];
  }
  final data = await send(Uri.parse(host), {
    'query': list
        ? r'query($term:String,$page:Int){Page(page:$page,perPage:20){mediaList(userName:$term,type:MANGA,sort:UPDATED_TIME_DESC){status progress media{id genres title{english romaji}}}}}'
        : r'query($term:String,$page:Int){Page(page:$page,perPage:20){media(search:$term,type:MANGA,isAdult:false){id status genres title{english romaji native} synonyms coverImage{medium}}}}',
    'variables': {'term': user, 'page': page},
  });
  if (data['errors'] != null) {
    throw const FormatException('AniList could not return these results.');
  }
  final entries = <MatchEntry>[];
  for (final row in data['data']['Page'][list ? 'mediaList' : 'media']) {
    final media = list ? row['media'] : row;
    details?.call('https://anilist.co/manga/${media['id']}', [
      ...(media['title'] as Map).values.whereType<String>(),
      ...(media['synonyms'] as List? ?? []).whereType<String>(),
    ], media['coverImage']?['medium']);
    entries.add((
      name: (media['title']['english'] ?? media['title']['romaji']).toString(),
      link: 'https://anilist.co/manga/${media['id']}',
      genres: _genres(service, media['genres']),
      info: list
          ? '${row['status']} · ${row['progress']} chapters read'
          : '${row['status'] ?? ''}',
    ));
  }
  return entries;
}
