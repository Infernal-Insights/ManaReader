import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'catalog.dart';
import 'manager.dart';
import 'organizer.dart';

const downloadPage = String.fromEnvironment('DESKTOP_URL');
Future<void> companionGuide(BuildContext context, VoidCallback receive) async {
  final url = Uri.tryParse(downloadPage);
  final available = url != null && url.scheme == 'https' && url.host.isNotEmpty;
  final start = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Organize on Windows. Read here.'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '1   Get Mana Reader for Windows',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            if (available) ...[
              SelectableText(downloadPage),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => Clipboard.setData(
                      const ClipboardData(text: downloadPage),
                    ),
                    child: const Text('Copy PC link'),
                  ),
                  TextButton(
                    onPressed: () =>
                        launchUrl(url, mode: LaunchMode.externalApplication),
                    child: const Text('View download page'),
                  ),
                ],
              ),
            ] else
              const Text(
                'Use the Windows ZIP included with the preview. On the PC, extract all files and open mana_reader.exe.',
              ),
            const SizedBox(height: 18),
            const Text(
              '2   Add your collection',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'In ManaShelf, select a folder or connect qBittorrent. Review titles and select the books you want here.',
            ),
            const SizedBox(height: 18),
            const Text(
              '3   Send over home Wi-Fi',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Tap Receive here. In ManaShelf, choose Send and enter the address and one-time session code. You can also send from a PC browser.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Receive here'),
        ),
      ],
    ),
  );
  if (start == true && context.mounted) {
    receive();
  }
}

Widget input(
  TextEditingController c,
  String label, {
  bool secret = false,
  int lines = 1,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 7),
  child: TextField(
    controller: c,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    maxLines: lines,
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
  ),
);

class DesktopManager extends StatefulWidget {
  const DesktopManager(this.manager, this.shelf, {super.key});
  final Manager manager;
  final Shelf shelf;
  @override
  State<DesktopManager> createState() => _DesktopState();
}

