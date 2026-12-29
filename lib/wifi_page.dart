import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'brand.dart';
import 'catalog.dart';
import 'pc_library.dart';
import 'private_access.dart';
import 'private_library.dart';
import 'transfer.dart' show receiveBooks;
import 'wifi_sync.dart';

/// Reader and Mana Server use one list of trusted destinations. The PC can
/// queue selected library books even when the tablet is asleep.
Future<String?> choosePairedReader(
  BuildContext context,
  ShelfHost host,
  int count, {
  bool oneTime = false,
}) => showDialog<String>(
  context: context,
  builder: (c) => ListenableBuilder(
    listenable: host,
    builder: (c, _) => AlertDialog(
      scrollable: true,
      title: const Text('Send to device'),
      content: SizedBox(
        width: 435,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (host.devices.isEmpty)
              const Text(
                'Pair your tablet with Mana Server once to send books over Wi-Fi.',
              )
            else
              Text(
                'Choose where to send $count ${count == 1 ? "book" : "books"}. The reader will pick up your selection on its next sync. Keep this PC awake and Mana Reader or Mana Server open.',
              ),
            const SizedBox(height: 12),
            if (host.devices.isEmpty || !host.active || !host.enabled)
              TextButton(
                onPressed: () => Navigator.pop(c, 'settings'),
                child: Text(
                  host.devices.isEmpty
                      ? 'Pair a reader'
                      : 'Turn on sharing in Wi-Fi sync',
                ),
              ),
            for (final id in host.devices.keys.cast<String>())
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: !oneTime || (host.active && host.enabled),
                leading: const Icon(Icons.tablet_android_rounded),
                title: Text('Mana Reader ${shortId(id)}'),
                subtitle: Text(
                  host.pairedProtocol[id] == false
                      ? 'Update Mana Reader on this tablet to receive queued books.'
                      : !host.enabled || !host.active
                      ? 'Sharing paused · Queue for later'
                      : '${host.pendingCount(id)} waiting · Next Wi-Fi sync',
                ),
                trailing: const Icon(Icons.send_rounded),
                onTap: () => Navigator.pop(c, id),
              ),
            if (oneTime) ...[
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.pin_outlined),
                title: const Text('One-time transfer with a code'),
                subtitle: const Text('For other devices or older versions.'),
                onTap: () => Navigator.pop(c, 'code'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Cancel'),
        ),
      ],
    ),
  ),
);

Future<Book?> openWifi(
  BuildContext context,
  WifiNode node, {
  bool settings = false,
}) => Navigator.of(context).push<Book>(
  MaterialPageRoute(builder: (_) => WifiPage(node, settings: settings)),
);

class WifiPage extends StatefulWidget {
  const WifiPage(this.node, {super.key, this.settings = false});
  final bool settings;
  final WifiNode node;
  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  WifiNode get node => widget.node;
  final address = TextEditingController();
  late bool showSettings = widget.settings;
  void refresh(ReaderLink link) {
    link.refreshCopies();
    if (!link.busy) {
      unawaited(link.sync(manual: true, browseOnly: !link.automatic));
    }
  }

  bool library = true;
  final folders = <String>{};

