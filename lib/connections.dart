import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'catalog.dart';
import 'categories.dart';
import 'category_dialogs.dart';
import 'manager.dart';
import 'reading_accounts_page.dart';
import 'curation_page.dart';
import 'wifi_sync.dart';
import 'wifi_page.dart';
import 'services.dart';
import 'remote.dart';
import 'feed_page.dart';
import 'collection_health.dart';
import 'translation_page.dart';
import 'shelf_downloads.dart';

extension ServerName on Server {
  String get label => ['Komga', 'WebDAV', 'SMB', 'SFTP'][index];
  String get instructions => switch (this) {
    Server.komga =>
      'Use the HTTPS address of your Komga library, including any base path. Your account needs permission to download books.',
    Server.webdav =>
      'Copy the HTTPS folder address from your provider’s WebDAV settings. Use the account or app password for that folder.',
    Server.smb =>
      'Enter the computer name and shared folder on your trusted network. Use a Windows account with read access to the share.',
    Server.sftp =>
      'Use the host and folder path from your server administrator. You’ll verify the host key before sending your password.',
  };
  String get example => [
    'https://books.example.com',
    'https://server.example.com/dav/',
    'smb://computer/share',
    'sftp://server/home/books',
  ][index];
}

const _secondary = TextStyle(color: muted, fontSize: 14, height: 1.4);

// A pane in Mana Server. The desktop keeps the current file selection and owns
// the manager while individual services open their own detail screens.
class Connections extends StatelessWidget {
  const Connections({
    super.key,
    required this.manager,
    required this.onFolders,
    required this.onSettings,
    required this.onTorrent,
    required this.onSend,
    required this.onMatch,
    required this.selectedCount,
    this.reader,
  });

  final Manager manager;
  final VoidCallback onFolders, onMatch;
  final VoidCallback? onSend, onTorrent, onSettings;
  final int selectedCount;
  final Shelf? reader;

