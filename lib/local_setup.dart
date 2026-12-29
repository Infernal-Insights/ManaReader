import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'brand.dart';
import 'local_librarian.dart';

/// The enclosing preferences dialog owns the client and saves the user's choices.
class LocalSetup extends StatefulWidget {
  const LocalSetup({
    super.key,
    required this.client,
    required this.onReady,
    required this.automatic,
    required this.onAutomatic,
  });

  final LocalLibrarian client;
  final ValueChanged<bool> onReady;
  final bool automatic;
  final ValueChanged<bool> onAutomatic;

  @override
  State<LocalSetup> createState() => _LocalSetupState();
}

enum _Status {
  checking,
  starting,
  offline,
  missing,
  downloading,
  failed,
  ready,
}

class _LocalSetupState extends State<LocalSetup> {
  _Status status = _Status.checking;
  double? progress;
  String? error;

  @override
  void initState() {
    super.initState();
    check();
  }

  @override
  void didUpdateWidget(LocalSetup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      status = _Status.checking;
      error = null;
      check();
    }
  }

  void finish(_Status result, [String? message]) {
    setState(() {
      status = result;
      error = message;
    });
    widget.onReady(result == _Status.ready);
  }

  Future<void> check({bool starting = false}) async {
    final client = widget.client;
    // Give the desktop app a few seconds to initialize after an explicit start.
    for (var attempt = 0; mounted && client == widget.client; attempt++) {
      try {
        final ready = await client.installed();
        if (mounted && client == widget.client) {
          finish(ready ? _Status.ready : _Status.missing);
        }
        return;
      } on FormatException {
        if (mounted && client == widget.client) {
          finish(
            _Status.failed,
            'Mana Server couldn’t verify the local Qwen model. Check your Ollama installation.',
          );
        }
        return;
      } catch (_) {
        if (!mounted || client != widget.client) return;
        if (!starting || attempt >= 9) {
          finish(_Status.offline);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
  }

  // Launch only the standard Windows desktop app. Avoid PATH lookup or shell
  // commands, and leave custom installations for the user to start manually.
  String? get desktop {
    final root = Platform.environment['LOCALAPPDATA'];
    if (!Platform.isWindows || root == null || !p.windows.isAbsolute(root)) {
      return null;
    }
    final path = p.windows.join(root, 'Programs', 'Ollama', 'ollama app.exe');
    return FileSystemEntity.typeSync(path, followLinks: false) ==
            FileSystemEntityType.file
        ? path
        : null;
  }

  Future<void> open(String? path) async {
    if (path == null) {
      try {
        if (await launchUrl(
          Uri.parse('https://ollama.com/download/windows'),
          mode: LaunchMode.externalApplication,
        )) {
          return;
        }
      } catch (_) {
        // The link below also works when Windows has no default browser.
      }
      if (mounted) {
        setState(
          () => error = 'Visit ollama.com/download/windows to get Ollama.',
        );
      }
      return;
    }
    setState(() {
      status = _Status.starting;
      error = null;
    });
    try {
      await Process.start(
        path,
        const [],
        workingDirectory: p.dirname(path),
        runInShell: false,
        mode: ProcessStartMode.detached,
      );
    } on ProcessException {
      if (mounted) {
        finish(
          _Status.offline,
          'Open Ollama from the Start menu, then check again.',
        );
      }
      return;
    }
    if (mounted) await check(starting: true);
  }

  Future<void> download() async {
    final client = widget.client;
    setState(() {
      status = _Status.downloading;
      error = null;
      progress = null;
    });
    try {
      await client.install(
        onProgress: (value) {
          if (mounted && widget.client == client) {
            setState(() => progress = value);
          }
        },
      );
      if (mounted && widget.client == client) finish(_Status.ready);
    } catch (_) {
      if (mounted && widget.client == client) {
        finish(
          _Status.failed,
          'Download interrupted. Check Ollama, your internet connection and free space, then try again.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = status == _Status.ready;
    final offline = status == _Status.offline;
    final missing = status == _Status.missing;
    final downloading = status == _Status.downloading;
    final path = offline ? desktop : null;
    final title = switch (status) {
      _Status.checking => 'Checking Ollama…',
      _Status.starting => 'Starting Ollama…',
      _Status.offline => 'Open Ollama on this PC',
      _Status.missing => 'Qwen 3 0.6B',
      _Status.downloading =>
        progress == null
            ? 'Downloading Qwen 3 0.6B…'
            : 'Downloading Qwen 3 0.6B · ${(progress! * 100).floor()}%',
      _Status.ready => 'Qwen 3 0.6B is ready',
      _Status.failed => 'Local model unavailable',
    };
    final detail =
        error ??
        switch (status) {
          _Status.offline =>
            path != null
                ? 'Start Ollama to check for the local model.'
                : 'Install or open Ollama for Windows, then check again. Allow 4 GB for Ollama and 523 MB for the model.',
          _Status.missing =>
            'Download this 523 MB model once to suggest titles offline.',
          _Status.ready =>
            'Ollama processes filenames on this PC and unloads the model after each batch.',
          _ => null,
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            color: ice,
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                ready
                    ? Icons.check_circle_outline_rounded
                    : Icons.computer_rounded,
                color: teal,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: ink,
                        ),
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        detail,
                        style: const TextStyle(color: muted, height: 1.4),
                      ),
                    ],
                    if (downloading) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: progress,
                        color: teal,
                        backgroundColor: rule,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (ready)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Suggest titles on each scan'),
            subtitle: const Text(
              'Check every unchecked title while Mana Server is open. You can pause a check and review changes as they appear.',
            ),
            value: widget.automatic,
            onChanged: widget.onAutomatic,
          )
        else if (offline || missing || status == _Status.failed)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (offline)
                  OutlinedButton(
                    onPressed: () => open(path),
                    child: Text(path == null ? 'Get Ollama' : 'Start Ollama'),
                  ),
                if (missing)
                  OutlinedButton.icon(
                    onPressed: download,
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Download model'),
                  ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      status = _Status.checking;
                      error = null;
                    });
                    check();
                  },
                  child: const Text('Check again'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
