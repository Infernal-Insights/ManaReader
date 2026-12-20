import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'brand.dart';
import 'desktop_access.dart';
import 'folder_dialog.dart';
import 'folder_import.dart';
import 'formats.dart';
import 'catalog.dart';
import 'manager.dart';
import 'organizer.dart';
import 'tablet_optimization_dialog.dart';

const downloadPage = String.fromEnvironment('DESKTOP_URL');
const _secondary = TextStyle(color: muted, height: 1.45);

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
              'On the PC, open ManaShelf from Mana Reader. Choose your manga folder and select the books you want to send.',
            ),
            const SizedBox(height: 18),
            const Text(
              '3   Send over home Wi-Fi',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Connect both devices to the same trusted Wi-Fi. Tap Receive here and keep the window open. In ManaShelf, choose Send and enter the address and code shown here.',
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
  String? hint,
  FormFieldValidator<String>? validate,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 7),
  child: TextFormField(
    controller: c,
    validator: validate,
    obscureText: secret,
    autocorrect: false,
    enableSuggestions: false,
    maxLines: lines,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      errorMaxLines: 3,
      border: const OutlineInputBorder(),
    ),
  ),
);

Future<void> _configureCleanup(BuildContext context, Manager m) async {
  final current = m.ai;
  var provider = current?.provider ?? Provider.openai;
  final key = TextEditingController(),
      model = TextEditingController(text: current?.model ?? provider.model),
      prompt = TextEditingController(text: m.prompt);
  final form = GlobalKey<FormState>();
  bool useApi = current != null;
  bool auto = m.automatic;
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
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'In Files, select up to $batchSize books and choose Suggest titles. Copy the prompt into your chat app, then paste the reply back. You approve each change in Review.',
                  ),
                  const SizedBox(height: 12),
                  input(prompt, 'Title instructions', lines: 4),
                  const Text(
                    'Saved on this computer and shared with the filenames in each prompt. Keep private details out of these instructions.',
                    style: _secondary,
                  ),
                  const Divider(height: 28),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Use a provider API'),
                    subtitle: Text(
                      useApi
                          ? 'API charges may be separate from your chat subscription. Keys last until you disconnect or quit.'
                          : current == null
                          ? 'Optional. Copy and paste works without an API key.'
                          : 'Saving will disconnect ${current.provider.label} and stop automatic requests.',
                    ),
                    value: useApi,
                    onChanged: (v) => update(() {
                      useApi = v;
                      auto = false;
                    }),
                  ),
                  if (useApi) ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<Provider>(
                      decoration: const InputDecoration(
                        labelText: 'Provider',
                        border: OutlineInputBorder(),
                      ),
                      initialValue: provider,
                      isExpanded: true,
                      items: [
                        for (final item in Provider.values)
                          DropdownMenuItem(
                            value: item,
                            child: Text(item.label),
                          ),
                      ],
                      onChanged: (v) {
                        if (v == null || v == provider) return;
                        update(() {
                          provider = v;
                          model.text = provider.model;
                          key.clear();
                          auto = false;
                        });
                      },
                    ),
                    input(
                      model,
                      'API model',
                      validate: (v) =>
                          RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(v!.trim())
                          ? null
                          : 'Enter the model ID without spaces or slashes.',
                    ),
                    input(
                      key,
                      current?.provider == provider
                          ? 'New API key (leave blank to keep current key)'
                          : 'API key for this session',
                      secret: true,
                      validate: (v) =>
                          v!.trim().isEmpty && current?.provider != provider
                          ? 'Enter a key or turn off the API to use copy and paste.'
                          : null,
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Request suggestions on each scan'),
                      subtitle: Text(
                        'Send up to $batchSize unreviewed filenames and your instructions to ${provider.label} per scan. This includes older books from all sources. Pages and folder paths stay private. ${m.interval == 0 ? "Scheduled scans are off." : "Scans run every ${m.interval} minutes while open."}',
                      ),
                      value: auto,
                      onChanged: (v) => update(() => auto = v!),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(c, true);
            },
            child: const Text('Save preferences'),
          ),
        ],
      ),
    ),
  );
  if (result != true || !context.mounted) return;
  m.prompt = prompt.text.trim().isEmpty ? defaultPrompt : prompt.text.trim();
  current?.close();
  m.ai = useApi
      ? Organizer(
          provider,
          model.text.trim(),
          key.text.trim().isEmpty ? current!.key : key.text.trim(),
        )
      : null;
  m.automatic = auto && m.ai != null;
  m.save();
}

