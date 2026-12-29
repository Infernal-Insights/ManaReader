import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'reading_account.dart';
import 'services.dart';

Map<int, List<Book>> publicMatches(Manager manager, Catalog provider) {
  final shelf = manager.reader;
  final groups = <int, List<Book>>{};
  if (shelf == null || shelf.isPrivate) return groups;
  final files = {
    for (final f in manager.files)
      if (manager.matches.containsKey(f.stamp)) p.canonicalize(f.path): f,
  };
  for (final b in shelf.books) {
    if (b.linked && manager.isPrivatePath(b.path)) continue;
    final file = b.linked ? files[p.canonicalize(b.path)] : null;
    final link = b.data['catalogLink'] ?? manager.matches[file?.stamp]?.link;
    final id = catalogId(provider, link);
    if (id != null) (groups[id] ??= []).add(b);
  }
  return groups;
}

int? issueNumber(Book book, bool volumes, {bool numberedChapters = false}) {
  final parts = RegExp(
    r'^(Vol\.|Ch\.|#)\s*([1-9]\d{0,5})$',
    caseSensitive: false,
  ).firstMatch(book.issue);
  if (parts == null ||
      (parts[1] == '#' && !numberedChapters) ||
      (parts[1]!.toLowerCase() == 'vol.') != volumes) {
    return null;
  }
  return int.parse(parts[2]!);
}

/// Only consecutive, explicitly finished issues can move a provider forward.
int finishedThrough(
  List<Book> books,
  int previous,
  bool volumes, {
  bool numberedChapters = false,
}) {
  final numbers = <int>{
    for (final book in books)
      if (book.done)
        ?issueNumber(book, volumes, numberedChapters: numberedChapters),
  };
  while (numbers.contains(previous + 1)) {
    previous++;
  }
  return previous;
}

int starsFrom(int score) => score == 0 ? 0 : (score / 20).round().clamp(1, 5);

void importListState(
  List<Book> books,
  ListStatus status, {
  Book? rate,
  bool chapters = false,
  bool volumes = false,
  bool numberedChapters = false,
}) {
  final previous = <Book, Map<String, dynamic>>{};
  if (rate != null && (!books.contains(rate) || status.score == 0)) {
    throw const FormatException('Select a rated book.');
  }
  if (books.any((b) => b.reading)) {
    throw const FormatException('Close the book before updating.');
  }
  try {
    for (final b in books) {
      final finished =
          (chapters &&
              (issueNumber(b, false, numberedChapters: numberedChapters) ??
                      -1) >
                  0 &&
              issueNumber(b, false, numberedChapters: numberedChapters)! <=
                  status.chapters) ||
          (volumes && (issueNumber(b, true) ?? 1000001) <= status.volumes);
      if (rate != b && (!finished || b.done)) continue;
      previous[b] = Map.of(b.data);
      if (rate == b) b.data['stars'] = starsFrom(status.score);
      if (finished) b.data['done'] = true;
      b.save();
    }
  } catch (_) {
    var failed = false;
    for (final e in previous.entries) {
      e.key.data
        ..clear()
        ..addAll(e.value);
      try {
        e.key.save();
      } catch (_) {
        failed = true;
      }
    }
    throw FormatException(
      failed
          ? 'Couldn’t restore every book. Check disk access and reopen Reader.'
          : 'Couldn’t save. Check library access.',
    );
  }
}