  Widget _sources(BuildContext context) {
    final folders = manager.visibleRoots.length;
    final feeds = manager.feeds.length;
    final downloads = manager.downloads;
    return _group('Book sources', [
      _entry(
        'Watched folders',
        Icons.folder_open_rounded,
        folders == 0
            ? 'Watch folders for books without copying them'
            : '$folders watched ${folders == 1 ? "folder" : "folders"} · ${manager.interval == 0 ? "Manual scans" : "Every ${manager.interval} min"}',
        onFolders,
        configured: folders > 0,
      ),
      _entry(
        'RSS feeds',
        Icons.rss_feed_rounded,
        feeds == 0
            ? 'Follow a webcomic and choose issues to download'
            : '$feeds saved ${feeds == 1 ? "feed" : "feeds"} · Check for updates',
        () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => FeedPage(manager)),
        ),
        configured: feeds > 0,
      ),
      _entry(
        'OPDS catalogs',
        Icons.auto_stories_outlined,
        'Browse public OPDS 1 catalogs and download open books',
        () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => FeedPage(manager, opds: true)),
        ),
      ),
      _entry(
        'qBittorrent',
        Icons.downloading_rounded,
        downloads == null
            ? 'Find completed downloads on this PC'
            : 'Set up for this session · ${downloads.category.isEmpty ? "All categories" : downloads.category}',
        onTorrent,
        configured: downloads != null,
      ),
    ]);
  }

  Widget _servers(BuildContext context) => _group('Servers', [
    for (final server in Server.values) _server(context, server),
  ]);

  Widget _server(BuildContext context, Server server) {
    final host = manager.sessions.host(server);
    final (icon, description) = switch (server) {
      Server.komga => (
        Icons.library_books_outlined,
        'Connect to a comic server and download books',
      ),
      Server.webdav => (Icons.cloud_outlined, 'Connect to a shared web folder'),
      Server.smb => (
        Icons.folder_shared_outlined,
        'Connect to a shared folder on your network',
      ),
      Server.sftp => (
        Icons.dns_outlined,
        'Browse a server using SSH file transfer',
      ),
    };
    return _entry(
      server.label,
      icon,
      host == null ? description : 'Session saved until you quit · $host',
      () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => Browse(server, manager)),
      ),
      configured: host != null,
    );
  }

  Widget _tools(BuildContext context) => _group('Library tools', [
    _entry(
      'Collection review',
      Icons.find_in_page_outlined,
      'Check gaps, compare artwork and group series',
      () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CollectionHealth(manager)),
      ),
    ),
    _entry(
      'Series matches',
      Icons.auto_stories_outlined,
      'Review titles, aliases, genres and cover suggestions',
      () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SeriesPage(manager)),
      ),
    ),
    _entry(
      'Automatic imports',
      Icons.auto_awesome_motion_outlined,
      'Choose what happens after RSS and qBittorrent downloads',
      () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => AutomationPage(manager)),
      ),
    ),
    for (final account in manager.accounts.values)
      _entry(
        '${account.provider.label} account',
        Icons.sync_alt_rounded,
        'Sign in to compare ratings and reading progress',
        () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => AccountPage(manager, account)),
        ),
      ),
    if (reader != null && !reader!.isPrivate)
      _entry(
        'Translation studio',
        Icons.translate_rounded,
        'Translate Japanese books, page ranges or speech bubbles on this PC with Ollama',
        () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => TranslationPage(reader!, manager)),
        ),
      ),
    _entry(
      'Match a title',
      Icons.manage_search_rounded,
      'Find titles and genres for books in your library',
      onMatch,
    ),
    _entry(
      'Title settings',
      Icons.auto_awesome_outlined,
      manager.autoPaused
          ? 'Automatic checks paused · Review settings to resume'
          : '${manager.method.label} · ${manager.automatic ? "Check on each scan" : "Check titles manually"}',
      onSettings,
      configured: manager.automatic,
    ),
    _entry(
      'Download folder',
      Icons.file_download_outlined,
      manager.visibleDownloadPath ?? 'Choose where to save downloaded books',
      () => downloadDirectory(context, manager, choose: true),
      configured: manager.visibleDownloadPath != null,
      detailLines: 3,
    ),
    if (WifiScope.of(context) case final ShelfHost host)
      _entry(
        'Wi-Fi sync',
        Icons.sync_rounded,
        host.openPairing && host.enabled
            ? 'Open pairing · Readers can join without approval'
            : host.devices.isEmpty
            ? 'Pair a reader to share books and reading progress'
            : 'Manage paired readers and shared folders',
        () => openWifi(context, host),
        configured: host.enabled,
      ),
    _entry(
      'Send over Wi-Fi',
      Icons.send_outlined,
      selectedCount == 0
          ? 'Choose books in Files to send to Mana Reader'
          : 'Send $selectedCount selected ${selectedCount == 1 ? "book" : "books"}',
      onSend,
    ),
  ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: manager.sessions,
    builder: (context, _) => LayoutBuilder(
      builder: (context, space) {
        final wide =
            space.maxWidth >= 690 &&
            MediaQuery.textScalerOf(context).scale(14) <= 17;
        final sources = _sources(context);
        final catalogs = _catalogs(context, manager: manager);
        final servers = _servers(context);
        final tools = _tools(context);
        const privacy = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.lock_outline_rounded, color: teal, size: 17),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Passwords and tokens stay in memory. Only you can send changes to a reading list.',
                style: _secondary,
              ),
            ),
          ],
        );
        const gap = SizedBox(height: 20);
        return SingleChildScrollView(
          key: const PageStorageKey('connections'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide) Text('Library connections', style: headline),
              const Text(
                'This list shows your settings and saved sessions. Services may be offline.',
                style: _secondary,
              ),
              const SizedBox(height: 16),
              if (wide) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Column(children: [sources, gap, servers])),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(
                        children: [catalogs, gap, tools, gap, privacy],
                      ),
                    ),
                  ],
                ),
              ] else ...[
                sources,
                gap,
                servers,
                gap,
                catalogs,
                gap,
                tools,
                gap,
                privacy,
              ],
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    ),
  );
}

