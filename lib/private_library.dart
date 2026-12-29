import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'brand.dart';
import 'private_access.dart';
import 'storage.dart';

Future<bool> requestPrivateAccess(
  BuildContext context,
  PrivateAccess access, {
  bool change = false,
  int? moving,
  String? sources,
}) async {
  final setup = !change && !access.configured;
  final allowed = await showDialog<bool>(
    context: context,
    useRootNavigator: false,
    builder: (c) => _PinDialog(
      access: access,
      setup: setup,
      change: change,
      moving: moving,
      sources: sources,
      cancel: () => Navigator.pop(c, false),
      success: () => Navigator.pop(c, true),
    ),
  );
  return allowed == true;
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({
    required this.access,
    required this.cancel,
    required this.success,
    this.setup = false,
    this.change = false,
    this.moving,
    this.sources,
  });
  final PrivateAccess access;
  final VoidCallback cancel, success;
  final bool setup, change;
  final int? moving;
  final String? sources;
  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> with WidgetsBindingObserver {
  final pin = TextEditingController(),
      confirm = TextEditingController(),
      old = TextEditingController();
  bool busy = false;
  String? error;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    generation++;
    pin.clear();
    confirm.clear();
    old.clear();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final controller in [pin, confirm, old]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    if (!PrivateAccess.valid(pin.text) ||
        (widget.change && !PrivateAccess.valid(old.text))) {
      setState(() => error = 'Enter a PIN with 6 to 12 digits.');
      return;
    }
    if ((widget.setup || widget.change) && pin.text != confirm.text) {
      setState(() => error = 'The PINs don’t match. Try again.');
      return;
    }
    final attempt = generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.setup) {
        await widget.access.create(pin.text);
      } else if (widget.change) {
        await widget.access.change(old.text, pin.text);
      } else if (!await widget.access.check(pin.text)) {
        throw const WrongPin();
      }
      if (!mounted) return;
      if (attempt != generation) {
        widget.cancel();
        return;
      }
      widget.success();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = switch (e) {
          PinDelay(:final seconds) =>
            'Too many attempts. Try again in $seconds seconds.',
          WrongPin() => 'Incorrect PIN. Try again.',
          _ =>
            'Couldn’t access the private library. Check storage and try again.',
        };
        old.clear();
        if (!widget.change) pin.clear();
      });
    }
  }

  Widget field(
    TextEditingController controller,
    String label, {
    bool last = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      controller: controller,
      enabled: !busy,
      obscureText: true,
      enableSuggestions: false,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      enableInteractiveSelection: false,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(12),
      ],
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => submit() : null,
      decoration: InputDecoration(labelText: label),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final moving = widget.moving;
    final creating = widget.setup || widget.change;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        icon: const Icon(Icons.lock_outline_rounded, color: teal, size: 32),
        title: Text(
          widget.setup
              ? 'Set up private library'
              : widget.change
              ? 'Change private PIN'
              : widget.sources != null
              ? 'Mark as private'
              : moving != null
              ? 'Move to private library'
              : 'Private library',
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.sources case final text?) Text(text),
              if (moving != null)
                Text(
                  'Hide $moving ${moving == 1 ? "book" : "books"} from your main library, search and Continue reading.',
                ),
              if (widget.setup) ...[
                if (moving != null || widget.sources != null)
                  const SizedBox(height: 10),
                const Text(
                  'Choose a 6–12 digit PIN. Keep it safe. There’s no PIN recovery.',
                ),
              ] else if (!widget.change &&
                  moving == null &&
                  widget.sources == null)
                const Text('Enter your PIN to open your private books.'),
              if (widget.setup || moving != null) ...[
                const SizedBox(height: 10),
                Text(
                  widget.sources == null
                      ? 'This PIN hides books in Mana Reader on this device. Files stay unencrypted. Other apps can still see your originals.'
                      : 'Mana Server and Mana Reader share this PC’s PIN. Original files and paths remain unencrypted.',
                  style: const TextStyle(color: muted, fontSize: 13),
                ),
              ],
              if (widget.change) field(old, 'Current PIN'),
              field(pin, creating ? 'New PIN' : 'PIN', last: !creating),
              if (creating) field(confirm, 'Confirm PIN', last: true),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : widget.cancel,
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: busy ? null : submit,
            child: Text(
              widget.change
                  ? 'Change PIN'
                  : widget.sources != null
                  ? (widget.setup ? 'Set PIN and mark private' : 'Mark private')
                  : moving != null
                  ? (widget.setup ? 'Set PIN and move' : 'Move')
                  : widget.setup
                  ? 'Create library'
                  : 'Unlock',
            ),
          ),
        ],
      ),
    );
  }
}

// A separate navigator keeps the reader, popups, import dialogs and transient
// messages behind the same privacy screen. The picker can finish while locked.
class PrivateSession extends StatefulWidget {
  const PrivateSession({
    super.key,
    required this.access,
    required this.builder,
  });
  final PrivateAccess access;
  final Widget Function(VoidCallback close) builder;
  @override
  State<PrivateSession> createState() => _PrivateSessionState();
}

class _PrivateSessionState extends State<PrivateSession>
    with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  bool locked = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    locked =
        WidgetsBinding.instance.lifecycleState != null &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !locked) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => locked = true);
    }
  }

  void close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Offstage(
        offstage: locked,
        child: ExcludeFocus(
          excluding: locked,
          child: TickerMode(
            enabled: !locked,
            child: NavigatorPopHandler<Object?>(
              enabled: !locked,
              onPopWithResult: (_) {
                if (!locked) navigator.currentState?.maybePop();
              },
              child: HeroControllerScope.none(
                child: ScaffoldMessenger(
                  child: Navigator(
                    key: navigator,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => widget.builder(close),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (locked)
        ColoredBox(
          color: night,
          child: SafeArea(
            child: _PinDialog(
              access: widget.access,
              cancel: close,
              success: () => setState(() => locked = false),
            ),
          ),
        ),
    ],
  );
}

Future<void> protectPrivateWindow(bool enable) async {
  if (!Platform.isAndroid) return;
  try {
    await folderChannel.invokeMethod<void>('privateWindow', enable);
  } on MissingPluginException {
    // No platform window in widget tests.
  } on PlatformException {
    // The PIN and privacy screen remain active on unsupported devices.
  }
}

class PrivateWelcome extends StatelessWidget {
  const PrivateWelcome({super.key, required this.add, required this.receive});
  final VoidCallback add, receive;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircleAvatar(
              radius: 34,
              backgroundColor: ice,
              child: Icon(Icons.lock_outline_rounded, color: teal, size: 34),
            ),
            const SizedBox(height: 18),
            Text(
              'Your private library',
              style: headline.copyWith(fontSize: 26),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            const Text(
              'Add books here to keep them off your main shelf. To move books you already have, use Select in the main library and tap the lock.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: add,
              icon: const Icon(Icons.add),
              label: const Text('Add books'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: receive,
              icon: const Icon(Icons.wifi_rounded),
              label: const Text('Receive over Wi-Fi'),
            ),
          ],
        ),
      ),
    ),
  );
}
