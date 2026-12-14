import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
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

const _teal = Color(0xff12645d);
const _border = Color(0xffe4deda);
const _secondary = TextStyle(
  color: Color(0xff655f68),
  fontSize: 14,
  height: 1.4,
);

class Connections extends StatelessWidget {
  const Connections(this.shelf, {super.key, this.book});
  final Shelf shelf;
  final Book? book;

  Widget _libraries(BuildContext context) =>
      _section('Remote libraries', 'Import books to read offline.', [
        for (final server in Server.values)
          _entry(
            server.label,
            switch (server) {
              Server.komga => (
                Icons.library_books_outlined,
                'Browse a comic server',
              ),
              Server.webdav => (Icons.cloud_outlined, 'Open a web folder'),
              Server.smb => (
                Icons.folder_shared_outlined,
                'Browse a shared network drive',
              ),
              Server.sftp => (
                Icons.folder_special_outlined,
                'Open a folder over SSH',
              ),
            },
            () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => Browse(server, shelf)),
            ),
            remote: true,
          ),
      ]);

  Widget _catalogs(BuildContext context) => _section(
    'Manga catalogs',
    book == null
        ? 'Find a title or browse a reading list.'
        : 'Search for “${book!.series}” and confirm a match. Your title stays on this device until you search.',
    [
      for (final service in Catalog.values)
        _entry(
          service.label,
          switch (service) {
            Catalog.aniList => (
              Icons.bookmarks_outlined,
              'Title search and reading lists',
            ),
            Catalog.mal => (
              Icons.list_alt_rounded,
              'Title search, reading lists and local exports',
            ),
            Catalog.dex => (Icons.manage_search_rounded, 'Title search'),
          },
          () async {
            final match = await Navigator.push<MatchEntry>(
              context,
              MaterialPageRoute(builder: (_) => SearchCatalog(service, book)),
            );
            if (match != null && book != null && context.mounted) {
              Navigator.pop(context, match);
            }
          },
        ),
    ],
    footer: book == null
        ? 'To link a book, open Book details and choose Match a title.'
        : null,
  );

  Widget _section(
    String title,
    String hint,
    List<Widget> entries, {
    String? footer,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        header: true,
        child: Text(title, style: headline.copyWith(fontSize: 24)),
      ),
      const SizedBox(height: 6),
      Text(hint, style: _secondary),
      const SizedBox(height: 16),
      Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: _border),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          children: [
            for (final (index, entry) in entries.indexed) ...[
              if (index != 0)
                const Divider(height: 1, indent: 72, color: _border),
              entry,
            ],
          ],
        ),
      ),
      if (footer != null)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(footer, style: _secondary),
        ),
    ],
  );

  Widget _entry(
    String label,
    (IconData, String) detail,
    VoidCallback open, {
    bool remote = false,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
    leading: Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: remote ? const Color(0xffe2f4ef) : peach,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(detail.$1, color: remote ? _teal : plum, size: 22),
    ),
    title: Text(
      label,
      style: const TextStyle(fontWeight: FontWeight.w600, color: ink),
    ),
    subtitle: Text(detail.$2, style: _secondary),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: open,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(book == null ? 'Connections' : 'Match a title')),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, box) {
          final wide =
              book == null &&
              box.maxWidth >= 860 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18;
          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1080 : 660),
              child: ListView(
                padding: EdgeInsets.all(wide ? 28 : 18),
                children: [
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _libraries(context)),
                        const SizedBox(width: 28),
                        Expanded(child: _catalogs(context)),
                      ],
                    )
                  else ...[
                    if (book == null) ...[
                      _libraries(context),
                      const SizedBox(height: 28),
                    ],
                    _catalogs(context),
                  ],
                  const SizedBox(height: 20),
                  const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_outline_rounded, color: _teal, size: 18),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Credentials stay in memory for this session. Remote files and reading lists are read-only.',
                          style: _secondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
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
  padding: const EdgeInsets.only(bottom: 16),
  child: TextField(
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    obscureText: secret,
    decoration: InputDecoration(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xffc4bdc8)),
      ),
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
        scrollable: true,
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
      body: SafeArea(
        child: Center(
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
                if (service == Catalog.mal && offline != null)
                  const SizedBox(height: 16),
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
                  const SizedBox(height: 12),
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
                FilledButton.icon(
                  onPressed: busy ? null : () => search(1),
                  icon: Icon(
                    offline == null && list ? Icons.list_alt : Icons.search,
                  ),
                  label: Text(
                    offline != null
                        ? 'Filter local list'
                        : list
                        ? 'View list'
                        : 'Search ${service.label}',
                  ),
                ),
                const SizedBox(height: 12),
                if (busy) const LinearProgressIndicator(),
                if (message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Semantics(liveRegion: true, child: Text(message)),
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
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (page > 1)
                      TextButton(
                        onPressed: busy ? null : () => search(page - 1),
                        child: const Text('Previous'),
                      ),
                    if (page > 1 || hits.length == 20)
                      Text('Page $page', style: _secondary),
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
            scrollable: true,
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

  Widget _navigation(Server kind) => PinnedHeaderSliver(
    child: Material(
      color: cream,
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          if (history.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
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
            ),
            const Divider(height: 1, color: _border),
          ],
        ],
      ),
    ),
  );

  Widget _signIn(Server kind) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field(address, 'Server address', hint: kind.example),
          field(
            user,
            kind == Server.komga ? 'Username (blank for API key)' : 'Username',
          ),
          field(
            secret,
            kind == Server.komga ? 'Password or API key' : 'Password',
            secret: true,
          ),
          Text(switch (kind) {
            Server.smb =>
              'Use a trusted network and a signed SMB share. Domain accounts can use DOMAIN\\user.',
            Server.sftp =>
              'You will be asked to verify the host key before password authentication.',
            _ => 'Use HTTPS. Include the server base path, without a filename.',
          }, style: _secondary),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: busy ? null : () => navigate(),
            icon: const Icon(Icons.link_rounded),
            label: const Text('Connect'),
          ),
        ],
      ),
    ),
  );

  Widget _files() => SliverList.builder(
    itemCount: items.length,
    itemBuilder: (_, i) {
      final item = items[i];
      return ListTile(
        title: Text(item.name),
        leading: Icon(
          item.folder ? Icons.folder_outlined : Icons.menu_book,
          color: _teal,
        ),
        trailing: Icon(
          item.folder ? Icons.chevron_right : Icons.download_outlined,
        ),
        onTap: busy
            ? null
            : () => item.folder
                  ? navigate(path: item.path)
                  : navigate(download: item),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final kind = widget.server;
    return Scaffold(
      appBar: AppBar(title: Text(kind.label)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CustomScrollView(
              key: ValueKey(history.length),
              slivers: [
                if (busy || message.isNotEmpty || history.isNotEmpty)
                  _navigation(kind),
                if (history.isEmpty) _signIn(kind) else _files(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