Widget _group(String title, List<Widget> entries) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Semantics(
      header: true,
      child: Text(title, style: headline.copyWith(fontSize: 21)),
    ),
    const SizedBox(height: 9),
    Material(
      color: paper,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: rule),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          for (final (index, entry) in entries.indexed) ...[
            if (index != 0) const Divider(height: 1, indent: 64, color: rule),
            entry,
          ],
        ],
      ),
    ),
  ],
);

Widget _entry(
  String label,
  IconData icon,
  String detail,
  VoidCallback? open, {
  bool configured = false,
  int? detailLines,
}) => ListTile(
  enabled: open != null,
  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
  horizontalTitleGap: 12,
  minLeadingWidth: 36,
  minVerticalPadding: 9,
  minTileHeight: 64,
  hoverColor: ice,
  focusColor: ice,
  leading: Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(
      color: configured ? mint : ice,
      borderRadius: BorderRadius.circular(11),
    ),
    child: Icon(icon, color: teal, size: 21),
  ),
  title: Text(
    label,
    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
  ),
  subtitle: Text(
    detail,
    style: _secondary.copyWith(fontSize: 13, color: configured ? teal : muted),
    maxLines: detailLines,
    overflow: detailLines == null ? null : TextOverflow.ellipsis,
  ),
  trailing: const Icon(Icons.chevron_right_rounded, color: muted, size: 20),
  onTap: open,
);

Widget _catalogs(BuildContext context, {Book? book, Manager? manager}) =>
    _group(book == null ? 'Manga catalogs' : 'Choose a catalog', [
      for (final service in Catalog.values)
        if (service != Catalog.dex || !storeBuild)
          _entry(
            service.label,
            switch (service) {
              Catalog.aniList => Icons.bookmarks_outlined,
              Catalog.mal => Icons.list_alt_rounded,
              Catalog.dex => Icons.menu_book_rounded,
            },
            switch (service) {
              Catalog.aniList => 'Search titles or view a reading list',
              Catalog.mal =>
                storeBuild
                    ? 'Open a local list export'
                    : 'Open a list export or search online',
              Catalog.dex => 'Find a series and check its status',
            },
            () async {
              final match = await Navigator.push<MatchEntry>(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      SearchCatalog(service, book, manager: manager),
                ),
              );
              if (match != null && book != null && context.mounted) {
                Navigator.pop(context, match);
              }
            },
          ),
    ]);

class CatalogPicker extends StatelessWidget {
  const CatalogPicker(this.book, {super.key, this.manager});
  final Manager? manager;
  final Book book;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: shelfAppBar('Match a title'),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                'Search for “${book.series}” and review the match. Your title stays on this device until you search.',
                style: _secondary,
              ),
              const SizedBox(height: 18),
              _catalogs(context, book: book, manager: manager),
            ],
          ),
        ),
      ),
    ),
  );
}

Widget _choices<T>(
  Map<T, String> options,
  T current,
  ValueChanged<T>? choose,
) => Wrap(
  spacing: 8,
  runSpacing: 4,
  children: [
    for (final option in options.entries)
      ChoiceChip(
        label: Text(option.value),
        showCheckmark: true,
        selectedColor: mint,
        selected: current == option.key,
        onSelected: choose == null
            ? null
            : (yes) {
                if (yes) choose(option.key);
              },
      ),
  ],
);

Widget field(
  TextEditingController controller,
  String label, {
  String? hint,
  bool secret = false,
  bool enabled = true,
  VoidCallback? submit,
  VoidCallback? edited,
}) => Padding(
  padding: const EdgeInsets.only(bottom: 16),
  child: TextField(
    controller: controller,
    enabled: enabled,
    onChanged: edited == null ? null : (_) => edited(),
    textInputAction: submit == null
        ? TextInputAction.next
        : TextInputAction.done,
    onSubmitted: submit == null ? null : (_) => submit(),
    autocorrect: false,
    enableSuggestions: false,
    obscureText: secret,
    decoration: InputDecoration(labelText: label, hintText: hint),
  ),
);

class CatalogMatchDialog extends StatefulWidget {
  const CatalogMatchDialog(this.service, this.book, this.hit, {super.key});

  final Catalog service;
  final Book book;
  final MatchEntry hit;