class _DesktopState extends State<DesktopManager> {
  Manager get m => widget.manager;
  int tab = 0;
  final selected = <String>{};
  final query = TextEditingController();
  String work = '';
  bool get locked => m.busy || work.isNotEmpty;
  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  void note(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> addFolder() async {
    final folder = await FilePicker.platform.getDirectoryPath();
    if (!mounted || folder == null || m.roots.contains(folder) || locked) {
      return;
    }
    m.automatic = false;
    m.roots.add(folder);
    m.save();
    await m.scan();
    if (mounted && m.status.isEmpty) {
      setState(() => tab = 0);
    }
  }

  Future<void> torrent() async {
    final port = TextEditingController(text: '8080'),
        user = TextEditingController(),
        password = TextEditingController(),
        category = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Completed downloads'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Connect to qBittorrent Web UI on this computer (127.0.0.1). Only complete, supported files are listed. Credentials last until disconnect or exit.',
                ),
                input(port, 'Local Web UI port'),
                input(user, 'Username'),
                input(password, 'Password', secret: true),
                input(category, 'Category (optional)'),
                const Text(
                  'Prefer a folder? Choose Add folder and select a completed-downloads folder. Keep unfinished downloads outside it.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || locked) return;
    final number = int.tryParse(port.text);
    if (number == null || number < 1 || number > 65535) {
      note('Check the port number.');
      return;
    }
    m.automatic = false;
    m.downloads = CompletedDownloads(
      number,
      user.text,
      password.text,
      category.text.trim(),
    );
    await m.scan();
    if (mounted && m.downloads != null) {
      setState(() => tab = 0);
    }
  }

  Future<void> adjust(DesktopFile file) async {
    final initial = m.pending[file.stamp] ?? m.label(file);
    final series = TextEditingController(text: initial.series),
        issue = TextEditingController(text: initial.issue);
    final result = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Review title'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText(file.path),
                const SizedBox(height: 10),
                input(series, 'Series or title'),
                input(issue, 'Issue or volume'),
                const Text(
                  'Applies to this desktop entry and future imports or transfers. The original file stays in place.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Approve'),
          ),
        ],
      ),
    );
    if (result == true && series.text.trim().isNotEmpty) {
      m.resolve(file, (series: series.text.trim(), issue: issue.text.trim()));
    }
  }

  Future<void> deliver(List<DesktopFile> books, bool send) async {
    final address = TextEditingController(), code = TextEditingController();
    if (send) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Send ${books.length} to a reader'),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Open Wi-Fi transfer on the receiving tablet. Keep that window open. Transfers are unencrypted, so use trusted home Wi-Fi only.',
                  ),
                  input(address, 'Address, including http:// and port'),
                  input(code, '8-digit transfer code'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Send'),
            ),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    int success = 0, skipped = 0;
    final failed = <String>[];
    for (final (i, f) in books.indexed) {
      if (!mounted) break;
      setState(() => work = '${i + 1} of ${books.length} · ${f.filename}');
      try {
        final file = File(f.path);
        final info = await file.stat();
        if (info.size != f.size ||
            info.modified.millisecondsSinceEpoch != f.modified) {
          throw const FormatException('File changed. Scan again.');
        }
        final duplicate = send
            ? (await sendBook(
                Uri.parse(address.text.trim()),
                code.text.trim(),
                file,
                f.filename,
                m.approved[f.stamp],
              )).startsWith('Already')
            : (await widget.shelf.add(
                    f.filename,
                    file.openRead(),
                    override: m.approved[f.stamp],
                  )) ==
                  null;
        if (duplicate) {
          skipped++;
        } else {
          success++;
        }
        selected.remove(f.stamp);
      } catch (e) {
        failed.add(
          '${f.filename} — ${e is FormatException ? e.message : "Could not read or transfer file"}',
        );
        if (send &&
            (e is SocketException ||
                e is FormatException && e.message.contains('code'))) {
          break;
        }
      }
    }
    if (!mounted) return;
    setState(() => work = '');
    final summary =
        '$success ${send ? "sent" : "imported"} · $skipped already in library';
    if (failed.isEmpty) {
      note(summary);
    } else {
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(summary),
          content: SingleChildScrollView(
            child: Text(
              'Unsent books stay selected.\n\n${failed.join("\n\n")}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> assistant(List<DesktopFile> batch) async {
    final prompt = makePrompt(m.prompt, batch.map((f) => f.filename).toList());
    final reply = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Suggest cleaner titles'),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Use a chat subscription by copying the prompt into ChatGPT, Claude, Grok or Gemini. Paste the JSON reply below. Check the filenames before sharing.',
                ),
                const SizedBox(height: 12),
                SelectableText(prompt, style: const TextStyle(fontSize: 13)),
                TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: prompt)),
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy prompt'),
                ),
                input(reply, 'Paste JSON reply', lines: 4),
                if (m.ai != null)
                  Text(
                    'Send this prompt to ${m.ai!.provider.label} via API instead. Usage may cost money.',
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          if (m.ai != null)
            OutlinedButton(
              onPressed: () => Navigator.pop(c, 'api'),
              child: const Text('Send via API'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(c, 'paste'),
            child: const Text('Review reply'),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    try {
      if (result == 'api') {
        setState(() => work = 'Requesting suggestions…');
        await m.ask(batch);
      } else {
        m.applyReply(batch, reply.text);
      }
      if (mounted) {
        setState(() {
          tab = 1;
          query.clear();
          selected.clear();
        });
      }
    } catch (_) {
      note('Invalid reply. Paste just the JSON array for this selection.');
    } finally {
      if (mounted) {
        setState(() => work = '');
      }
    }
  }

  Future<void> configure() async {
    var provider = m.ai?.provider ?? Provider.openai;
    final key = TextEditingController(),
        model = TextEditingController(text: m.ai?.model ?? provider.model),
        prompt = TextEditingController(text: m.prompt);
    bool auto = false;
    final result = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: const Text('Cleanup preferences'),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  input(prompt, 'Instructions for title cleanup', lines: 4),
                  const Text(
                    'The instructions are saved locally. Leave the key empty to use copy and paste only. Never put secrets in the instructions.',
                  ),
                  DropdownButton<Provider>(
                    value: provider,
                    isExpanded: true,
                    items: [
                      for (final item in Provider.values)
                        DropdownMenuItem(value: item, child: Text(item.label)),
                    ],
                    onChanged: (v) => update(() {
                      provider = v!;
                      model.text = provider.model;
                    }),
                  ),
                  input(model, 'API model'),
                  input(key, 'API key for this session only', secret: true),
                  const Text(
                    'API usage may be billed separately. Saving replaces the current session settings.',
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Request suggestions on each scan'),
                    subtitle: Text(
                      'One request per scan using the prompt and up to $batchSize unreviewed filenames across all selected sources, including existing books. No pages or paths. Suggestions require approval. ${m.interval == 0 ? "Scheduled scans are off." : "Every ${m.interval} minutes while open."}',
                    ),
                    value: auto,
                    onChanged: (v) => update(() => auto = v!),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Save preferences'),
            ),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    m.prompt = prompt.text.trim().isEmpty ? defaultPrompt : prompt.text.trim();
    m.ai?.close();
    m.ai = key.text.trim().isEmpty
        ? null
        : Organizer(provider, model.text.trim(), key.text.trim());
    m.automatic = auto && m.ai != null;
    m.save();
    setState(() {});
    if (auto && m.ai == null) {
      note('No API key entered. Automatic requests are off.');
    }
  }

  Widget sources() => ListView(
    children: [
      const Text(
        'Watch folders',
        style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
      ),
      const Text(
        'Scan subfolders without copying books. Use a completed-download folder for new arrivals. Select titles in Files to import or send.',
      ),
      for (final folder in m.roots)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(folder),
          trailing: IconButton(
            tooltip: 'Stop watching',
            onPressed: locked
                ? null
                : () {
                    m.automatic = false;
                    m.roots.remove(folder);
                    m.save();
                    m.scan();
                  },
            icon: const Icon(Icons.remove_circle_outline),
          ),
        ),
      Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [
          FilledButton.icon(
            onPressed: locked ? null : addFolder,
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('Add folder'),
          ),
          OutlinedButton(
            onPressed: locked
                ? null
                : m.downloads == null
                ? torrent
                : () {
                    m.automatic = false;
                    m.disconnect();
                    m.scan();
                  },
            child: Text(
              m.downloads == null
                  ? 'Connect qBittorrent'
                  : 'Disconnect qBittorrent',
            ),
          ),
        ],
      ),
      const Divider(height: 36),
      const Text(
        'Scan schedule',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
      ),
      DropdownButton<int>(
        value: m.interval,
        isExpanded: true,
        items: [
          for (final e in {
            0: 'Manual only',
            15: 'Every 15 minutes',
            60: 'Hourly',
            360: 'Every 6 hours',
            1440: 'Daily',
          }.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: locked
            ? null
            : (v) {
                m.automatic = false;
                m.schedule(v!);
              },
      ),
      const Text(
        'Scans run while Mana Reader is open. Folder changes and schedule changes turn off automatic AI requests until re-enabled.',
      ),
      const Divider(height: 36),
      const Text(
        'Optional AI cleanup',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
      ),
      Text(
        m.ai == null
            ? 'Use your favorite chat by copying a prompt for selected books, or enter an API key for this session.'
            : '${m.ai!.provider.label} · ${m.automatic ? "Automatic suggestions enabled" : "Manual requests only"}',
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 12,
        children: [
          OutlinedButton(
            onPressed: locked ? null : configure,
            child: const Text('Cleanup preferences'),
          ),
          if (m.ai != null)
            TextButton(
              onPressed: () {
                m.ai?.close();
                m.ai = null;
                m.automatic = false;
                setState(() {});
              },
              child: const Text('Disconnect AI'),
            ),
        ],
      ),
    ],
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      final q = query.text.toLowerCase();
      final visible = m.files.where((f) {
        final label = m.label(f);
        return (tab != 1 || m.pending.containsKey(f.stamp)) &&
            (q.isEmpty ||
                '${f.filename} ${label.series} ${label.issue}'
                    .toLowerCase()
                    .contains(q));
      }).toList();
      final batch = m.files.where((f) => selected.contains(f.stamp)).toList();
      return Scaffold(
        appBar: AppBar(
          title: const Text('ManaShelf'),
          actions: [
            IconButton(
              onPressed: locked || (m.roots.isEmpty && m.downloads == null)
                  ? null
                  : m.scan,
              tooltip: 'Scan now',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    children: [
                      for (final (i, name) in [
                        'Files · ${m.files.length}',
                        'Review · ${m.pending.length}',
                        'Sources & schedule',
                      ].indexed)
                        ChoiceChip(
                          label: Text(name),
                          selected: i == tab,
                          onSelected: (_) => setState(() {
                            tab = i;
                            query.clear();
                            selected.clear();
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (locked) const LinearProgressIndicator(),
                  if (!locked && m.last != null && tab == 0)
                    Text(
                      'Last scan ${TimeOfDay.fromDateTime(m.last!).format(context)}   ·   ${m.arrivals.length} new this session   ·   ${m.interval == 0 ? "Manual scans" : "Every ${m.interval} min"}',
                    ),
                  if (work.isNotEmpty || m.status.isNotEmpty)
                    Text(work.isEmpty ? m.status : work, maxLines: 3),
                  if (tab == 2)
                    Expanded(child: sources())
                  else if (tab == 0 && m.files.isEmpty)
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              const Icon(
                                Icons.folder_copy_outlined,
                                size: 64,
                                color: Color(0xff5531ad),
                              ),
                              const SizedBox(height: 18),
                              const Text(
                                'Keep your books where they are',
                                style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.bold,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const Padding(
                                padding: EdgeInsets.all(16),
                                child: Text(
                                  'Choose a folder to organize without copying. Select books to send to a tablet or import for reading on this PC.',
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              Wrap(
                                spacing: 12,
                                children: [
                                  FilledButton(
                                    onPressed: locked ? null : addFolder,
                                    child: const Text('Choose a folder'),
                                  ),
                                  OutlinedButton(
                                    onPressed: locked ? null : torrent,
                                    child: const Text('Connect qBittorrent'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else ...[
                    TextField(
                      controller: query,
                      onChanged: (_) => setState(() {
                        selected.clear();
                      }),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Filter by title or filename',
                      ),
                    ),
                    if (batch.isNotEmpty && tab == 0)
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('${batch.length} selected'),
                          TextButton(
                            onPressed: locked
                                ? null
                                : () => setState(selected.clear),
                            child: const Text('Clear'),
                          ),
                          OutlinedButton(
                            onPressed: locked || batch.length > batchSize
                                ? null
                                : () => assistant(batch),
                            child: const Text('Suggest titles · max 12'),
                          ),
                          OutlinedButton(
                            onPressed: locked
                                ? null
                                : () => deliver(batch, false),
                            child: const Text('Import here'),
                          ),
                          FilledButton.icon(
                            onPressed: locked
                                ? null
                                : () => deliver(batch, true),
                            icon: const Icon(Icons.send_outlined),
                            label: const Text('Send'),
                          ),
                        ],
                      ),
                    if (visible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No matching books. Select files and choose Suggest titles to review changes.',
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: visible.length,
                        itemBuilder: (_, i) {
                          final f = visible[i],
                              label = m.label(f),
                              proposed = m.pending[f.stamp];
                          void toggle() {
                            setState(() {
                              if (!selected.add(f.stamp)) {
                                selected.remove(f.stamp);
                              }
                            });
                          }

                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: tab == 1
                                ? const Icon(Icons.auto_awesome_outlined)
                                : Checkbox(
                                    value: selected.contains(f.stamp),
                                    onChanged: locked ? null : (_) => toggle(),
                                  ),
                            onTap: locked
                                ? null
                                : tab == 1
                                ? () => adjust(f)
                                : toggle,
                            title: Text(
                              '${m.arrivals.contains(f.stamp) ? "NEW   " : ""}${label.series}  ${label.issue}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              tab == 1
                                  ? 'Proposed  →  ${proposed!.series}  ${proposed.issue}\n${f.filename}'
                                  : '${f.origin == "qBittorrent" ? "qBittorrent · " : ""}${(f.size / 1048576).toStringAsFixed(1)} MB  ·  ${f.filename}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: tab == 0
                                ? IconButton(
                                    tooltip: 'Edit title',
                                    onPressed: locked ? null : () => adjust(f),
                                    icon: const Icon(Icons.edit_outlined),
                                  )
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Dismiss',
                                        onPressed: locked
                                            ? null
                                            : () => m.resolve(f, null),
                                        icon: const Icon(Icons.close),
                                      ),
                                      IconButton(
                                        tooltip: 'Approve',
                                        onPressed: locked
                                            ? null
                                            : () => m.resolve(f, proposed),
                                        icon: const Icon(
                                          Icons.check_circle_outline,
                                        ),
                                      ),
                                    ],
                                  ),
                          );
                        },
                      ),
                    ),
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