  @override
  void initState() {
    super.initState();
    final link = node;
    if (link is ReaderLink) {
      link.browsing = true;
      unawaited(link.discover());
      if (link.pc != null && !showSettings) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) refresh(link);
        });
      } else {
        link.schedule();
      }
    }
  }

  @override
  void dispose() {
    final link = node;
    if (link is ReaderLink) {
      link.leavePage();
    } else if (link is ShelfHost && link.pairing) {
      link.cancelPairing();
    }
    address.dispose();
    super.dispose();
  }

  Future<bool> confirm(String title, String message, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(message),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  Widget code(String value) => Container(
    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: night,
      borderRadius: BorderRadius.circular(16),
    ),
    child: FittedBox(
      child: Text(
        value,
        style: const TextStyle(
          fontWeight: FontWeight.bold,
          fontFamily: 'monospace',
          letterSpacing: 2,
          fontSize: 24,
          color: mint,
        ),
      ),
    ),
  );

  Widget section(String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(title, style: headline.copyWith(fontSize: 23)),
  );

  Widget shareChoices(ShelfHost host, [String? key]) {
    final peer = host.devices[key];
    final chosen = peer == null
        ? folders.toList()
        : List<String>.from(peer['folders']);
    final main = peer == null ? library : peer['library'] as bool;
    return Column(
      children: [
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: main,
          title: const Text('Mana Reader library on this PC'),
          subtitle: const Text(
            'Share all public books in Mana Reader, including future additions.',
          ),
          onChanged: (v) {
            if (key == null) {
              setState(() => library = v!);
            } else {
              host.share(key, v!, chosen);
            }
          },
        ),
        if (host.manager.visibleRoots.isNotEmpty)
          const Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Watched folders · Share all public books in the folders you select.',
            ),
          ),
        for (final path in host.manager.visibleRoots)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: chosen.contains(path),
            title: Text(path),
            onChanged: (v) {
              if (key == null) {
                setState(() => v! ? folders.add(path) : folders.remove(path));
              } else {
                if (v!) {
                  chosen.add(path);
                } else {
                  chosen.remove(path);
                }
                host.share(key, main, chosen);
              }
            },
          ),
      ],
    );
  }

  Widget history() => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: const Icon(Icons.history_rounded),
    title: const Text('Sync history'),
    children: [
      if (node.activity.isEmpty)
        const ListTile(title: Text('No recent syncs.')),
      for (final event in node.activity)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            event.warning ? Icons.info_outline : Icons.check_circle_outline,
            color: event.warning ? Theme.of(context).colorScheme.error : teal,
          ),
          title: Text(event.message),
          subtitle: Text(
            '${MaterialLocalizations.of(context).formatShortDate(event.time)} · ${time(event.time)}',
          ),
        ),
      if (node.activity.isNotEmpty)
        TextButton(
          onPressed: node.clearActivity,
          child: const Text('Clear history'),
        ),
    ],
  );

  Future<void> privateSetting(bool value, {String? id}) async {
    final access = PrivateAccess(node.shelf.root);
    final link = node is ReaderLink ? node as ReaderLink : null;
    final peer = id ?? link?.pc;
    if (peer == null) return;
    if (value) {
      final ok = await confirm(
        'Allow private delivery?',
        link == null
            ? 'Trust Mana Reader ${shortId(peer)} with all current and future books and folders marked private in Mana Server, including folders outside its public selection. Enable private delivery on that reader too.'
            : 'Receive private books from Mana Server ${shortId(peer)} automatically. Identical copies already here move to your private library with their progress. Turning this off later leaves delivered copies private.',
        'Continue',
      );
      if (!mounted || !ok) return;
      if (!await requestPrivateAccess(context, access) || !mounted) return;
    }
    try {
      if (link != null) {
        if (link.pc != peer) return;
        link.allowPrivate(value);
      } else {
        (node as ShelfHost).setPrivateDelivery(peer, value);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Couldn’t change private delivery. Check the PIN setup and storage.',
            ),
          ),
        );
      }
    }
  }

  Widget privateSwitch({required bool value, String? id}) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('Private delivery'),
    subtitle: Text(
      id == null
          ? 'Receive into the PIN-protected library. Enable on both devices.'
          : 'Send all books marked private in Mana Server to this reader. Requires a PIN on both devices.',
    ),
    value: value,
    onChanged: (next) => privateSetting(next, id: id),
  );

  String layoutLabel(Map view) => [
    view['mode'],
    view['rtl'] == true ? 'right to left' : 'left to right',
    if (view['width'] == true) 'fit width',
    if (view['trim'] == true) 'trim',
  ].join(' · ');

  Future<void> manageCopies(ReaderLink link) async {
    if (link.busy) return;
    link.browsing = false;
    try {
      final books = link.downloadedCopies;
      final safe = link.removableCopies;
      final selected = <Book>{};
      int bytes() => selected.fold<int>(0, (sum, b) => sum + link.bytesFor(b));
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Manage downloads'),
            content: SizedBox(
              width: 480,
              height: 380,
              child: ListView.builder(
                itemCount: books.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Largest first. Only main-library downloads with saved progress and a shared server copy can be removed here.',
                      ),
                    );
                  }
                  final book = books[i - 1];
                  return CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: selected.contains(book),
                    title: Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${size(link.bytesFor(book))}${safe.contains(book) ? "" : " · Sync with the server first"}',
                    ),
                    onChanged: safe.contains(book)
                        ? (v) => update(() {
                            if (!selected.remove(book)) selected.add(book);
                          })
                        : null,
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text('Free ${size(bytes())}'),
              ),
            ],
          ),
        ),
      );
      if (mounted &&
          ok == true &&
          await confirm(
            'Remove ${selected.length} offline ${selected.length == 1 ? "copy" : "copies"}?',
            'Free ${size(bytes())} on this device. Originals stay on the server. You can download the books again while they are shared.',
            'Remove copies',
          ) &&
          mounted) {
        await link.freeCopies(selected);
      }
    } finally {
      if (mounted) {
        link.browsing = true;
        link.schedule();
      }
    }
  }

  List<Widget> desktop(ShelfHost host) {
    final request = host.pending;
    return [
      if (!host.pairing)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Open pairing'),
          subtitle: Text(
            host.openPairing
                ? host.enabled
                      ? 'Readers on this network can join without a code. Turn this off to require approval for new readers.'
                      : 'Sharing is paused. Resume sharing to let readers join.'
                : 'Off · Approve each reader. Turn on only for a trusted home network.',
          ),
          value: host.openPairing,
          onChanged: host.starting
              ? null
              : (value) async {
                  if (value &&
                      !await confirm(
                        'Turn on Open pairing?',
                        'Anyone who can reach this server on your local network can pair without approval, download public books from your library and current watched folders, and sync reading progress. Private access stays separate.\n\nThis stays on after restart. Turning it off keeps existing readers paired.',
                        'Turn on',
                      )) {
                    return;
                  }
                  if (!mounted) return;
                  try {
                    await host.setOpenPairing(value);
                  } on FileSystemException {
                    host.changed(
                      'Couldn’t save pairing settings. Check device storage.',
                    );
                  }
                },
        ),
      if (host.openPairing && host.active)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const BrandMark('manaserver', 32),
          title: Text(host.label),
          subtitle: SelectableText(
            'In Mana Reader, tap Mana Server and choose this server.'
            '${host.addresses.isEmpty ? "" : "\n${pcAddresses(host)}"}',
          ),
        ),
      if (host.devices.isNotEmpty || host.openPairing)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Share on this network'),
          value: host.enabled && host.active,
          onChanged: host.starting || host.pairing ? null : host.enable,
        ),
      if (host.enabled && !host.active && !host.starting)
        OutlinedButton.icon(
          onPressed: () => host.enable(true),
          icon: const Icon(Icons.refresh),
          label: const Text('Retry sharing'),
        ),
      section('Your paired readers'),
      const Text(
        'Choose a reader to manage its library and watched folders. Private delivery is off by default.',
      ),
      for (final id in host.devices.keys.cast<String>())
        ExpansionTile(
          key: ValueKey(id),
          initiallyExpanded: host.devices.length == 1 && !host.pairing,
          tilePadding: EdgeInsets.zero,
          leading: const Icon(Icons.tablet_android_rounded),
          title: Text('Mana Reader ${shortId(id)}'),
          subtitle: Text(
            host.seen.containsKey(id)
                ? 'Last connected ${time(host.seen[id]!)}'
                : 'Paired · choose what to share',
          ),
          children: [
            if (host.pendingCount(id) > 0)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${host.pendingCount(id)} waiting for this reader'),
                subtitle: const Text(
                  'Open Mana Server on the tablet and tap Sync now.',
                ),
                trailing: TextButton(
                  onPressed: () async {
                    if (await confirm(
                          'Cancel pending transfers?',
                          'Books already downloaded will stay on the tablet.',
                          'Cancel transfers',
                        ) &&
                        host.devices.containsKey(id)) {
                      host.cancelDeliveries(id);
                    }
                  },
                  child: const Text('Cancel all'),
                ),
              ),
            shareChoices(host, id),
            privateSwitch(value: host.sendsPrivate(id), id: id),
            TextButton.icon(
              icon: const Icon(Icons.link_off),
              label: const Text('Forget reader'),
              onPressed: () async {
                if (await confirm(
                  'Forget this reader?',
                  host.openPairing
                      ? 'This removes access and private permissions. While Open pairing is on, this device can join again for public books. Downloaded copies stay on the device.'
                      : 'This stops future access. Books already downloaded will stay on the device.',
                  'Forget',
                )) {
                  await host.forget(id);
                }
              },
            ),
          ],
        ),
      const SizedBox(height: 16),
      if (host.openPairing) ...[
        if (host.devices.isEmpty) const Text('No paired readers yet.'),
      ] else if (!host.pairing)
        FilledButton.icon(
          icon: const Icon(Icons.add_link_rounded),
          label: Text(host.starting ? 'Starting…' : 'Pair a reader'),
          onPressed: host.starting ? null : host.allowPairing,
        )
      else if (request == null) ...[
        section('Waiting for a reader'),
        const Text(
          'On your phone or tablet, open Library settings → Wi-Fi sync. Select the PC shown below within two minutes.',
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const BrandMark('manaserver', 32),
          title: Text(host.label),
          subtitle: SelectableText(pcAddresses(host)),
        ),
        OutlinedButton(
          onPressed: host.cancelPairing,
          child: const Text('Stop pairing'),
        ),
      ] else ...[
        section('Do the codes match?'),
        code(request.code),
        const SizedBox(height: 12),
        Text(
          'Approve only if Mana Reader ${shortId(request.id)} shows the same code. This reader can download the books you select and update their reading progress.',
        ),
        shareChoices(host),
        Row(
          children: [
            TextButton(
              onPressed: host.cancelPairing,
              child: const Text('Reject'),
            ),
            const Spacer(),
            Flexible(
              flex: 3,
              child: FilledButton(
                onPressed: !library && folders.isEmpty
                    ? null
                    : () => host.approve(
                        request,
                        library: library,
                        folders: folders.toList(),
                      ),
                child: const Text('Allow reader'),
              ),
            ),
          ],
        ),
      ],
      history(),
      if (host.active &&
          !host.openPairing &&
          !host.pairing &&
          host.addresses.isNotEmpty)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(host.label),
          subtitle: SelectableText(pcAddresses(host)),
        ),
    ];
  }

  String pcAddresses(ShelfHost host) => host.addresses
      .map((s) => s.endsWith(':$shelfPort') ? s.split(':').first : s)
      .join('\n');

  String time(DateTime value) => MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(value));

  void connectReader(ReaderLink link, String target) {
    if (link.busy) return;
    setState(() => showSettings = false);
    unawaited(link.pair(target));
  }

  List<Widget> pair(ReaderLink link) => [
    if (link.pairingCode != null) ...[
      section('Check both screens'),
      code(link.pairingCode!),
      const SizedBox(height: 12),
      Text('This reader · ${shortId(link.identity!.pin)}'),
      const SizedBox(height: 12),
      if (link.approved)
        FilledButton(
          onPressed: () {
            setState(() => showSettings = false);
            link.confirmPair();
          },
          child: const Text('Codes match · connect'),
        ),
      TextButton(
        onPressed: () => setState(link.cancelPair),
        child: const Text('Cancel pairing'),
      ),
    ] else ...[
      section('Find Mana Server'),
      const Text(
        'Choose your server on the same Wi-Fi. Open servers connect immediately. Otherwise, start pairing in Connections → Wi-Fi sync on desktop or Devices on Docker.',
      ),
      if (link.found.isEmpty)
        const ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.wifi_find_rounded),
          title: Text('Looking for Mana Server…'),
        ),
      for (final e in link.found.entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const BrandMark('manaserver', 32),
          title: Text(e.value),
          subtitle: Text(e.key),
          trailing: const Icon(Icons.chevron_right),
          onTap: link.busy ? null : () => connectReader(link, e.key),
        ),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Enter server address manually'),
        children: [ipField(link, paired: false)],
      ),
    ],
  ];

  String size(int bytes) => bytes >= 1 << 30
      ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GiB'
      : '${(bytes / (1 << 20)).toStringAsFixed(1)} MiB';

  Future<void> oneTime(ReaderLink link) async {
    link.browsing = false;
    try {
      await receiveBooks(context, link.shelf);
    } finally {
      if (mounted) {
        link.browsing = true;
        link.schedule();
      }
    }
  }

  List<Widget> options(ReaderLink link) => [
    section('Mana Server ${shortId(link.pc!)}'),
    Text(
      [
        if (link.identity case final identity?)
          'Mana Reader ${shortId(identity.pin)}',
        link.endpoint ?? 'Waiting for the server address',
      ].join(' · '),
    ),
    if (link.settings['last'] case final int last)
      Text(
        'Last checked ${MaterialLocalizations.of(context).formatShortDate(DateTime.fromMillisecondsSinceEpoch(last))} · ${time(DateTime.fromMillisecondsSinceEpoch(last))}',
      ),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Sync automatically'),
      subtitle: const Text(
        'Checks every minute in your library and when you finish reading. Keep both apps open on the same network.',
      ),
      value: link.automatic,
      onChanged: (v) => link.option('automatic', v),
    ),
    FilledButton.icon(
      onPressed: link.busy ? null : () => link.sync(manual: true),
      icon: const Icon(Icons.sync),
      label: const Text('Sync now'),
    ),
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Sync series layouts'),
      subtitle: const Text(
        'Share reading direction, page layout, fit and trim for downloaded series. Book overrides stay on this device.',
      ),
      value: link.syncLayouts,
      onChanged: link.busy ? null : (v) => link.option('syncLayouts', v),
    ),
    for (final entry in link.layoutConflicts.entries)
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Choose a layout · ${entry.value.name}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              TextButton(
                onPressed: link.busy
                    ? null
                    : () => link.chooseLayout(entry.key, false),
                child: Text('Reader · ${layoutLabel(entry.value.reader)}'),
              ),
              TextButton(
                onPressed: link.busy
                    ? null
                    : () => link.chooseLayout(entry.key, true),
                child: Text('Server · ${layoutLabel(entry.value.pc)}'),
              ),
            ],
          ),
        ),
      ),
    privateSwitch(value: link.receivePrivate),
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Download settings'),
      subtitle: Text(
        '${size(link.used)} of ${size(link.limit)} · ${link.all ? "All shared books" : "${link.series.length} series followed"}',
      ),
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Storage limit'),
          trailing: DropdownButton<int>(
            value: link.limit,
            items: [
              for (final gib in [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024])
                DropdownMenuItem(value: gib << 30, child: Text('$gib GiB')),
            ],
            onChanged: link.busy ? null : (v) => link.option('limit', v),
          ),
        ),
        LinearProgressIndicator(
          semanticsLabel: 'Download storage used',
          value: (link.used / link.limit).clamp(0.0, 1.0),
          color: teal,
          backgroundColor: rule,
          minHeight: 6,
        ),
        const SizedBox(height: 8),
        Text(
          '${size((link.limit - link.used).clamp(0, link.limit))} left in your download limit. Lowering the limit won’t delete books.',
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Manage downloads'),
          subtitle: const Text(
            'Free space on this device. Copies on the server stay in place.',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: link.busy || link.downloadedCopies.isEmpty
              ? null
              : () => manageCopies(link),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Download all shared books'),
          value: link.all,
          onChanged: link.busy ? null : (v) => link.option('all', v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Get the next volume'),
          subtitle: const Text(
            'After finishing a book, download the next numbered volume if available.',
          ),
          value: link.nextVolume,
          onChanged: link.busy ? null : (v) => link.option('next', v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Remove finished downloads'),
          subtitle: const Text(
            'Only after progress syncs. Your server copies stay safe.',
          ),
          value: link.removeFinished,
          onChanged: link.busy
              ? null
              : (v) async {
                  if (!v ||
                      await confirm(
                        'Remove finished downloads?',
                        'This also removes previously finished books downloaded from this server. Other imports stay on your reader.',
                        'Enable',
                      )) {
                    link.option('remove', v);
                  }
                },
        ),
        TextButton.icon(
          icon: const Icon(Icons.link_off),
          label: const Text('Forget server'),
          onPressed: link.busy
              ? null
              : () async {
                  if (await confirm(
                    'Forget this server?',
                    'This clears sync preferences and unfinished downloads. To revoke this reader, also forget it in Mana Server.',
                    'Forget',
                  )) {
                    await link.forget();
                  }
                },
        ),
      ],
    ),
    history(),
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Enter server address manually'),
      children: [ipField(link, paired: true)],
    ),
    TextButton.icon(
      icon: const Icon(Icons.wifi_outlined),
      label: const Text('Receive a one-time transfer'),
      onPressed: link.busy ? null : () => oneTime(link),
    ),
  ];

  Widget ipField(ReaderLink link, {required bool paired}) {
    void submit() {
      if (link.busy) return;
      FocusScope.of(context).unfocus();
      try {
        final target = localAddress(address.text).authority;
        if (paired) {
          link.tryAddress(target);
        } else {
          connectReader(link, target);
        }
      } on FormatException catch (e) {
        link.changed(e.message);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: address,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          inputFormatters: [
            FilteringTextInputFormatter.deny(
              RegExp(r'^\s*https://', caseSensitive: false),
            ),
          ],
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => submit(),
          decoration: const InputDecoration(
            labelText: 'Server IP address',
            prefixText: 'https://',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            hintText: '192.168.1.10',
            helperText: 'Just the IP. Port $shelfPort is automatic.',
            helperMaxLines: 2,
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: link.busy ? null : submit,
          child: Text(paired ? 'Check address' : 'Connect to server'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: node,
    builder: (context, _) {
      final link = node is ReaderLink ? node as ReaderLink : null;
      final paired = link?.pc != null;
      if (paired && !showSettings) {
        return PcLibrary(
          link!,
          settings: () => setState(() => showSettings = true),
        );
      }
      return Scaffold(
        appBar: AppBar(title: const Text('Wi-Fi sync')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 40),
                children: [
                  if (node.status.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: ice,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.wifi_rounded, color: teal),
                          const SizedBox(width: 12),
                          Expanded(child: Text(node.status)),
                        ],
                      ),
                    ),
                  if (link == null)
                    ...desktop(node as ShelfHost)
                  else ...[
                    if (link.busy) const LinearProgressIndicator(),
                    if (!paired) ...[
                      ...pair(link),
                      TextButton.icon(
                        onPressed: link.busy ? null : () => oneTime(link),
                        icon: const Icon(Icons.wifi_outlined),
                        label: const Text('Receive a one-time transfer'),
                      ),
                    ] else ...[
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () {
                          setState(() => showSettings = false);
                          refresh(link);
                        },
                        icon: const BrandMark('manaserver', 24),
                        label: const Text(manaServerName),
                      ),
                      ...options(link),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