  @override
  State<CatalogMatchDialog> createState() => _CatalogMatchState();
}

class _CatalogMatchState extends State<CatalogMatchDialog> {
  late final assigned = widget.book
      .labels(BookLabelKind.genre)
      .map(categoryKey)
      .toSet();
  late final choices = widget.hit.genres
      .where((genre) => !assigned.contains(categoryKey(genre)))
      .toSet();
  late final selected = choices.take(remaining).toSet();
  int get remaining => maxCategoriesPerBook - assigned.length;

  Future<void> chooseGenres() async {
    final picked = await chooseBookLabels(
      context,
      kind: BookLabelKind.genre,
      available: choices.toList(),
      initial: selected.toList(),
    );
    if (!mounted || picked == null) return;
    final additions = picked.where((g) => !assigned.contains(categoryKey(g)));
    setState(() {
      choices.addAll(additions);
      selected
        ..clear()
        ..addAll(additions.take(remaining));
    });
  }

  @override
  Widget build(BuildContext context) {
    final hit = widget.hit;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      title: const Text('Link this edition?'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Save the ${widget.service.label} link and use “${hit.name}” as the series title. The issue number stays the same.',
          ),
          if (remaining > 0) ...[
            const SizedBox(height: 16),
            if (choices.isNotEmpty) ...[
              Text(
                'Genres to add',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (choices.length > remaining)
                Text('Select up to $remaining more genres.', style: _secondary),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                children: [
                  for (final genre in choices)
                    FilterChip(
                      label: Text(genre, overflow: TextOverflow.ellipsis),
                      tooltip: genre,
                      shape: const StadiumBorder(),
                      selected: selected.contains(genre),
                      onSelected:
                          !selected.contains(genre) &&
                              selected.length >= remaining
                          ? null
                          : (add) => setState(() {
                              if (add) {
                                selected.add(genre);
                              } else {
                                selected.remove(genre);
                              }
                            }),
                    ),
                ],
              ),
            ] else
              Text(
                hit.genres.isEmpty
                    ? 'This result has no genres. You can choose your own.'
                    : 'These genres are already on this book.',
                style: _secondary,
              ),
            TextButton.icon(
              onPressed: chooseGenres,
              icon: Icon(BookLabelKind.genre.icon, size: 18),
              label: const Text('Choose genres'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop<MatchEntry>(context, (
            name: hit.name,
            link: hit.link,
            info: hit.info,
            genres: selected.toList(),
          )),
          child: const Text('Link book'),
        ),
      ],
    );
  }
}

class SearchCatalog extends StatefulWidget {
  const SearchCatalog(this.service, this.book, {super.key, this.manager});
  final Manager? manager;
  final Catalog service;
  final Book? book;
  @override
  State<SearchCatalog> createState() => _SearchState();
}

enum _Mode { title, list, export }

