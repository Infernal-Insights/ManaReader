import 'package:flutter/material.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'desktop_access.dart';
import 'catalog.dart';
import 'categories.dart';
import 'category_dialogs.dart';
import 'services.dart';
import 'remote.dart';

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

const _teal = Color(0xff12645d);
const _border = Color(0xffe4deda);
const _secondary = TextStyle(
  color: Color(0xff655f68),
  fontSize: 14,
  height: 1.4,
);

class Connections extends StatelessWidget {
  const Connections(
    this.shelf, {
    super.key,
    this.book,
    required this.onReceive,
    required this.onSources,
  });
  final VoidCallback onReceive, onSources;
  final Shelf shelf;
  final Book? book;

  Widget _libraries(BuildContext context) => _section(
    'Import from a server',
    'Choose books to copy here for offline reading.',
    [
      for (final server in Server.values)
        _entry(
          server.label,
          switch (server) {
            Server.komga => (
              Icons.library_books_outlined,
              'Browse a personal comic server',
            ),
            Server.webdav => (
              Icons.cloud_outlined,
              'A web folder on your server',
            ),
            Server.smb => (
              Icons.folder_shared_outlined,
              'A shared Windows folder or network drive',
            ),
            Server.sftp => (
              Icons.folder_special_outlined,
              'Files on a server with SSH access',
            ),
          },
          () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => Browse(server, shelf)),
          ),
          remote: true,
        ),
    ],
  );

  Widget _catalogs(BuildContext context) => _section(
    book == null ? 'Explore manga catalogs' : 'Choose a catalog',
    book == null
        ? 'Browse titles and lists. No books are downloaded.'
        : 'Search for “${book!.series}” and confirm a match. Your title stays on this device until you search.',
    [
      for (final service in Catalog.values)
        if (service != Catalog.dex || !storeBuild)
          _entry(
            service.label,
            switch (service) {
              Catalog.aniList => (
                Icons.bookmarks_outlined,
                'Search by title or view a list by username',
              ),
              Catalog.mal => (
                Icons.list_alt_rounded,
                storeBuild
                    ? 'Open a local manga list export'
                    : 'Open a list export or look up titles online',
              ),
              Catalog.dex => (
                Icons.manage_search_rounded,
                'Search titles and check publication status',
              ),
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
        ? 'To link a book, open its menu in your library and choose Match a title.'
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
    Widget? leading,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
    leading:
        leading ??
        Container(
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

  Widget _devices(BuildContext context, bool wide) {
    final wifi = _entry('Wi-Fi transfer', (
      Icons.wifi_rounded,
      'Receive books on this device',
    ), onReceive);
    final desktop = _entry(
      hasManaShelf ? 'ManaShelf' : 'Get Mana Reader for Windows',
      (
        Icons.computer,
        hasManaShelf
            ? 'Watch folders and connect qBittorrent'
            : 'Organize books on your PC and send them here',
      ),
      () {
        Navigator.pop(context);
        onSources();
      },
      leading: const BrandMark('manashelf', 40),
    );
    return Material(
      color: const Color(0xfff1ebfd),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: wide
          ? Row(
              children: [
                Expanded(child: wifi),
                const SizedBox(
                  height: 40,
                  child: VerticalDivider(color: Color(0xffd3c6ef)),
                ),
                Expanded(child: desktop),
              ],
            )
          : Column(
              children: [
                wifi,
                const Divider(height: 1, indent: 72, color: Color(0xffd3c6ef)),
                desktop,
              ],
            ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(book == null ? 'Connections' : 'Match a title')),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, box) {
          final wide =
              book == null &&
              box.maxWidth >= 800 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18;
          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1080 : 660),
              child: ListView(
                padding: EdgeInsets.all(wide ? 28 : 18),
                children: [
                  if (book == null) ...[
                    _devices(context, wide),
                    const SizedBox(height: 24),
                  ],
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _libraries(context)),
                        const SizedBox(width: 28),
                        Expanded(child: _catalogs(context)),
                      ],
                    )
                  else if (book != null)
                    _catalogs(context)
                  else
                    _NarrowGroups(
                      servers: _libraries(context),
                      catalogs: _catalogs(context),
                    ),
                  const SizedBox(height: 20),
                  const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_outline_rounded, color: _teal, size: 18),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Passwords and tokens stay in memory for this session. Your remote files and lists are read-only.',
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

class _NarrowGroups extends StatefulWidget {
  const _NarrowGroups({required this.servers, required this.catalogs});
  final Widget servers, catalogs;
  @override
  State<_NarrowGroups> createState() => _NarrowGroupsState();
}

class _NarrowGroupsState extends State<_NarrowGroups> {
  bool catalogs = false;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('Servers')),
          ButtonSegment(value: true, label: Text('Catalogs')),
        ],
        selected: {catalogs},
        onSelectionChanged: (v) => setState(() => catalogs = v.first),
      ),
      const SizedBox(height: 20),
      catalogs ? widget.catalogs : widget.servers,
    ],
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
        showCheckmark: false,
        selectedColor: peach,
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
                      selectedColor: peach,
                      backgroundColor: Colors.white,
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
  const SearchCatalog(this.service, this.book, {super.key});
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

  late _Mode mode = widget.service == Catalog.mal ? _Mode.export : _Mode.title;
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
    if (useToken && token.text.trim().isEmpty) {
      setState(
        () => message = 'Enter an access token or change the sign-in method.',
      );
      return;
    }
    if (list && q.isEmpty && !useToken) {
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
        token: useToken ? token.text.trim() : '',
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
      appBar: AppBar(title: Text(service.label)),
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
                      useToken ? 'Username (optional)' : 'Username',
                      hint: useToken ? 'Leave blank for your account' : null,
                    )
                  else
                    input(title, 'Manga title'),
                  if (service == Catalog.mal || list) ...[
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
  bool busy = false, apiKey = false;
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

  Future<void> disconnect() async {
    final session = remote;
    setState(() {
      remote = null;
      history.clear();
      items = [];
      secret.clear();
      message = '';
    });
    await session?.close();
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
        remote = Remote(
          widget.server,
          uri,
          apiKey ? '' : user.text.trim(),
          apiKey ? secret.text.trim() : secret.text,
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
        if (!mounted) return;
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(
                    Icons.check_circle_outline,
                    color: _teal,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Connected to ${remote!.base.host}',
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
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Import saves a copy on this device. The server keeps the original.',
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
              const Icon(Icons.link, color: _teal, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  kind.example,
                  style: const TextStyle(color: _teal),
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
            'Your credentials are used for this session only. Choose which books to import after connecting.',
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
          color: _teal,
        ),
        trailing: item.folder
            ? const Icon(Icons.chevron_right)
            : const Text(
                'Import',
                style: TextStyle(color: plum, fontWeight: FontWeight.w600),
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
