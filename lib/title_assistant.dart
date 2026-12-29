import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'brand.dart';
import 'claude_batch.dart';
import 'local_librarian.dart';
import 'local_setup.dart';
import 'manager.dart';
import 'organizer.dart';
import 'services.dart' show storeBuild;

// Personal Windows previews opt in explicitly. Distribution in a paid app
// requires a separate OpenAI approval.
const planPreview = !storeBuild && bool.fromEnvironment('MANA_CHATGPT_PREVIEW');

Future<bool> titleAssistant(
  BuildContext context,
  Manager manager,
  List<DesktopFile> books,
) async {
  if (manager.busy || manager.reviewing || manager.editingSuggestions) {
    return false;
  }
  manager.editingSuggestions = true;
  try {
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _Assistant(manager, books),
        ) ??
        false;
  } finally {
    manager.editingSuggestions = false;
  }
}

class _Assistant extends StatefulWidget {
  const _Assistant(this.manager, this.books);
  final Manager manager;
  final List<DesktopFile> books;
  @override
  State<_Assistant> createState() => _AssistantState();
}

class _AssistantState extends State<_Assistant> {
  Manager get m => widget.manager;
  bool get setup => widget.books.isEmpty;
  final local = LocalLibrarian();
  late final names = widget.books.map((f) => f.filename).toList();
  late final instructions = TextEditingController(text: m.prompt);
  final reply = TextEditingController();
  final key = TextEditingController();
  late Provider provider = m.ai?.provider ?? Provider.openai;
  late final model = TextEditingController(text: m.ai?.model ?? provider.model);
  late TitleMethod method = m.method == TitleMethod.chatgpt && !planPreview
      ? TitleMethod.paste
      : m.method;
  late String? account = m.chat.accounts.firstOrNull;
  late bool automatic = m.automatic && method == TitleMethod.local;
  ClaudeBatch? bridge;
  bool ready = false, signingIn = false, copied = false;
  String? activity, error;
  bool get busy => activity != null;
  String get prefs => instructions.text.trim().isEmpty
      ? defaultPrompt
      : instructions.text.trim();
  String get prompt => makePrompt(prefs, names);
  bool get waiting => bridge != null;
  bool get limit => error?.contains('limit reached') == true;