class _SearchState extends State<SearchCatalog> {
  final client = http.Client();
  late final title = TextEditingController(text: widget.book?.series);
  final user = TextEditingController(),
      keyField = TextEditingController(),
      token = TextEditingController();
  List<MatchEntry> hits = [];
  List<MatchEntry>? offline;
  Future<void> openList() async {
    setState(() => busy = true);
    try {
      final result = await FilePicker.platform.pickFiles();
      if (result == null || !mounted) return;
      final entries = await readMalExport(File(result.files.single.path!));
      if (!mounted) {
        return;
      }
      offline = entries;
      await search(1);
    } catch (_) {
      if (mounted) {
        setState(() {
          message =
              'Choose a MyAnimeList manga XML or XML.GZ export under 32 MiB.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  String get connectedToken =>
      widget.manager?.accounts[widget.service]?.token ?? '';
  late _Mode mode = widget.service == Catalog.mal && connectedToken.isEmpty
      ? _Mode.export
      : _Mode.title;
  bool get list => mode == _Mode.list;
  bool busy = false;
  bool useToken = false;
  void resetResults() {
    hits = [];
    page = 1;
    message = '';
  }

  void changeMode(_Mode value) => setState(() {
    mode = value;
    token.clear();
    useToken = false;
    keyField.clear();
    offline = null;
    resetResults();
  });
  void changeAuth(bool value) => setState(() {
    useToken = value;
    token.clear();
    keyField.clear();
    resetResults();
  });
  Widget input(
    TextEditingController controller,
    String label, {
    bool secret = false,
    String? hint,
  }) => field(
    controller,
    label,
    secret: secret,
    hint: hint,
    enabled: !busy,
    submit: () => search(1),
    edited: () {
      if (hits.isNotEmpty || page > 1 || message.isNotEmpty) {
        setState(resetResults);
      }
    },
  );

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
    if (busy && offline == null) return;
    if (offline != null) {
      final filter = title.text.toLowerCase().trim();
      setState(() {
        page = next;
        hits = offline!
            .where((entry) => entry.name.toLowerCase().contains(filter))
            .skip((page - 1) * 20)
            .take(20)
            .toList();
        message = hits.isEmpty
            ? 'No matches in this list. Clear the title to see all entries.'
            : '';
      });
      return;
    }
    final q = (list ? user : title).text.trim();
    if (!list && q.isEmpty) {
      setState(() => message = 'Enter a title.');
      return;
    }
    if (list && q.isNotEmpty && !RegExp(r'^[\w-]+$').hasMatch(q)) {
      setState(() => message = 'Enter just the username.');
      return;
    }
    if (connectedToken.isEmpty && useToken && token.text.trim().isEmpty) {
      setState(
        () => message = 'Enter an access token or change the sign-in method.',
      );
      return;
    }
    if (list && q.isEmpty && !useToken && connectedToken.isEmpty) {
      setState(() => message = 'Enter a username to view a public list.');
      return;
    }
    FocusScope.of(context).unfocus();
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
        clientId: useToken ? '' : keyField.text.trim(),
        token: connectedToken.isNotEmpty
            ? connectedToken
            : useToken
            ? token.text.trim()
            : '',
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
    final linked = await showDialog<MatchEntry>(
      context: context,
      builder: (_) => CatalogMatchDialog(widget.service, widget.book!, hit),
    );
    if (linked != null && mounted) {
      Navigator.pop(context, linked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    return Scaffold(
      appBar: shelfAppBar(service.label),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700),
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                if (service == Catalog.aniList ||
                    (service == Catalog.mal && !storeBuild)) ...[
                  _choices(
                    {
                      if (service == Catalog.mal) _Mode.export: 'Local export',
                      _Mode.title: 'Find a title',
                      _Mode.list: 'Reading list',
                    },
                    mode,
                    busy ? null : changeMode,
                  ),
                  const SizedBox(height: 16),
                ],
                if (mode == _Mode.export) ...[
                  Text(
                    'Open a MyAnimeList export',
                    style: headline.copyWith(fontSize: 23),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Choose your manga list as an XML or XML.GZ file. It stays on this device and needs no sign-in.',
                    style: _secondary,
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: busy ? null : openList,
                    icon: const Icon(Icons.folder_open_outlined),
                    label: Text(
                      offline == null
                          ? 'Choose list file'
                          : 'Change file · ${offline!.length} titles',
                    ),
                  ),
                  if (offline != null) ...[
                    const SizedBox(height: 20),
                    input(title, 'Filter by title'),
                  ],
                ] else ...[
                  Text(
                    list ? 'View a reading list' : 'Search the catalog',
                    style: headline.copyWith(fontSize: 23),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    list
                        ? 'View progress without changing the list. Use a username for a public list or a token for your account.'
                        : widget.book == null
                        ? 'Select a result to open its page in your browser.'
                        : 'Choose a result to review its title and genres before linking this book.',
                    style: _secondary,
                  ),
                  const SizedBox(height: 18),
                  if (list)
                    input(
                      user,
                      useToken || connectedToken.isNotEmpty
                          ? 'Username (optional)'
                          : 'Username',
                      hint: useToken || connectedToken.isNotEmpty
                          ? 'Leave blank for your account'
                          : null,
                    )
                  else
                    input(title, 'Manga title'),
                  if (connectedToken.isNotEmpty)
                    Text(
                      'Signed in as ${widget.manager!.accounts[service]!.user}',
                    )
                  else if (service == Catalog.mal || list) ...[
                    if (service == Catalog.mal)
                      const Text(
                        'Online access requires a MyAnimeList client ID or OAuth token. Use Local export to skip this step.',
                        style: _secondary,
                      ),
                    _choices(
                      {
                        false: service == Catalog.mal
                            ? 'Client ID'
                            : 'Public list',
                        true: 'Access token',
                      },
                      useToken,
                      busy ? null : changeAuth,
                    ),
                    if (useToken || service == Catalog.mal) ...[
                      const SizedBox(height: 10),
                      if (useToken)
                        input(token, 'OAuth access token', secret: true)
                      else
                        input(keyField, 'MyAnimeList client ID'),
                      const Padding(
                        padding: EdgeInsets.only(bottom: 16),
                        child: Text(
                          'Used for this session only.',
                          style: _secondary,
                        ),
                      ),
                    ] else
                      const SizedBox(height: 12),
                  ],
                ],
                if (mode != _Mode.export || offline != null)
                  FilledButton.icon(
                    onPressed: busy ? null : () => search(1),
                    icon: Icon(list ? Icons.list_alt : Icons.search),
                    label: Text(
                      offline != null
                          ? 'Filter local list'
                          : list
                          ? 'View list'
                          : 'Search ${service.label}',
                    ),
                  ),
                if (service == Catalog.mal && mode == _Mode.title)
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => launchUrl(
                            Uri.https('myanimelist.net', '/manga.php', {
                              'q': title.text.trim(),
                            }),
                            mode: LaunchMode.externalApplication,
                          ),
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('Search the website without a key'),
                  ),
                const SizedBox(height: 12),
                if (busy) const LinearProgressIndicator(),
                if (message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Semantics(liveRegion: true, child: Text(message)),
                  ),
                if (hits.isNotEmpty && mode != _Mode.title)
                  Text(
                    widget.book == null
                        ? 'Select a title to open its page in your browser.'
                        : 'Select a title to review the match.',
                    style: _secondary,
                  ),
                for (final hit in hits)
                  ListTile(
                    title: Text(hit.name),
                    subtitle: Text(
                      [
                        if (hit.info.trim().isNotEmpty) hit.info.trim(),
                        ...hit.genres,
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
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
  const Browse(this.server, this.manager, {super.key, this.clientFactory});
  final Server server;
  final Manager manager;
  final http.Client Function()? clientFactory;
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
  bool busy = false, apiKey = false, keepConnected = false;

  @override
  void initState() {
    super.initState();
    final saved = widget.manager.sessions[widget.server];
    if (saved == null) return;
    remote = saved;
    keepConnected = true;
    address.text = saved.base.toString();
    user.text = saved.user;
    apiKey =
        saved.kind == Server.komga &&
        saved.user.isEmpty &&
        saved.secret.isNotEmpty;
    // Reuse the authenticated client, but always load a fresh listing.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) navigate();
    });
  }

  @override
  void dispose() {
    if (!keepConnected) remote?.close();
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

  void changeRetention(bool? keep) {
    if (keep == true) {
      widget.manager.sessions.keep(remote!);
    } else {
      widget.manager.sessions.release(remote!);
    }
    setState(() => keepConnected = keep == true);
  }

  Future<void> disconnect() async {
    final session = remote!;
    widget.manager.sessions.release(session);
    setState(() {
      keepConnected = false;
      remote = null;
      history.clear();
      items = [];
      secret.clear();
      message = '';
    });
    await session.close();
  }

  Future<void> navigate({
    String? path,
    bool back = false,
    Item? download,
  }) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      message = '';
      busy = true;
    });
    try {
      if (remote == null) {
        final uri = Uri.tryParse(address.text.trim());
        if (uri == null || uri.host.isEmpty) {
          throw FormatException(
            'Enter the full server address, for example ${widget.server.example}',
          );
        }
        if (apiKey && secret.text.trim().isEmpty) {
          throw const FormatException('Enter your Komga API key.');
        }
        if (!apiKey &&
            user.text.trim().isEmpty &&
            (secret.text.isNotEmpty ||
                widget.server == Server.sftp ||
                widget.server == Server.smb)) {
          throw const FormatException('Enter a username for this server.');
        }
        final connecting = Remote(
          widget.server,
          uri,
          apiKey ? '' : user.text.trim(),
          apiKey ? secret.text.trim() : secret.text,
          client: widget.clientFactory?.call(),
        );
        try {
          await connecting.connect(verify);
        } catch (_) {
          await connecting.close();
          rethrow;
        }
        if (!mounted) {
          await connecting.close();
          return;
        }
        remote = connecting;
      }
      if (download != null) {
        final m = widget.manager;
        final folder = await downloadDirectory(context, m);
        if (folder == null || !mounted) return;
        final file = await downloadServerFile(
          folder,
          download.name,
          remote!.read(download),
        );
        m.registerDownload(file);
        message = 'Saved ${file.uri.pathSegments.last} in Files';
      } else {
        final key = back ? history[history.length - 2] : path ?? remote!.root;
        final listing = await remote!.list(key);
        if (!mounted) return;
        items = listing;
        secret.clear();
        if (back) {
          history.removeLast();
        } else {
          history.add(key);
        }
        if (items.isEmpty) {
          message = 'No supported books in this location.';
        }
      }
    } catch (e) {
      if (!mounted) return;
      if (history.isEmpty && remote != null) {
        await disconnect();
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
      color: canvas,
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.dns_outlined, color: teal, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Browsing ${remote!.base.host}',
                      overflow: TextOverflow.ellipsis,
                      style: _secondary,
                    ),
                  ),
                  TextButton(
                    onPressed: busy ? null : disconnect,
                    child: const Text('Disconnect'),
                  ),
                ],
              ),
            ),
            CheckboxListTile(
              value: keepConnected,
              onChanged: busy ? null : changeRetention,
              title: const Text('Keep connected until I quit'),
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Downloads appear in Mana Server under Files. The server keeps the original.',
                style: _secondary,
              ),
            ),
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
            const Divider(height: 1, color: rule),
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
          Text(
            'Connect to ${kind.label}',
            style: headline.copyWith(fontSize: 24),
          ),
          const SizedBox(height: 8),
          Text(kind.instructions, style: _secondary),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.link, color: teal, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  kind.example,
                  style: const TextStyle(color: teal),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          field(address, 'Server address', enabled: !busy),
          if (kind == Server.komga) ...[
            _choices<bool>(
              const {false: 'Account', true: 'API key'},
              apiKey,
              busy
                  ? null
                  : (value) => setState(() {
                      apiKey = value;
                      secret.clear();
                      message = '';
                    }),
            ),
            const SizedBox(height: 12),
          ],
          if (!apiKey)
            field(
              user,
              'Username',
              enabled: !busy,
              hint: kind == Server.smb ? r'DOMAIN\user' : null,
            ),
          field(
            secret,
            apiKey ? 'Komga API key' : 'Password',
            secret: true,
            enabled: !busy,
            submit: () => navigate(),
          ),
          FilledButton.icon(
            onPressed: busy ? null : () => navigate(),
            icon: const Icon(Icons.link_rounded),
            label: Text(busy ? 'Connecting…' : 'Connect'),
          ),
          const SizedBox(height: 12),
          const Text(
            'Your credentials are used for this session only. Choose which books to download after connecting.',
            style: _secondary,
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
        title: Text(item.name, maxLines: 3, overflow: TextOverflow.ellipsis),
        leading: Icon(
          item.folder ? Icons.folder_outlined : Icons.menu_book,
          color: teal,
        ),
        trailing: item.folder
            ? const Icon(Icons.chevron_right)
            : const Text(
                'Download',
                style: TextStyle(color: teal, fontWeight: FontWeight.w600),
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
      appBar: shelfAppBar(kind.label),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CustomScrollView(
              key: ValueKey(history.length),
              slivers: [
                if (busy || message.isNotEmpty || history.isNotEmpty)
                  _navigation(kind),
                if (history.isNotEmpty)
                  _files()
                else if (keepConnected)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text('Opening ${remote!.base.host}…'),
                    ),
                  )
                else
                  _signIn(kind),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