class DesktopManager extends StatefulWidget {
  const DesktopManager(
    this.manager,
    this.shelf, {
    super.key,
    this.startOnSources = false,
  });
  final Manager manager;
  final Shelf shelf;
  final bool startOnSources;
  @override
  State<DesktopManager> createState() => _DesktopState();
}

class _DesktopState extends State<DesktopManager> {
  Manager get m => widget.manager;
  late int tab = widget.startOnSources ? 2 : 0;
  final selected = <String>{};
  final query = TextEditingController();
  String work = '';
  bool get locked => m.busy || work.isNotEmpty;
  bool get aiFailed => m.status.startsWith('AI request failed');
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
    if (!mounted || folder == null || locked) return;
    if (Platform.isMacOS) {
      final saved = await macAccess.remember(folder);
      if (!mounted || locked) return;
      if (!saved) {
        note('Could not save access to this folder. Please choose it again.');
        return;
      }
    }
    if (m.roots.contains(folder)) {
      note(
        'Already watching this folder. Choose Scan now to check for new books.',
      );
      return;
    }
    m.automatic = false;
    m.roots.add(folder);
    m.save();
    await m.scan();
    if (mounted && (m.status.isEmpty || m.files.isNotEmpty)) switchTab(0);
  }

  Future<void> torrent() async {
    final port = TextEditingController(text: '8080'),
        user = TextEditingController(),
        password = TextEditingController(),
        category = TextEditingController();
    final form = GlobalKey<FormState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          'Connect qBittorrent',
          style: headline.copyWith(fontSize: 22),
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Find completed books in qBittorrent on this computer. ManaShelf reads the download list without changing your torrents.',
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Enable the Web UI in qBittorrent settings. Enter its port and sign-in details for this computer (127.0.0.1).',
                    style: _secondary,
                  ),
                  const SizedBox(height: 8),
                  input(
                    port,
                    'Local Web UI port',
                    validate: (value) {
                      final number = int.tryParse(value!.trim());
                      return number == null || number < 1 || number > 65535
                          ? 'Use a port from 1 to 65535.'
                          : null;
                    },
                  ),
                  if (Platform.isMacOS)
                    const Text(
                      'Choose your downloads folder in ManaShelf to grant macOS access to completed files.',
                      style: _secondary,
                    ),
                  input(user, 'Web UI username'),
                  input(password, 'Web UI password', secret: true),
                  input(
                    category,
                    'Category (optional)',
                    hint: 'All categories',
                  ),
                  const Text(
                    'Credentials last until you disconnect or quit. You can also watch a completed-downloads folder without signing in.',
                    style: _secondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(c, true);
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || locked) return;
    m.automatic = false;
    m.downloads = CompletedDownloads(
      int.parse(port.text.trim()),
      user.text,
      password.text,
      category.text.trim(),
    );
    await m.scan();
    if (mounted) switchTab(m.downloads == null ? 2 : 0);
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

  Future<void> optimize(DesktopFile source) async {
    final approved = m.approved[source.stamp];
    final copy = await showDialog<DesktopFile>(
      context: context,
      barrierDismissible: false,
      builder: (_) => TabletOptimizationDialog(source, approved: approved),
    );
    if (mounted && copy != null) {
      await deliver([copy], true, original: source);
    }
  }

  Future<void> deliver(
    List<DesktopFile> books,
    bool send, {
    DesktopFile? original,
  }) async {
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
        builder: (_) => FolderDialog(
          widget.shelf,
          null,
          m.approved,
          selection: files,
          fromManager: true,
        ),
      );
      if (mounted && added == books.length) setState(selected.clear);
      return;
    }
    final address = TextEditingController(), code = TextEditingController();
    final form = GlobalKey<FormState>();
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          'Send ${books.length} ${books.length == 1 ? "book" : "books"} over Wi-Fi',
          style: headline.copyWith(fontSize: 22),
        ),
        content: SizedBox(
          width: 430,
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'On the receiving device, open Wi-Fi transfer in Mana Reader. Keep it open and enter the details shown there.',
                  ),
                  const SizedBox(height: 12),
                  input(
                    address,
                    'Device address',
                    hint: 'http://192.168.1.10:8080',
                    validate: (v) {
                      final uri = Uri.tryParse(v!.trim());
                      return uri == null ||
                              uri.scheme != 'http' ||
                              !uri.hasPort ||
                              uri.host.isEmpty
                          ? 'Enter the full address including http:// and the port.'
                          : null;
                    },
                  ),
                  input(
                    code,
                    'Transfer code',
                    hint: '8 digits',
                    validate: (v) => RegExp(r'^\d{8}$').hasMatch(v!.trim())
                        ? null
                        : 'Enter the eight digits shown on your device.',
                  ),
                  const Text(
                    'Use the same trusted Wi-Fi network. Transfers are unencrypted and limited to 1 GiB per book.',
                    style: _secondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(c, true);
            },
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
          m.approved[original?.stamp ?? f.stamp],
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
              '${original == null ? "Unsent books stay selected." : "Your exported copy is saved on this computer."}\n\n${failed.join("\n\n")}',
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
    final form = GlobalKey<FormState>();
    bool copied = false;
    final result = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: Text(
            'Suggest cleaner titles',
            style: headline.copyWith(fontSize: 22),
          ),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Copy the prompt into ChatGPT, Claude, Grok or Gemini. Paste its full JSON reply below to review changes.',
                    ),
                    const SizedBox(height: 12),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Preview prompt'),
                      subtitle: Text(
                        '${batch.length} ${batch.length == 1 ? "filename" : "filenames"} and your instructions. No pages or folder paths.',
                      ),
                      children: [
                        SelectableText(
                          prompt,
                          style: const TextStyle(fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: prompt));
                        if (c.mounted) update(() => copied = true);
                      },
                      icon: Icon(copied ? Icons.check : Icons.copy),
                      label: Text(copied ? 'Copied' : 'Copy prompt'),
                    ),
                    input(
                      reply,
                      'Paste JSON reply',
                      lines: 4,
                      validate: (v) {
                        try {
                          parseSuggestions(v!, batch.length);
                          return null;
                        } on FormatException {
                          return 'Paste just the JSON array for these books, including the square brackets.';
                        }
                      },
                    ),
                    if (m.ai != null)
                      Text(
                        'You can also send this prompt directly to ${m.ai!.provider.label}. API charges may apply.',
                        style: _secondary,
                      ),
                  ],
                ),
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
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(c, 'paste');
              },
              child: const Text('Review reply'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    try {
      if (result == 'api') {
        setState(() => work = 'Requesting suggestions…');
        if (aiFailed) m.status = '';
        await m.ask(batch);
        if (!mounted || aiFailed) return;
      } else {
        m.applyReply(batch, reply.text);
      }
      if (!mounted) return;
      if (batch.any((file) => m.pending.containsKey(file.stamp))) {
        switchTab(1);
      } else {
        note('No title changes suggested for these books.');
      }
    } on FileSystemException {
      note('Could not save suggestions. Check folder access and try again.');
    } finally {
      if (mounted) setState(() => work = '');
    }
  }

  Future<void> configure() async {
    final previous = m.ai;
    await _configureCleanup(context, m);
    if (mounted) {
      setState(() {
        if (aiFailed && m.ai != previous) m.status = '';
      });
    }
  }

  static const _line = Color(0xffe7e1dd);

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
      'Refresh Files while Mana Reader is open. You choose which books to import or send.',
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
          ? 'Select books in Files and choose Suggest titles. Use a chat app or connect a provider API.'
          : '${m.ai!.provider.label} API · ${m.automatic ? "Suggestions on each scan" : "Manual requests only"}. Approve title changes in Review.',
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
                      if (aiFailed) m.status = '';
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
          'Scan a folder and all its subfolders, or list completed qBittorrent downloads. Scans leave the originals in place and show results in Files.',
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
                    tooltip: 'Stop watching this folder. Books stay on disk.',
                    onPressed: locked
                        ? null
                        : () async {
                            m.automatic = false;
                            m.roots.remove(folder);
                            m.save();
                            if (Platform.isMacOS) {
                              await macAccess.prune(widget.shelf, m.roots);
                              if (!mounted) return;
                            }
                            m.scan();
                          },
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
                ),
              if (m.downloads case final source?)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.link_rounded, color: plum),
                  title: Text(
                    m.busy ? 'Checking qBittorrent…' : 'qBittorrent connected',
                  ),
                  subtitle: Text(
                    'Local port ${source.port} · ${source.category.isEmpty ? "All categories" : source.category} · This session only',
                  ),
                ),
              if (configured) const SizedBox(height: 12),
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
        if (m.ai != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 16, 4, 0),
            child: Text(
              'Changing sources or the schedule pauses automatic requests. Turn them back on in Cleanup preferences.',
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

  Widget statusBar() {
    final message = work.isEmpty ? m.status : work;
    if (locked) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(message, maxLines: 1, overflow: TextOverflow.ellipsis),
      );
    }
    final reconnect =
        m.status.contains('qBittorrent is unavailable') && m.downloads == null;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xffffedd9),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const Icon(Icons.info_outline_rounded, color: Color(0xff85431a)),
            const SizedBox(width: 10),
            Expanded(
              child: Tooltip(
                message: message,
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (aiFailed)
              TextButton(onPressed: configure, child: const Text('AI setup'))
            else if (reconnect)
              TextButton(onPressed: torrent, child: const Text('Reconnect'))
            else if (tab != 2)
              TextButton(
                onPressed: () => switchTab(2),
                child: const Text('Sources'),
              )
            else if (configured)
              TextButton(onPressed: m.scan, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }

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
                  ? 'In Files, select up to $batchSize books and choose Suggest titles. Edit, approve or dismiss each suggestion here.'
                  : configured
                  ? 'Check your folders and completed downloads. Image ZIPs work just like CBZ comics.'
                  : 'Find books in a folder and its subfolders without copying them. Choose what to read on this computer or send to a tablet.',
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
    final canOptimize =
        batch.length == 1 && formatLabel(batch.single.filename) == 'CBZ';
    const suggestionHint = 'Suggest titles for up to $batchSize books';
    final tabletHint = canOptimize
        ? 'Optimize for tablet'
        : 'Select one CBZ or image ZIP to optimize for tablet';
    const importHint =
        'Import here · Read in place or copy to Mana Reader on this computer';
    const sendHint = 'Send to another device over Wi-Fi';
    final onOptimize = !locked && canOptimize
        ? () => optimize(batch.single)
        : null;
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
              tooltip: suggestionHint,
              onPressed: suggest ? () => assistant(batch) : null,
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
            if (hasManaShelf)
              IconButton(
                tooltip: tabletHint,
                onPressed: onOptimize,
                icon: const Icon(Icons.tablet_android_rounded),
              ),
            IconButton(
              tooltip: importHint,
              onPressed: locked ? null : () => deliver(batch, false),
              icon: const Icon(Icons.library_add_outlined),
            ),
            IconButton.filled(
              tooltip: sendHint,
              onPressed: locked ? null : () => deliver(batch, true),
              icon: const Icon(Icons.send_outlined),
            ),
          ] else
            Expanded(
              flex: 5,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Tooltip(
                    message: suggestionHint,
                    child: TextButton.icon(
                      style: actionStyle,
                      onPressed: suggest ? () => assistant(batch) : null,
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: const Text('Suggest titles'),
                    ),
                  ),
                  if (hasManaShelf)
                    Tooltip(
                      message: tabletHint,
                      child: TextButton.icon(
                        style: actionStyle,
                        onPressed: onOptimize,
                        icon: const Icon(Icons.tablet_android_rounded),
                        label: const Text('Optimize for tablet'),
                      ),
                    ),
                  Tooltip(
                    message: importHint,
                    child: OutlinedButton.icon(
                      style: actionStyle,
                      onPressed: locked ? null : () => deliver(batch, false),
                      icon: const Icon(Icons.library_add_outlined),
                      label: const Text('Import here'),
                    ),
                  ),
                  Tooltip(
                    message: sendHint,
                    child: FilledButton.icon(
                      style: actionStyle,
                      onPressed: locked ? null : () => deliver(batch, true),
                      icon: const Icon(Icons.send_outlined),
                      label: const Text('Send'),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _fileRow(DesktopFile f, bool compact) {
    final stamp = f.stamp;
    final chosen = selected.contains(stamp);
    final label = m.label(f);
    final proposed = tab == 1 ? m.pending[stamp] : null;
    final size = bookSizeLabel(f.size);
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
                      formatLabel(f.filename),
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
            if (space.maxHeight >= 440 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  tab == 1
                      ? 'Approvals apply to future imports and transfers. Original filenames stay the same.'
                      : batch.length > batchSize
                      ? 'To suggest titles, select up to $batchSize books at a time.'
                      : hasManaShelf &&
                            batch.length == 1 &&
                            formatLabel(batch.single.filename) == 'CBZ'
                      ? 'Choose the tablet icon to preview a smaller copy, or send the original over Wi-Fi.'
                      : 'Select books to import into Mana Reader on this computer or send over Wi-Fi.',
                  style: _secondary,
                ),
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
                formatLabel(f.filename),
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
                if (work.isNotEmpty || m.status.isNotEmpty) statusBar(),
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
