import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'brand.dart';
import 'wifi_sync.dart';

/// The parent rebuilds us for progress events. Keep filtering and grouping
/// out of the per-chunk path, and only build visible rows.
class PcLibrary extends StatefulWidget {
  const PcLibrary(this.link, {super.key, required this.settings});
  final ReaderLink link;
  final VoidCallback settings;

  @override
  State<PcLibrary> createState() => _PcLibraryState();
}

class _PcLibraryState extends State<PcLibrary> {
  ReaderLink get link => widget.link;
  final selected = <String>{};
  final input = TextEditingController();
  final scroll = ScrollController();
  String query = '', filter = 'All';
  int version = -1;
  bool selecting = false;
  var visible = <RemoteTitle>[];
  final byId = <String, RemoteTitle>{};

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void updateFilter(String text, String tab) {
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      query = text.trim().toLowerCase();
      filter = tab;
      version = -1;
    });
  }

  void rebuildBooks() {
    if (version == link.catalogVersion) return;
    version = link.catalogVersion;
    byId.clear();
    visible = [];
    final words = query.split(RegExp(r'\s+'));
    for (final item in link.catalog) {
      final onDevice = link.local(item) != null;
      if (!onDevice) byId[item.id] = item;
      if ((filter == 'On device' && !onDevice) ||
          (filter == 'On server only' && onDevice)) {
        continue;
      }
      if (query.isEmpty || words.every(item.searchable.contains)) {
        visible.add(item);
      }
    }
    selected.removeWhere((id) => !byId.containsKey(id));
  }

  void toggle(RemoteTitle item) {
    if (link.local(item) != null) return;
    setState(() {
      selecting = true;
      if (!selected.remove(item.id)) selected.add(item.id);
    });
  }

  String size(int bytes) {
    if (bytes >= 1 << 30) {
      return '${(bytes / (1 << 30)).toStringAsFixed(1)} GiB';
    }
    if (bytes >= 1 << 20) {
      return '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';
    }
    return '${(bytes / 1024).ceil()} KiB';
  }

  Future<void> follow(RemoteTitle item) async {
    if (!link.followed(item)) {
      final volumes = link.catalog.where(
        (e) => e.collection == item.collection && link.local(e) == null,
      );
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text('Follow ${item.series}?'),
          content: Text(
            'Download ${volumes.length} available books (${size(volumes.fold<int>(0, (n, e) => n + e.size))}) and new volumes when you sync, up to your storage limit.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Follow series'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true || link.busy) return;
    }
    link.follow(item);
  }

  Widget row(int index) {
    final item = visible[index];
    final local = link.local(item);
    final conflict = link.conflicts[item.id];
    final active = link.transferring == item.id;
    final pending = link.queued(item);
    final group =
        item.series.isNotEmpty &&
        (index == 0 || visible[index - 1].collection != item.collection);
    final ext = p.extension(item.name).replaceFirst('.', '').toUpperCase();
    final details = [
      ext,
      size(item.size),
      if (local != null) 'On device' else if (pending && !active) 'Queued',
    ].join(' · ');
    final action = local != null
        ? OutlinedButton(
            onPressed: link.busy || selecting
                ? null
                : () => Navigator.pop(context, local),
            child: const Text('Read'),
          )
        : active
        ? const Padding(
            padding: EdgeInsets.all(12),
            child: SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : selecting
        ? Checkbox(
            value: selected.contains(item.id),
            onChanged: (_) => toggle(item),
          )
        : pending && item.ticket != null
        ? TextButton(
            onPressed: link.busy ? null : () => link.sync(manual: true),
            child: const Text('Sync now'),
          )
        : FilledButton(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: link.busy ? null : () => link.download(item),
            child: Text(pending ? 'Cancel' : 'Download'),
          );
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.title,
          style: const TextStyle(fontWeight: FontWeight.w700, color: ink),
        ),
        if (item.title != item.name)
          Text(
            item.name,
            style: const TextStyle(fontSize: 12, color: muted),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        const SizedBox(height: 4),
        Text(
          details,
          style: TextStyle(
            fontSize: 13,
            color: local == null ? muted : teal,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (group)
          Container(
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              color: ice,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    item.series,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: ink,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: link.busy ? null : () => follow(item),
                  child: Text(
                    link.followed(item) ? 'Unfollow' : 'Follow series',
                  ),
                ),
              ],
            ),
          ),
        InkWell(
          onLongPress: local == null ? () => toggle(item) : null,
          onTap: selecting && local == null ? () => toggle(item) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: LayoutBuilder(
              builder: (c, box) =>
                  box.maxWidth < MediaQuery.textScalerOf(c).scale(290)
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [label, action],
                    )
                  : Row(
                      children: [
                        Expanded(child: label),
                        const SizedBox(width: 10),
                        action,
                      ],
                    ),
            ),
          ),
        ),
        if (conflict != null) ...[
          const Text(
            'Both copies changed. Choose the progress, ratings and bookmarks to keep.',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: link.busy ? null : () => link.resolve(item, false),
                child: Text('Reader · page ${conflict.reader}'),
              ),
              TextButton(
                onPressed: link.busy ? null : () => link.resolve(item, true),
                child: Text('Server · page ${conflict.pc}'),
              ),
            ],
          ),
        ],
        const Divider(height: 1),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    rebuildBooks();
    final list = selected.map((id) => byId[id]!).toList();
    final total = list.fold<int>(0, (n, item) => n + item.size);
    final empty = link.catalog.isEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              BrandMark('manaserver', 28),
              SizedBox(width: 8),
              Text(manaServerName),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Sync now',
            onPressed: link.busy ? null : () => link.sync(manual: true),
            icon: const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: 'Wi-Fi sync settings',
            onPressed: widget.settings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      bottomNavigationBar: !selecting
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 16,
                ),
                child: FilledButton.icon(
                  icon: const Icon(Icons.download_rounded),
                  label: Text(
                    list.isEmpty
                        ? 'Select books to download'
                        : 'Download ${list.length} · ${size(total)}',
                  ),
                  onPressed: link.busy || list.isEmpty
                      ? null
                      : () {
                          setState(() {
                            selecting = false;
                            selected.clear();
                          });
                          link.downloadBooks(list);
                        },
                ),
              ),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 850),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Server ID ${shortId(link.pc!)}',
                              style: const TextStyle(
                                color: teal,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              link.status.isEmpty
                                  ? 'Looking for Mana Server…'
                                  : link.status,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (!link.busy)
                        TextButton(
                          onPressed: () => link.sync(manual: true),
                          child: const Text('Sync now'),
                        ),
                    ],
                  ),
                ),
                if (link.busy) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => link.sync(manual: true),
                    child: CustomScrollView(
                      controller: scroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (link.skipped > 0)
                                  Text(
                                    '${link.skipped} unsupported entries skipped.',
                                  ),
                                if (!empty) ...[
                                  TextField(
                                    controller: input,
                                    textInputAction: TextInputAction.search,
                                    onChanged: (s) => updateFilter(s, filter),
                                    decoration: InputDecoration(
                                      prefixIcon: const Icon(Icons.search),
                                      hintText: 'Title, series or filename',
                                      suffixIcon: query.isEmpty
                                          ? null
                                          : IconButton(
                                              tooltip: 'Clear search',
                                              onPressed: () {
                                                input.clear();
                                                updateFilter('', filter);
                                              },
                                              icon: const Icon(Icons.close),
                                            ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      for (final tab in [
                                        'All',
                                        'On server only',
                                        'On device',
                                      ])
                                        ChoiceChip(
                                          showCheckmark: false,
                                          label: Text(tab),
                                          selected: filter == tab,
                                          onSelected: (_) =>
                                              updateFilter(input.text, tab),
                                        ),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${visible.length} ${visible.length == 1 ? "book" : "books"}',
                                          style: const TextStyle(color: muted),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () => setState(() {
                                          selecting = !selecting;
                                          selected.clear();
                                        }),
                                        child: Text(
                                          selecting ? 'Cancel' : 'Select books',
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (visible.isEmpty)
                                    const Text(
                                      'No books match. Try another search or choose All.',
                                    ),
                                ] else if (!link.busy) ...[
                                  const SizedBox(height: 24),
                                  const BrandMark('manaserver', 48),
                                  const SizedBox(height: 16),
                                  Text(
                                    link.hasCatalog
                                        ? 'No books shared yet'
                                        : 'Connect to Mana Server',
                                    style: headline.copyWith(fontSize: 23),
                                  ),
                                  const SizedBox(height: 10),
                                  const Text(
                                    'Keep Mana Server open on the same Wi-Fi. In Connections → Wi-Fi sync, select this reader and check your library or a watched folder. Then tap Sync now here.',
                                  ),
                                  TextButton(
                                    onPressed: widget.settings,
                                    child: const Text('Wi-Fi sync settings'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                          sliver: SliverList.builder(
                            itemCount: visible.length,
                            itemBuilder: (_, i) => row(i),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
