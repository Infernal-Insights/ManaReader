import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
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

Future<void> _configureCleanup(BuildContext context, Manager m) async {
  var provider = m.ai?.provider ?? Provider.openai;
  final key = TextEditingController(),
      model = TextEditingController(text: m.ai?.model ?? provider.model),
      prompt = TextEditingController(text: m.prompt);
  bool auto = false;
  final result = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, update) => AlertDialog(
        title: Text(
          'AI cleanup preferences',
          style: headline.copyWith(fontSize: 22),
        ),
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
  if (result != true || !context.mounted) return;
  m.prompt = prompt.text.trim().isEmpty ? defaultPrompt : prompt.text.trim();
  m.ai?.close();
  m.ai = key.text.trim().isEmpty
      ? null
      : Organizer(provider, model.text.trim(), key.text.trim());
  m.automatic = auto && m.ai != null;
  m.save();

  if (auto && m.ai == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('No API key entered. Automatic requests are off.'),
      ),
    );
  }
}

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
    if (!send) {
      final files = FolderScan([
        for (final f in books)
          (
            path: f.path,
            relative: f.filename,
            name: f.filename,
            size: f.size,
            labels: f.guess,
          ),
      ], []);
      final added = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            FolderDialog(widget.shelf, null, m.approved, selection: files),
      );
      if (mounted && added == books.length) setState(selected.clear);
      return;
    }
    final address = TextEditingController(), code = TextEditingController();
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
        final duplicate = (await sendBook(
          Uri.parse(address.text.trim()),
          code.text.trim(),
          file,
          f.filename,
          m.approved[f.stamp],
        )).startsWith('Already');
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
        if (e is SocketException ||
            e is FormatException && e.message.contains('code')) {
          break;
        }
      }
    }
    if (!mounted) return;
    setState(() => work = '');
    final summary = '$success sent · $skipped already in library';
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
    await _configureCleanup(context, m);
    if (mounted) setState(() {});
  }

  static const _line = Color(0xffe7e1dd);
  static const _secondary = TextStyle(color: Color(0xff655e6c), height: 1.45);

  Widget _section(IconData icon, String heading, String detail, Widget child) =>
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(icon, color: plum, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(heading, style: headline.copyWith(fontSize: 21)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(detail, style: _secondary),
            const SizedBox(height: 16),
            child,
          ],
        ),
      );

  Widget sources() {
    final schedule = _section(
      Icons.schedule_rounded,
      'Scan schedule',
      'Check for new books while Mana Reader is open.',
      DropdownButtonFormField<int>(
        key: ValueKey(m.interval),
        initialValue: m.interval,
        isExpanded: true,
        decoration: InputDecoration(
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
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
                if (v == null || v == m.interval) return;
                m.automatic = false;
                m.schedule(v);
              },
      ),
    );
    final cleanup = _section(
      Icons.auto_awesome_outlined,
      'Optional AI cleanup',
      m.ai == null
          ? 'Copy prompts into a chat or use an API key for this session.'
          : '${m.ai!.provider.label} · ${m.automatic ? "Automatic suggestions enabled" : "Manual requests only"}',
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton(
            style: actionStyle,
            onPressed: locked ? null : configure,
            child: const Text('Cleanup preferences'),
          ),
          if (m.ai != null)
            TextButton(
              onPressed: locked
                  ? null
                  : () {
                      m.ai?.close();
                      m.ai = null;
                      m.automatic = false;
                      setState(() {});
                    },
              child: const Text('Disconnect AI'),
            ),
        ],
      ),
    );
    return ListView(
      key: const PageStorageKey('sources'),
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        _section(
          Icons.folder_open_rounded,
          'Watch folders',
          'Scan folders and subfolders without moving your books. For downloads, choose a folder with completed files only.',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final folder in m.roots)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined, color: plum),
                  title: Tooltip(
                    message: folder,
                    child: Text(
                      folder,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 2,
                    ),
                  ),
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
              if (m.roots.isNotEmpty) const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    style: actionStyle,
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Add folder'),
                  ),
                  OutlinedButton.icon(
                    style: actionStyle,
                    icon: Icon(
                      m.downloads == null
                          ? Icons.download_rounded
                          : Icons.link_off,
                    ),
                    onPressed: locked
                        ? null
                        : m.downloads == null
                        ? torrent
                        : () {
                            m.automatic = false;
                            m.disconnect();
                            m.scan();
                          },
                    label: Text(
                      m.downloads == null
                          ? 'Connect qBittorrent'
                          : 'Disconnect qBittorrent',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, space) {
            if (space.maxWidth < 760 ||
                MediaQuery.textScalerOf(context).scale(14) > 16) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [schedule, const SizedBox(height: 16), cleanup],
              );
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: schedule),
                  const SizedBox(width: 16),
                  Expanded(child: cleanup),
                ],
              ),
            );
          },
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 16, 4, 0),
          child: Text(
            'Changing folders or the schedule pauses automatic AI requests until you turn them back on.',
            style: _secondary,
          ),
        ),
      ],
    );
  }

  void switchTab(int index) => setState(() {
    tab = index;
    query.clear();
    selected.clear();
  });

  bool get configured => m.roots.isNotEmpty || m.downloads != null;

  Widget navigation(bool wide) {
    final compact = MediaQuery.sizeOf(context).width < 500;
    final destinations = [
      (Icons.library_books_outlined, 'Files', m.files.length),
      (Icons.rate_review_outlined, 'Review', m.pending.length),
      (Icons.tune_rounded, 'Sources & schedule', null),
    ];
    final items = [
      for (final (i, entry) in destinations.indexed)
        Material(
          color: tab == i ? peach : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: Semantics(
            selected: tab == i,
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => switchTab(i),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 14,
                  vertical: 13,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: wide
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  children: [
                    if (!compact) ...[
                      Icon(entry.$1, size: 20, color: tab == i ? plum : ink),
                      const SizedBox(width: 10),
                    ],
                    Flexible(
                      fit: wide ? FlexFit.tight : FlexFit.loose,
                      child: Text(
                        compact && i == 2 ? 'Sources' : entry.$2,
                        style: TextStyle(
                          color: tab == i ? plum : ink,
                          fontWeight: tab == i
                              ? FontWeight.bold
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (entry.$3 != null && !compact) ...[
                      const SizedBox(width: 8),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: tab == i
                              ? Colors.white.withValues(alpha: .66)
                              : const Color(0xffeae4db),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          child: Text(
                            entry.$3.toString(),
                            style: TextStyle(
                              fontSize: 12,
                              color: tab == i ? plum : muted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
    if (!wide) {
      return Row(
        children: [
          for (final (i, item) in items.indexed)
            Expanded(flex: i == 2 ? 4 : 3, child: item),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [...items, aiButton(wide: true)],
    );
  }

  Widget header() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const BrandMark('manashelf', 32),
      const SizedBox(width: 10),
      Text('ManaShelf', style: headline.copyWith(fontSize: 22)),
    ],
  );

  Widget aiButton({bool wide = false}) => Tooltip(
    message: 'AI cleanup preferences',
    child: TextButton.icon(
      style: wide
          ? TextButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            )
          : null,
      onPressed: locked ? null : configure,
      icon: const Icon(Icons.auto_awesome_outlined, size: 20),
      label: Text(wide ? 'AI cleanup' : 'AI'),
    ),
  );

  Widget scanButton() => IconButton(
    onPressed: locked || !configured ? null : m.scan,
    tooltip: 'Scan now',
    icon: const Icon(Icons.refresh_rounded),
  );

  Widget sidebar() => Container(
    width: 254,
    decoration: const BoxDecoration(
      color: Color(0xfff6f1ea),
      border: Border(right: BorderSide(color: Color(0xffe9e1d8))),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: FittedBox(
            alignment: Alignment.centerLeft,
            fit: BoxFit.scaleDown,
            child: header(),
          ),
        ),
        const SizedBox(height: 28),
        Expanded(child: SingleChildScrollView(child: navigation(true))),
        if (configured)
          ListTile(
            contentPadding: const EdgeInsets.only(left: 10),
            title: Text(
              m.interval == 0 ? 'Manual scans' : 'Every ${m.interval} min',
            ),
            subtitle: m.last == null
                ? null
                : Text(
                    'Last scan ${TimeOfDay.fromDateTime(m.last!).format(context)}',
                  ),
            trailing: scanButton(),
          ),
        const Divider(height: 26),
        TextButton.icon(
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            foregroundColor: ink,
          ),
          onPressed: () => Navigator.maybePop(context),
          icon: const BrandMark('manareader', 26),
          label: const Text('Back to Mana Reader'),
        ),
      ],
    ),
  );

  Widget welcome({bool review = false}) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        children: [
          if (review)
            const Icon(Icons.auto_awesome_outlined, size: 56, color: plum)
          else
            const SizedBox(
              width: 384,
              child: AspectRatio(
                aspectRatio: 2,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        image: DecorationImage(
                          image: AssetImage('assets/shelf_scene.png'),
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment(0, .05),
                      child: FractionallySizedBox(
                        widthFactor: .26,
                        heightFactor: .52,
                        child: FittedBox(child: BrandMark('manashelf', 132)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 14),
          Text(
            review
                ? 'No titles to review'
                : configured
                ? 'No books found'
                : 'Organize your collection',
            style: headline,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: Text(
              review
                  ? 'Select books in Files and choose Suggest titles. You can edit or approve each suggestion here.'
                  : configured
                  ? 'Check your sources or add a folder that contains supported books.'
                  : 'Choose a folder to organize books without moving them. Read on this PC or send a selection to your tablet.',
              textAlign: TextAlign.center,
              style: const TextStyle(height: 1.55, fontSize: 16),
            ),
          ),
          const SizedBox(height: 26),
          if (review)
            FilledButton.icon(
              onPressed: () => switchTab(0),
              icon: const Icon(Icons.library_books_outlined),
              label: const Text('Browse files'),
            )
          else
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                FilledButton.icon(
                  style: actionStyle,
                  onPressed: locked ? null : addFolder,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Choose a folder'),
                ),
                OutlinedButton.icon(
                  style: actionStyle,
                  onPressed: locked
                      ? null
                      : configured
                      ? () => switchTab(2)
                      : torrent,
                  icon: Icon(
                    configured ? Icons.tune_rounded : Icons.download_rounded,
                  ),
                  label: Text(
                    configured ? 'Manage sources' : 'Connect qBittorrent',
                  ),
                ),
              ],
            ),
        ],
      ),
    ),
  );

  Widget _selectionBar(List<DesktopFile> batch, bool compact) {
    final suggest = !locked && batch.length <= batchSize;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Clear selection',
            onPressed: locked ? null : () => setState(selected.clear),
            icon: const Icon(Icons.close_rounded),
          ),
          Expanded(
            child: Text(
              '${batch.length} selected',
              style: const TextStyle(color: plum, fontWeight: FontWeight.w600),
            ),
          ),
          if (compact) ...[
            IconButton(
              tooltip: 'Suggest titles · max $batchSize',
              onPressed: suggest ? () => assistant(batch) : null,
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
            IconButton(
              tooltip: 'Import here',
              onPressed: locked ? null : () => deliver(batch, false),
              icon: const Icon(Icons.library_add_outlined),
            ),
            IconButton.filled(
              tooltip: 'Send',
              onPressed: locked ? null : () => deliver(batch, true),
              icon: const Icon(Icons.send_outlined),
            ),
          ] else ...[
            TextButton.icon(
              onPressed: suggest ? () => assistant(batch) : null,
              icon: const Icon(Icons.auto_awesome_outlined),
              label: const Text('Suggest titles · max $batchSize'),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              style: actionStyle,
              onPressed: locked ? null : () => deliver(batch, false),
              child: const Text('Import here'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: actionStyle,
              onPressed: locked ? null : () => deliver(batch, true),
              icon: const Icon(Icons.send_outlined),
              label: const Text('Send'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _fileRow(DesktopFile f, bool compact) {
    final stamp = f.stamp;
    final chosen = selected.contains(stamp);
    final label = m.label(f);
    final proposed = tab == 1 ? m.pending[stamp] : null;
    final size = f.size < 1048576
        ? '${(f.size / 1024).ceil()} KB'
        : '${(f.size / 1048576).toStringAsFixed(1)} MB';
    String title(Labels value) =>
        [value.series, if (value.issue.isNotEmpty) value.issue].join('  ·  ');
    void toggle() => setState(() {
      if (!selected.add(stamp)) selected.remove(stamp);
    });

    return Ink(
      color: chosen ? peach : Colors.white,
      child: InkWell(
        onTap: locked
            ? null
            : proposed == null
            ? toggle
            : () => adjust(f),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 4 : 12,
            vertical: 10,
          ),
          child: Row(
            children: [
              if (proposed == null)
                Checkbox(
                  value: chosen,
                  semanticLabel: 'Select ${title(label)}',
                  onChanged: locked ? null : (_) => toggle(),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: f.path,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (proposed != null)
                        Text(
                          'Current  ·  ${title(label)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _secondary,
                        ),
                      Text(
                        proposed == null
                            ? title(label)
                            : 'Suggested  ·  ${title(proposed)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: chosen || proposed != null ? plum : ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${m.arrivals.contains(stamp) ? "New  ·  " : ""}${f.origin == "qBittorrent" ? "qBittorrent  ·  " : ""}${compact ? "$size  ·  " : ""}${f.filename}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _secondary.copyWith(fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      f.filename.split('.').last.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: plum,
                      ),
                    ),
                    Text(size, style: _secondary.copyWith(fontSize: 13)),
                  ],
                ),
              ],
              const SizedBox(width: 8),
              if (proposed == null)
                IconButton(
                  tooltip: 'Edit title',
                  onPressed: locked ? null : () => adjust(f),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                )
              else ...[
                IconButton(
                  tooltip: 'Dismiss',
                  onPressed: locked ? null : () => m.resolve(f, null),
                  icon: const Icon(Icons.close),
                ),
                IconButton.filledTonal(
                  tooltip: 'Approve',
                  onPressed: locked ? null : () => m.resolve(f, proposed),
                  icon: const Icon(Icons.check_rounded),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileBrowser(
    List<DesktopFile> visible,
    List<DesktopFile> batch,
    bool wide,
  ) => LayoutBuilder(
    builder: (context, space) {
      final compact =
          space.maxWidth < 600 ||
          MediaQuery.textScalerOf(context).scale(14) > 16;
      final short = space.maxHeight < 360;
      final stats = [
        '${visible.length} ${visible.length == 1 ? "book" : "books"}',
        if (tab == 0 && m.arrivals.isNotEmpty)
          '${m.arrivals.length} new this session',
        if (!wide && m.last != null)
          'Last scan ${TimeOfDay.fromDateTime(m.last!).format(context)}',
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!short) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    tab == 0 ? 'Your files' : 'Review titles',
                    style: headline.copyWith(fontSize: compact ? 24 : 28),
                  ),
                ),
                if (tab == 0 && wide)
                  OutlinedButton.icon(
                    style: actionStyle,
                    onPressed: locked ? null : addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Add folder'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: query,
            onChanged: (_) => setState(selected.clear),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Filter by title or filename',
              suffixIcon: query.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear filter',
                      onPressed: () => setState(() {
                        query.clear();
                        selected.clear();
                      }),
                      icon: const Icon(Icons.close_rounded),
                    ),
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _line),
              ),
            ),
          ),
          if (!short)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(stats.join('  ·  '), style: _secondary),
            )
          else
            const SizedBox(height: 8),
          Expanded(
            child: Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(
                side: const BorderSide(color: _line),
                borderRadius: BorderRadius.circular(16),
              ),
              clipBehavior: Clip.antiAlias,
              child: visible.isEmpty
                  ? const Center(
                      child: Text(
                        'No matches. Try another title or filename.',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      key: ValueKey(tab),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, color: _line),
                      itemBuilder: (_, i) => _fileRow(visible[i], compact),
                    ),
            ),
          ),
          if (batch.isNotEmpty && tab == 0)
            _selectionBar(batch, compact || space.maxWidth < 770),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      final q = query.text.trim().toLowerCase();
      final visible = tab == 2 || (tab == 0 && q.isEmpty)
          ? m.files
          : m.files.where((f) {
              final proposal = tab == 1 ? m.pending[f.stamp] : null;
              if (tab == 1 && proposal == null) return false;
              if (q.isEmpty) return true;
              final label = m.label(f);
              return [
                f.filename,
                label.series,
                label.issue,
                if (proposal != null) ...[proposal.series, proposal.issue],
              ].join(' ').toLowerCase().contains(q);
            }).toList();
      final batch = selected.isEmpty
          ? const <DesktopFile>[]
          : m.files.where((f) => selected.contains(f.stamp)).toList();
      final wide =
          MediaQuery.sizeOf(context).width >= 900 &&
          MediaQuery.textScalerOf(context).scale(14) <= 16;
      final content = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 16,
              wide ? 26 : 8,
              wide ? 32 : 16,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!wide) ...[navigation(false), const SizedBox(height: 12)],
                if (locked) const LinearProgressIndicator(),
                if (work.isNotEmpty || m.status.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(work.isEmpty ? m.status : work, maxLines: 3),
                  ),
                if (tab == 2)
                  Expanded(child: sources())
                else if ((tab == 0 && m.files.isEmpty) ||
                    (tab == 1 && m.pending.isEmpty))
                  Expanded(child: welcome(review: tab == 1))
                else
                  Expanded(child: _fileBrowser(visible, batch, wide)),
              ],
            ),
          ),
        ),
      );
      return Scaffold(
        appBar: wide
            ? null
            : AppBar(
                title: FittedBox(fit: BoxFit.scaleDown, child: header()),
                actions: [aiButton(), scanButton()],
              ),
        body: wide
            ? Row(
                children: [
                  sidebar(),
                  Expanded(child: content),
                ],
              )
            : content,
      );
    },
  );
}
