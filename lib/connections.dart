import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'catalog.dart';
import 'services.dart';
import 'remote.dart';

extension ServerName on Server {
  String get label => ['Komga', 'WebDAV', 'SMB', 'SFTP'][index];
  String get example => [
    'https://books.example.com',
    'https://server.example.com/dav/',
    'smb://computer/share',
    'sftp://server/home/books',
  ][index];
}

class Connections extends StatelessWidget {
  const Connections(this.shelf, {super.key, this.book});
  final Shelf shelf;
  final Book? book;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(book == null ? 'Connections' : 'Match a title')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (book == null) ...[
              const Text(
                'Remote libraries',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const Text(
                'Browse a server and import selected files for offline reading.',
              ),
              for (final server in Server.values)
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(server.label),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => Browse(server, shelf)),
                  ),
                ),
              const Divider(height: 32),
            ],
            const Text(
              'Manga catalogs',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            Text(
              book == null
                  ? 'Look up titles or read a tracking list. To link a book, open its details and choose Match a title.'
                  : 'Search for “${book!.series}” and confirm a match. Your library stays private until you search.',
            ),
            for (final service in Catalog.values)
              ListTile(
                leading: const Icon(Icons.manage_search),
                title: Text(service.label),
                subtitle: Text(
                  service == Catalog.dex
                      ? 'Title search'
                      : 'Title search and reading lists',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final match = await Navigator.push<MatchEntry>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SearchCatalog(service, book),
                    ),
                  );
                  if (match != null && book != null && context.mounted) {
                    Navigator.pop(context, match);
                  }
                },
              ),
            const SizedBox(height: 16),
            const Text(
              'Credentials stay in memory for this screen only. Remote files and reading lists are read-only.',
              style: TextStyle(fontSize: 13),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget field(
  TextEditingController controller,
  String label, {
  String? hint,
  bool secret = false,
}) => Padding(
  padding: const EdgeInsets.only(bottom: 14),
  child: TextField(
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    obscureText: secret,
    decoration: InputDecoration(
      border: const OutlineInputBorder(),
      labelText: label,
      hintText: hint,
    ),
  ),
);

class SearchCatalog extends StatefulWidget {
  const SearchCatalog(this.service, this.book, {super.key});
  final Catalog service;
  final Book? book;
  @override
  State<SearchCatalog> createState() => _SearchState();
}

class _SearchState extends State<SearchCatalog> {
  final client = http.Client();
  late final title = TextEditingController(text: widget.book?.series);
  final user = TextEditingController(),
      keyField = TextEditingController(),
      token = TextEditingController();
  List<MatchEntry> hits = [];
  List<MatchEntry>? offline;
  Future<void> openList() async {
    final result = await FilePicker.platform.pickFiles();
    if (result == null || !mounted) {
      return;
    }
    setState(() {
      busy = true;
      message = '';
      hits = [];
      page = 1;
    });
    try {
      final entries = await readMalExport(File(result.files.single.path!));
      if (!mounted) {
        return;
      }
      setState(() {
        offline = entries;
        hits = entries.take(20).toList();
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => message =
              'Choose a MyAnimeList manga XML or XML.GZ export under 32 MiB.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  bool list = false, busy = false;
  int page = 1;
  String message = '';
  @override
  void dispose() {
    client.close();
    for (final c in [title, user, keyField, token]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> search(int next) async {
    if (offline != null) {
      final filter = title.text.toLowerCase().trim();
      setState(() {
        page = next;
        hits = offline!
            .where((entry) => entry.name.toLowerCase().contains(filter))
            .skip((page - 1) * 20)
            .take(20)
            .toList();
        message = hits.isEmpty ? 'No more matching entries.' : '';
      });
      return;
    }
    final q = (list ? user : title).text.trim();
    if (!list && q.isEmpty) {
      setState(() => message = 'Enter a title.');
      return;
    }
    if (list && q.isNotEmpty && !RegExp(r'^[\w-]+$').hasMatch(q)) {
      setState(() => message = 'Use a username, not a profile address.');
      return;
    }
    setState(() {
      busy = true;
      message = '';
      hits = [];
    });
    try {
      final results = await lookup(
        client,
        widget.service,
        q,
        clientId: keyField.text.trim(),
        token: token.text.trim(),
        list: list,
        page: next,
      );
      if (mounted) {
        setState(() {
          page = next;
          hits = results;
          message = results.isEmpty ? 'No results on this page.' : '';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => message = e is FormatException
              ? e.message
              : 'Could not connect to the catalog.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> select(MatchEntry hit) async {
    if (widget.book == null) {
      await launchUrl(
        Uri.parse(hit.link),
        mode: LaunchMode.externalApplication,
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Link this edition?'),
        content: Text(
          'Save the ${widget.service.label} link and use “${hit.name}” as the series title for this book? Its issue number will stay the same.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Link book'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      Navigator.pop(context, hit);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    return Scaffold(
      appBar: AppBar(title: Text(service.label)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              if (service == Catalog.mal)
                OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : offline == null
                      ? openList
                      : () => setState(() {
                          offline = null;
                          hits = [];
                          page = 1;
                          message = '';
                        }),
                  icon: const Icon(Icons.list_alt),
                  label: Text(
                    offline == null
                        ? 'Open local manga list (.xml or .xml.gz)'
                        : 'Close local list · ${offline!.length} titles',
                  ),
                ),
              if (offline == null && service != Catalog.dex) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Browse a reading list'),
                  value: list,
                  onChanged: busy
                      ? null
                      : (v) => setState(() {
                          list = v;
                          hits = [];
                          page = 1;
                          message = '';
                        }),
                ),
                if (service == Catalog.mal)
                  field(
                    keyField,
                    'MyAnimeList API client ID',
                    hint: 'Required without a token',
                  ),
                if (list || service == Catalog.mal)
                  field(token, 'Optional OAuth access token', secret: true),
              ],
              if (offline == null && list)
                field(
                  user,
                  'Username',
                  hint: 'Leave blank for your token’s account',
                )
              else
                field(title, 'Manga title'),
              if (offline == null && service == Catalog.mal && !list)
                TextButton(
                  onPressed: () => launchUrl(
                    Uri.https('myanimelist.net', '/manga.php', {
                      'q': title.text.trim(),
                    }),
                    mode: LaunchMode.externalApplication,
                  ),
                  child: const Text(
                    'Search on MyAnimeList without an API key ↗',
                  ),
                ),
              FilledButton(
                onPressed: busy ? null : () => search(1),
                child: Text(
                  offline != null
                      ? 'Filter local list'
                      : list
                      ? 'View list'
                      : 'Search ${service.label}',
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(message),
                ),
              for (final hit in hits)
                ListTile(
                  title: Text(hit.name),
                  subtitle: Text(hit.info),
                  trailing: Icon(
                    widget.book == null ? Icons.open_in_new : Icons.link,
                  ),
                  onTap: () => select(hit),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (page > 1)
                    TextButton(
                      onPressed: busy ? null : () => search(page - 1),
                      child: const Text('Previous'),
                    ),
                  if (hits.length == 20)
                    TextButton(
                      onPressed: busy ? null : () => search(page + 1),
                      child: const Text('Next'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class Browse extends StatefulWidget {
  const Browse(this.server, this.shelf, {super.key});
  final Server server;
  final Shelf shelf;
  @override
  State<Browse> createState() => _BrowseState();
}

class _BrowseState extends State<Browse> {
  final address = TextEditingController(),
      user = TextEditingController(),
      secret = TextEditingController();
  Remote? remote;
  List<Item> items = [];
  final history = <String>[];
  String message = '';
  bool busy = false;
  @override
  void dispose() {
    remote?.close();
    address.dispose();
    user.dispose();
    secret.dispose();
    super.dispose();
  }

  Future<bool> verify(String fingerprint) async {
    if (!mounted) {
      return false;
    }
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Verify SFTP host key'),
            content: SelectableText(
              'Compare this fingerprint with the one supplied by your server administrator before connecting.\n\n$fingerprint',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Matches'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> navigate({
    String? path,
    bool back = false,
    Item? download,
  }) async {
    setState(() {
      message = '';
      busy = true;
    });
    try {
      if (remote == null) {
        remote = Remote(
          widget.server,
          Uri.parse(address.text.trim()),
          user.text.trim(),
          secret.text,
        );
        await remote!.connect(verify);
      }
      if (!mounted) {
        await remote!.close();
        return;
      }
      if (download != null) {
        final b = await widget.shelf.add(download.name, remote!.read(download));
        message = b == null ? 'Already in library' : 'Added ${b.title}';
      } else {
        final key = back ? history[history.length - 2] : path ?? remote!.root;
        items = await remote!.list(key);
        if (back) {
          history.removeLast();
        } else {
          history.add(key);
        }
        if (items.isEmpty) {
          message = 'No supported books here.';
        }
      }
    } catch (e) {
      if (history.isEmpty) {
        await remote?.close();
        remote = null;
      }
      message = e is FormatException
          ? e.message
          : 'Could not complete the request. Check the server, credentials and file permissions.';
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.server;
    return Scaffold(
      appBar: AppBar(title: Text(kind.label)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(message),
                ),
              if (history.isEmpty)
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      field(address, 'Server address', hint: kind.example),
                      field(
                        user,
                        kind == Server.komga
                            ? 'Username (blank for API key)'
                            : 'Username',
                      ),
                      field(
                        secret,
                        kind == Server.komga
                            ? 'Password or API key'
                            : 'Password',
                        secret: true,
                      ),
                      Text(switch (kind) {
                        Server.smb =>
                          'Use a trusted network and a signed SMB share. Domain accounts can use DOMAIN\\user.',
                        Server.sftp =>
                          'You will be asked to verify the host key before password authentication.',
                        _ =>
                          'Use HTTPS. Include the server base path, without a filename.',
                      }),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: busy ? null : () => navigate(),
                        child: const Text('Connect'),
                      ),
                    ],
                  ),
                )
              else ...[
                Row(
                  children: [
                    if (history.length > 1)
                      IconButton(
                        tooltip: 'Previous',
                        onPressed: busy ? null : () => navigate(back: true),
                        icon: const Icon(Icons.arrow_back),
                      ),
                    Expanded(
                      child: Text(
                        kind == Server.komga
                            ? 'Page ${history.length}'
                            : history.last,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (kind == Server.komga && remote!.more)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => navigate(path: history.length.toString()),
                        child: const Text('Next'),
                      ),
                  ],
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final item = items[i];
                      return ListTile(
                        title: Text(item.name),
                        leading: Icon(
                          item.folder ? Icons.folder_outlined : Icons.menu_book,
                        ),
                        trailing: Icon(
                          item.folder
                              ? Icons.chevron_right
                              : Icons.download_outlined,
                        ),
                        onTap: busy
                            ? null
                            : () => item.folder
                                  ? navigate(path: item.path)
                                  : navigate(download: item),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