class AccountPage extends StatefulWidget {
  const AccountPage(this.manager, this.account, {super.key});
  final Manager manager;
  final ReadingAccount account;
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  ReadingAccount get a => widget.account;
  late final client = TextEditingController(text: a.appId);
  final token = TextEditingController();
  bool busy = false;
  String note = '';
  @override
  void dispose() {
    client.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() fn) async {
    if (busy) return;
    setState(() {
      busy = true;
      note = '';
    });
    try {
      await fn();
    } on FormatException catch (e) {
      note = e.source == null
          ? e.message
          : 'The service returned an unexpected response.';
    } on SocketException {
      note =
          'Check your network and close any other Mana Server sign-in window.';
    } catch (_) {
      note =
          'Couldn’t complete this request. Check the connection and compare again.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> compare(int id, List<Book> books) async {
    final account = a;
    final before = await account.read(id);
    if (!mounted || !account.connected) return;
    final status = before ?? (score: 0, chapters: 0, volumes: 0);
    final old = {
      for (final b in books) b: (b.stars, b.done, b.issue, b.series),
    };
    var selected = books.where((b) => b.stars > 0).firstOrNull ?? books.first;
    bool send = false,
        rating = false,
        chapters = false,
        volumes = false,
        numbered = false;
    final name = account.provider.label;
    int through(bool vol) => finishedThrough(
      books,
      vol ? status.volumes : status.chapters,
      vol,
      numberedChapters: numbered,
    );
    int pending(bool vol) => books.where((b) {
      final issue = issueNumber(b, vol, numberedChapters: numbered);
      return !b.done &&
          issue != null &&
          issue <= (vol ? status.volumes : status.chapters);
    }).length;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          Widget progress(bool vol) {
            final next = through(vol),
                count = pending(vol),
                unit = vol ? 'volumes' : 'chapters';
            final now = vol ? status.volumes : status.chapters;
            return CheckboxListTile(
              value: vol ? volumes : chapters,
              title: Text(
                send
                    ? '$unit   $now → $next'
                    : 'Mark $count more $unit as read',
              ),
              onChanged: (send ? next > now : count > 0)
                  ? (v) => update(() {
                      if (vol) {
                        volumes = v!;
                      } else {
                        chapters = v!;
                      }
                    })
                  : null,
            );
          }

          return AlertDialog(
            title: Text(books.first.series),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      before == null
                          ? 'No entry on $name. Sending will add this series.'
                          : '$name  ·  ${status.score}/100  ·  ${status.chapters} chapters  ·  ${status.volumes} volumes',
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final out in [false, true])
                          ChoiceChip(
                            label: Text(out ? 'To $name' : 'To Mana Reader'),
                            selected: send == out,
                            onSelected: (_) => update(() {
                              send = out;
                              rating = chapters = volumes = false;
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (books.length > 1)
                      DropdownButton<Book>(
                        isExpanded: true,
                        value: selected,
                        items: [
                          for (final b in books)
                            DropdownMenuItem(
                              value: b,
                              child: Text(
                                '${b.title} · ${b.stars}★',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (b) => update(() {
                          selected = b!;
                          rating = false;
                        }),
                      ),
                    CheckboxListTile(
                      value: rating,
                      title: Text(
                        send
                            ? 'Use ${selected.stars}★ as the series rating (${selected.stars * 20}/100)'
                            : 'Book rating   ${selected.stars}★ → ${starsFrom(status.score)}★',
                      ),
                      onChanged:
                          (send
                              ? selected.stars > 0 &&
                                    selected.stars * 20 != status.score
                              : status.score > 0 &&
                                    starsFrom(status.score) != selected.stars)
                          ? (v) => update(() => rating = v!)
                          : null,
                    ),
                    if (books.any((b) => b.issue.startsWith('#')))
                      SwitchListTile(
                        value: numbered,
                        title: const Text('Count # numbers as chapters'),
                        onChanged: (v) => update(() {
                          numbered = v;
                          chapters = false;
                        }),
                      ),
                    progress(false),
                    progress(true),
                    Text(
                      send
                          ? 'Only consecutive finished issues advance your list. Sending may be visible on your profile.'
                          : 'Only matched books are updated. Page positions and finished books are preserved.',
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: rating || chapters || volumes
                    ? () => Navigator.pop(context, true)
                    : null,
                child: Text(send ? 'Send to $name' : 'Update Reader'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || yes != true) return;
    bool unchanged() {
      final current = publicMatches(widget.manager, account.provider)[id];
      return current != null &&
          current.length == books.length &&
          current.every(
            (b) => !b.reading && old[b] == (b.stars, b.done, b.issue, b.series),
          );
    }

    if (!unchanged()) {
      throw const FormatException(
        'Books changed or open. Close them and compare again.',
      );
    }
    if (send) {
      final result = await account.publish(
        id,
        before,
        stars: rating ? selected.stars : null,
        chapters: chapters ? through(false) : null,
        volumes: volumes ? through(true) : null,
      );
      note =
          '$name reports ${result.score}/100 · ${result.chapters} chapters · ${result.volumes} volumes.';
    } else {
      if (await account.read(id) != before || !unchanged()) {
        throw const FormatException('The list changed. Compare again.');
      }
      importListState(
        books,
        status,
        rate: rating ? selected : null,
        chapters: chapters,
        volumes: volumes,
        numberedChapters: numbered,
      );
      note = 'Updated Mana Reader on this PC.';
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: a,
    builder: (context, _) {
      final groups = publicMatches(widget.manager, a.provider);
      return Scaffold(
        appBar: shelfAppBar(a.provider.label),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 650),
            child: ListView(
              padding: const EdgeInsets.all(22),
              children: [
                Text(
                  a.connected
                      ? 'Signed in as ${a.user}'
                      : 'Connect your reading list',
                  style: headline.copyWith(fontSize: 24),
                ),
                const SizedBox(height: 10),
                const Text(
                  'This connection lasts until you sign out or close Mana Server. You decide what to share, one series at a time.',
                ),
                if (busy) const LinearProgressIndicator(),
                if (note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: SelectableText(note),
                  ),
                if (!a.connected) ...[
                  if (a.appId.isEmpty) ...[
                    const SizedBox(height: 18),
                    const Text(
                      'This preview needs a registered desktop client ID. Register the following return address with the service.',
                    ),
                    SelectableText(a.callback),
                    TextField(
                      controller: client,
                      decoration: const InputDecoration(
                        labelText: 'Desktop client ID',
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: a.waiting
                        ? a.disconnect
                        : busy
                        ? null
                        : () => run(() => a.signIn(client.text.trim())),
                    child: Text(
                      a.waiting ? 'Cancel sign-in' : 'Sign in with browser',
                    ),
                  ),
                  ExpansionTile(
                    title: const Text('Use an existing access token'),
                    children: [
                      TextField(
                        controller: token,
                        obscureText: true,
                        enableSuggestions: false,
                        autocorrect: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: const InputDecoration(
                          labelText: 'Access token for this session',
                        ),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => run(() {
                                final value = token.text;
                                token.clear();
                                return a.connect(value);
                              }),
                        child: const Text('Connect'),
                      ),
                    ],
                  ),
                ] else ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: busy
                          ? null
                          : () {
                              token.clear();
                              a.disconnect();
                              setState(() => note = '');
                            },
                      child: const Text('Sign out'),
                    ),
                  ),
                  const Divider(),
                  const Text(
                    'Compare reads the latest rating and progress using the catalog ID. Match your PC books to this service in Mana Server first.',
                  ),
                  if (groups.isEmpty)
                    const ListTile(
                      title: Text(
                        'No matched books in your main Reader library.',
                      ),
                    ),
                  for (final e in groups.entries)
                    ListTile(
                      title: Text(e.value.first.series),
                      subtitle: Text('${e.value.length} matched · ID ${e.key}'),
                      trailing: TextButton(
                        onPressed: busy
                            ? null
                            : () => run(() => compare(e.key, e.value)),
                        child: const Text('Compare'),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
