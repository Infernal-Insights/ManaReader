import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'comic_feed.dart';
import 'feed_download.dart';
import 'manager.dart';
import 'shelf_downloads.dart';

class FeedPage extends StatefulWidget {
  const FeedPage(this.manager, {super.key, this.downloader, this.opds = false});
  final bool opds;
  final Manager manager;
  final FeedDownloader? downloader;
  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage> {
  final address = TextEditingController();
  late final client = widget.downloader ?? FeedDownloader();
  Manager get manager => widget.manager;
  ComicFeed? feed;
  Uri? source;
  String? error;
  String? saving;
  bool busy = false;
  final downloaded = <String>{};

  @override
  void dispose() {
    address.dispose();
    if (widget.downloader == null) client.close();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on FormatException catch (e) {
      error = e.message;
    } on FileSystemException {
      error =
          'Could not save the file. Check your folder permissions and free space.';
    } catch (_) {
      error =
          'Could not open this feed or file. Check the address and try again.';
    } finally {
      if (mounted) {
        if (saving != null && error != null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(error!)));
        }
        setState(() {
          busy = false;
          saving = null;
        });
      }
    }
  }

  final history = <String>[];
  Future<void> preview(String value, {bool follow = false}) => run(() async {
    if (follow && source != null) history.add(source.toString());
    final uri = Uri.tryParse(value.trim())?.removeFragment();
    feed = null;
    source = null;
    downloaded.clear();
    if (uri == null ||
        !isPublicFeedUri(uri) ||
        uri.queryParameters.keys.any(
          (key) => RegExp(
            r'token|password|secret|api[_-]?key|signature|auth',
            caseSensitive: false,
          ).hasMatch(key),
        )) {
      throw const FormatException(
        'Enter a public HTTPS feed URL without passwords or access tokens.',
      );
    }
    address.text = uri.toString();
    final result = await client.load(uri);
    if (!mounted) return;
    source = uri;
    feed = result;
    final directory = manager.downloadPath;
    if (directory == null) return;
    final paths = manager.files.map((file) => file.path).toSet();
    for (final entry in result.entries) {
      if (canDownload(entry) &&
          paths.contains(
            feedFile(entry, Directory(directory), result.title).path,
          )) {
        downloaded.add(entry.id);
      }
    }
  });

  bool canDownload(ComicEntry entry) =>
      entry.enclosure != null || entry.images.isNotEmpty;

  Future<void> save(ComicEntry entry) => run(() async {
    saving = entry.id;
    final directory = await downloadDirectory(context, manager);
    if (directory == null || !mounted) return;
    final title = feed!.title;
    final file = await client.download(entry, directory, title);
    manager.registerDownload(
      file,
      labels: entry.enclosure == null
          ? (series: title, issue: title == entry.title ? '' : entry.title)
          : null,
    );
    if (!mounted) return;
    downloaded.add(entry.id);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Saved in Files. Choose Import here to read on this PC or Send for your tablet.',
          ),
        ),
      );
  });

  Future<void> visit(Uri link) async {
    try {
      if (await launchUrl(link, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The operating system may not have a browser configured.
    }
    if (mounted) {
      setState(() => error = 'Could not open the creator’s website.');
    }
  }

  Widget episode(ComicEntry entry) {
    final saved = downloaded.contains(entry.id);
    final attached = entry.enclosure;
    final pages = entry.images.length;
    final description = entry.catalog != null
        ? 'Catalog section'
        : attached != null
        ? '${(entry.suffix ?? p.extension(attached.path)).replaceFirst(".", "").toUpperCase()} attachment'
        : pages > 0
        ? '$pages ${pages == 1 ? "image" : "images"} · Save as CBZ'
        : 'Read on the creator’s website';
    final link = entry.link;
    return Material(
      color: paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: rule),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final info = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 4),
                Text(description, style: const TextStyle(color: muted)),
              ],
            );
            final actions = Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                if (entry.catalog != null)
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => preview(entry.catalog.toString(), follow: true),
                    child: const Text('Browse'),
                  )
                else if (link != null)
                  if (canDownload(entry))
                    IconButton(
                      tooltip: 'Open original on ${link.host}',
                      onPressed: () => visit(link),
                      icon: const Icon(Icons.open_in_new_rounded, size: 19),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: () => visit(link),
                      icon: const Icon(Icons.open_in_new_rounded),
                      label: const Text('Read online'),
                    ),
                if (saving == entry.id)
                  const Text('Downloading…', style: TextStyle(color: teal))
                else if (saved)
                  const Text(
                    'Saved in Files',
                    style: TextStyle(color: teal, fontWeight: FontWeight.bold),
                  )
                else if (canDownload(entry))
                  FilledButton.icon(
                    onPressed: busy ? null : () => save(entry),
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Download'),
                  ),
              ],
            );
            if (bounds.maxWidth < 510 ||
                MediaQuery.textScalerOf(context).scale(14) > 18) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [info, const SizedBox(height: 8), actions],
              );
            }
            return Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: 12),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final saved =
        source != null && manager.feeds.containsKey(source.toString());
    final entries = feed?.entries ?? const <ComicEntry>[];
    return Scaffold(
      appBar: shelfAppBar(widget.opds ? 'OPDS catalogs' : 'RSS feeds'),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          widget.opds
                              ? 'Browse a catalog'
                              : 'Follow a webcomic',
                          style: headline.copyWith(fontSize: 28),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.opds
                              ? 'Enter a public HTTPS OPDS 1 catalog address. Browse sections or save supported open-access books to your download folder.'
                              : 'Paste the public RSS or Atom link from a comic’s website. Save the feed to check for updates. Some posts include only a preview of the chapter.',
                          style: const TextStyle(color: muted, height: 1.45),
                        ),
                        const SizedBox(height: 18),
                        TextField(
                          controller: address,
                          enabled: !busy,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: InputDecoration(
                            labelText: widget.opds ? 'Catalog URL' : 'Feed URL',
                            hintText: widget.opds
                                ? 'https://example.com/opds'
                                : 'https://example.com/rss.xml',
                            prefixIcon: const Icon(
                              Icons.rss_feed_rounded,
                              color: teal,
                            ),
                            suffixIcon: MediaQuery.sizeOf(context).width < 580
                                ? IconButton(
                                    tooltip: widget.opds
                                        ? 'Open catalog'
                                        : 'Preview feed',
                                    icon: const Icon(
                                      Icons.arrow_forward_rounded,
                                    ),
                                    onPressed: busy
                                        ? null
                                        : () => preview(address.text),
                                  )
                                : Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: FilledButton.icon(
                                      icon: const Icon(
                                        Icons.arrow_forward_rounded,
                                      ),
                                      label: Text(
                                        widget.opds
                                            ? 'Open catalog'
                                            : 'Preview feed',
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => preview(address.text),
                                    ),
                                  ),
                          ),
                          onSubmitted: preview,
                          onChanged: (_) => setState(() {
                            error = null;
                            feed = null;
                            source = null;
                          }),
                        ),
                        if (history.isNotEmpty)
                          TextButton.icon(
                            onPressed: busy
                                ? null
                                : () => preview(history.removeLast()),
                            icon: const Icon(Icons.arrow_back),
                            label: const Text('Previous section'),
                          ),
                        if (manager.feeds.isNotEmpty) ...[
                          const SizedBox(height: 18),
                          const Text(
                            'Saved feeds',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final value in manager.feeds.entries)
                                InputChip(
                                  label: Text(
                                    value.value,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  tooltip: value.key,
                                  selected: value.key == source?.toString(),
                                  onPressed: busy
                                      ? null
                                      : () => preview(value.key),
                                  deleteButtonTooltipMessage:
                                      'Remove saved feed',
                                  onDeleted: busy
                                      ? null
                                      : () => run(() async {
                                          manager.setFeed(
                                            Uri.parse(value.key),
                                            null,
                                          );
                                        }),
                                ),
                            ],
                          ),
                        ],
                        if (busy)
                          const Padding(
                            padding: EdgeInsets.only(top: 16),
                            child: LinearProgressIndicator(),
                          ),
                        if (!busy && feed == null && manager.feeds.isEmpty) ...[
                          const SizedBox(height: 26),
                          Material(
                            color: ice,
                            borderRadius: BorderRadius.circular(18),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                children: [
                                  for (final (icon, label, detail) in const [
                                    (
                                      Icons.photo_library_outlined,
                                      'Comic pages',
                                      'Mana Server packs the images in each post into a CBZ to read offline.',
                                    ),
                                    (
                                      Icons.file_download_outlined,
                                      'Attached books',
                                      'Download an attached comic or ebook straight to Files.',
                                    ),
                                    (
                                      Icons.open_in_new_rounded,
                                      'Links to new chapters',
                                      'If a post only has a link, choose Read online to open the creator’s site.',
                                    ),
                                  ])
                                    ListTile(
                                      leading: Icon(icon, color: teal),
                                      title: Text(
                                        label,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      subtitle: Text(detail),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          const Text(
                            'Use public feed URLs only. Saved addresses are stored on this PC.',
                            style: TextStyle(color: muted),
                          ),
                        ],
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          ),
                        if (feed case final result?) ...[
                          const SizedBox(height: 22),
                          Text(
                            result.title,
                            style: headline.copyWith(fontSize: 24),
                          ),
                          if (saved && !widget.opds)
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Download new posts on each scan',
                              ),
                              subtitle: Text(
                                'Only future posts with books or images. Up to 10 per scan. ${manager.interval == 0 ? "Scans are manual. Set a schedule in Watched folders." : "Checks every ${manager.interval} minutes while Mana Server is open."}',
                              ),
                              value: manager.following(source!),
                              onChanged: busy || manager.busy
                                  ? null
                                  : (on) => run(() async {
                                      if (on &&
                                          await downloadDirectory(
                                                context,
                                                manager,
                                              ) ==
                                              null) {
                                        return;
                                      }
                                      if (mounted) {
                                        manager.followNew(
                                          source!,
                                          on ? result : null,
                                        );
                                      }
                                    }),
                            ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 10,
                            runSpacing: 4,
                            children: [
                              if (!saved)
                                FilledButton.icon(
                                  onPressed: busy
                                      ? null
                                      : () => run(() async {
                                          manager.setFeed(
                                            source!,
                                            result.title,
                                          );
                                        }),
                                  icon: const Icon(Icons.add_rounded),
                                  label: Text(
                                    widget.opds ? 'Save catalog' : 'Save feed',
                                  ),
                                ),
                              OutlinedButton.icon(
                                onPressed: busy
                                    ? null
                                    : () => preview(source.toString()),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Refresh'),
                              ),
                              if (result.next != null)
                                OutlinedButton(
                                  onPressed: busy
                                      ? null
                                      : () => preview(
                                          result.next.toString(),
                                          follow: true,
                                        ),
                                  child: const Text('Next page'),
                                ),
                            ],
                          ),
                          if (entries.isEmpty)
                            const Padding(
                              padding: EdgeInsets.only(top: 16),
                              child: Text(
                                'No recent posts with a public link or supported comic found.',
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  sliver: SliverList.builder(
                    itemCount: entries.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: episode(entries[i]),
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