  @override
  void dispose() {
    bridge?.close();
    if (signingIn) unawaited(m.chat.disconnect().catchError((_) {}));
    local.close();
    for (final field in [instructions, reply, key, model]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> run(String label, Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      activity = label;
      error = null;
    });
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) error = e.message;
    } on FileSystemException {
      if (mounted) {
        error = 'Could not save changes. Check access to your library folder.';
      }
    } catch (_) {
      if (mounted) {
        error = method == TitleMethod.local
            ? 'Check that Ollama is running and try again.'
            : 'Could not finish this request. Please try again.';
      }
    } finally {
      if (mounted) setState(() => activity = null);
    }
  }

  void save() {
    final old = m.ai;
    final previous = (m.method, m.automatic, m.prompt, m.autoPaused);
    Organizer? next;
    if (method == TitleMethod.api) {
      final token = key.text.trim().isNotEmpty
          ? key.text.trim()
          : old?.provider == provider
          ? old!.key
          : '';
      if (token.isEmpty ||
          !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(model.text.trim())) {
        throw const FormatException('Enter your provider key and a model ID.');
      }
      next = Organizer(provider, model.text.trim(), token);
    }
    m.ai = next;
    m.prompt = prefs;
    m.method = method;
    m.automatic = method == TitleMethod.local && automatic && ready;
    m.autoPaused = false;
    try {
      m.save();
    } catch (_) {
      m.method = previous.$1;
      m.automatic = previous.$2;
      m.prompt = previous.$3;
      m.autoPaused = previous.$4;
      m.ai = old;
      next?.close();
      rethrow;
    }
    old?.close();
    m.reviewError = null;
    if (m.status.startsWith('Local suggestions paused') ||
        m.status.startsWith('AI request failed')) {
      m.status = '';
    }
  }

  Future<void> accept(String value) async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    try {
      m.applyReply(widget.books, value);
    } on FormatException {
      throw const FormatException(
        'Include one valid entry per book. You can try again or choose another method.',
      );
    }
    Navigator.pop(context, true);
  }

  void submit() {
    if (setup) {
      run('Saving…', () async {
        save();
        Navigator.pop(context, true);
      });
      return;
    }
    run(
      switch (method) {
        TitleMethod.local => 'Checking titles on this PC…',
        TitleMethod.claude => 'Waiting for Claude Desktop…',
        TitleMethod.paste => 'Checking the reply…',
        _ => 'Requesting suggestions…',
      },
      () async {
        save();
        switch (method) {
          case TitleMethod.local:
            await accept(await local.suggest(prefs, names));
          case TitleMethod.chatgpt:
            await accept(await m.chat.suggest(prompt));
          case TitleMethod.paste:
            await accept(reply.text);
          case TitleMethod.api:
            await accept(await m.ai!.suggest(prompt));
          case TitleMethod.claude:
            final batch = await ClaudeBatch.open(prompt, names.length);
            if (!mounted) {
              batch.close();
              return;
            }
            setState(() => bridge = batch);
            try {
              await Clipboard.setData(ClipboardData(text: batch.instructions));
              final result = await batch.reply;
              if (!mounted) return;
              if (result == null) {
                throw const FormatException(
                  'The code expired. Make a new one to try again.',
                );
              }
              await accept(result);
            } finally {
              batch.close();
              bridge = null;
            }
        }
      },
    );
  }

  Future<void> open(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (mounted) {
      setState(
        () => error = 'Could not open this link. Check your default app.',
      );
    }
  }

  void login() => run('Finish signing in through your browser…', () async {
    signingIn = true;
    try {
      await m.chat.signIn(account: account);
    } finally {
      signingIn = false;
    }
    if (!mounted) return;
    account = m.chat.account;
    if (m.chat.showWelcome) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Welcome to ChatGPT in Mana Server'),
          content: const Text(
            'Eligible requests use your ChatGPT plan or available credits. Manage usage in your ChatGPT settings.',
          ),
          actions: [
            TextButton(onPressed: usage, child: const Text('Manage usage')),
            FilledButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Got it'),
            ),
          ],
        ),
      );
    }
  });

  void usage() => open(Uri.parse('https://chatgpt.com/settings/usage'));

  Widget chatgpt() {
    final chat = m.chat;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (chat.connected) ...[
          Text(
            'Using ChatGPT plan',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            '${chat.account} · Each request uses your plan allowance or available credits.',
          ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(onPressed: usage, child: const Text('Manage usage')),
              TextButton(
                onPressed: busy
                    ? null
                    : () => run('Disconnecting…', chat.disconnect),
                child: const Text('Disconnect'),
              ),
            ],
          ),
        ] else ...[
          const Text(
            'Sign in through your browser to use an eligible ChatGPT plan. Requests can use your plan allowance or available credits.',
          ),
          const SizedBox(height: 12),
          if (chat.accounts.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: account ?? 'new',
              items: [
                for (final label in chat.accounts)
                  DropdownMenuItem(value: label, child: Text(label)),
                const DropdownMenuItem(
                  value: 'new',
                  child: Text('Another account'),
                ),
              ],
              onChanged: busy
                  ? null
                  : (value) =>
                        setState(() => account = value == 'new' ? null : value),
            ),
            const SizedBox(height: 12),
          ],
          FilledButton(
            onPressed: busy ? null : login,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
            ),
            child: const Text('Continue with ChatGPT'),
          ),
        ],
        const SizedBox(height: 8),
        const Text(
          'Only the selected filenames and your instructions go to ChatGPT when you request titles. No automatic requests.',
          style: TextStyle(color: muted),
        ),
      ],
    );
  }

  Widget claude() {
    final extension = File(
      p.join(p.dirname(Platform.resolvedExecutable), 'ManaServer.mcpb'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Connect through Claude Desktop. Install the Mana Server extension once, then paste a temporary request into a new Claude chat.',
        ),
        if (!waiting) ...[
          if (extension.existsSync())
            TextButton.icon(
              onPressed: () => open(extension.uri),
              icon: const Icon(Icons.extension_outlined),
              label: const Text('Open Mana Server extension'),
            )
          else
            const Text(
              'Install ManaServer.mcpb from the Windows preview folder.',
            ),
          const Text(
            'Allow Claude to read the selected filenames and return suggestions. The code expires in 10 minutes or when you close this window.',
            style: TextStyle(color: muted),
          ),
        ] else ...[
          const SizedBox(height: 12),
          const Text(
            'Request copied. Paste it into Claude Desktop and approve the two Mana Server tools. Keep this window open.',
            style: TextStyle(color: teal, fontWeight: FontWeight.w600),
          ),
          TextButton(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: bridge!.instructions)),
            child: const Text('Copy again'),
          ),
        ],
        if (!waiting)
          const Text('Using Claude on the web? Choose Copy and paste.'),
      ],
    );
  }

  Widget copyPaste() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        'Use your usual chat app. Copy the prompt, send it in a new chat, then paste the full reply here.',
      ),
      if (!setup) ...[
        Wrap(
          spacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => run('Copying…', () async {
                      await Clipboard.setData(ClipboardData(text: prompt));
                      copied = true;
                    }),
              icon: Icon(copied ? Icons.check : Icons.copy),
              label: Text(copied ? 'Copied' : 'Copy prompt'),
            ),
            for (final (name, url) in [
              ('ChatGPT', 'https://chatgpt.com/'),
              ('Claude', 'https://claude.ai/new'),
            ])
              TextButton(
                onPressed: () => open(Uri.parse(url)),
                child: Text('Open $name'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: reply,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Paste reply'),
        ),
      ],
    ],
  );

  Widget api() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        'For developers with separate API billing. Keys stay in memory for this session.',
      ),
      const SizedBox(height: 10),
      DropdownButtonFormField<Provider>(
        isExpanded: true,
        initialValue: provider,
        items: [
          for (final value in Provider.values)
            DropdownMenuItem(value: value, child: Text(value.label)),
        ],
        onChanged: busy
            ? null
            : (v) {
                if (v != null) {
                  setState(() {
                    provider = v;
                    model.text = v.model;
                    key.clear();
                  });
                }
              },
      ),
      const SizedBox(height: 10),
      TextField(
        controller: model,
        decoration: const InputDecoration(labelText: 'Model ID'),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: key,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: m.ai?.provider == provider
              ? 'Replace key (optional)'
              : 'API key for this session',
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final canSubmit =
        !busy &&
        switch (method) {
          TitleMethod.local => ready,
          TitleMethod.chatgpt => setup || m.chat.connected,
          _ => true,
        };
    return AlertDialog(
      title: Text(setup ? 'Title settings' : 'Suggest titles'),
      scrollable: true,
      content: SizedBox(
        width: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              setup
                  ? 'Choose how Mana Server suggests titles. Every change waits for your approval in Review.'
                  : '${names.length} ${names.length == 1 ? "filename" : "filenames"} · You approve changes in Review. Book pages and folder paths stay private.',
            ),
            if (!setup)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Preview filenames'),
                children: [
                  for (final name in names)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(name, style: const TextStyle(color: muted)),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            DropdownButtonFormField<TitleMethod>(
              isExpanded: true,
              initialValue: method,
              decoration: const InputDecoration(
                labelText: 'Suggest titles with',
              ),
              items: [
                for (final v in TitleMethod.values)
                  if (v != TitleMethod.chatgpt || planPreview)
                    DropdownMenuItem(value: v, child: Text(v.label)),
              ],
              onChanged: busy
                  ? null
                  : (v) {
                      if (v == null || v == method) return;
                      setState(() {
                        method = v;
                        ready = false;
                        error = null;
                        copied = false;
                        key.clear();
                      });
                    },
            ),
            const SizedBox(height: 16),
            switch (method) {
              TitleMethod.local => LocalSetup(
                client: local,
                onReady: (v) {
                  if (mounted && ready != v) setState(() => ready = v);
                },
                automatic: automatic,
                onAutomatic: (v) => setState(() => automatic = v),
              ),
              TitleMethod.chatgpt => chatgpt(),
              TitleMethod.claude => claude(),
              TitleMethod.paste => copyPaste(),
              TitleMethod.api => api(),
            },
            if (!waiting)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Title instructions'),
                children: [
                  TextField(
                    controller: instructions,
                    enabled: !busy,
                    maxLines: 4,
                    onChanged: (_) {
                      if (copied) setState(() => copied = false);
                    },
                    decoration: const InputDecoration(hintText: defaultPrompt),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            instructions.text = defaultPrompt;
                            copied = false;
                          }),
                    child: const Text('Use default instructions'),
                  ),
                ],
              ),
            if (activity case final label?) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(label, style: const TextStyle(color: teal)),
            ],
            if (error case final message?)
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        if (limit)
          FilledButton(onPressed: usage, child: const Text('Manage usage'))
        else if (!waiting)
          FilledButton(
            onPressed: canSubmit ? submit : null,
            child: Text(
              setup
                  ? 'Save settings'
                  : switch (method) {
                      TitleMethod.local => 'Run on this PC',
                      TitleMethod.chatgpt => 'Send to ChatGPT',
                      TitleMethod.claude => 'Copy Claude request',
                      TitleMethod.paste => 'Review reply',
                      TitleMethod.api => 'Send to provider',
                    },
            ),
          ),
      ],
    );
  }
}
