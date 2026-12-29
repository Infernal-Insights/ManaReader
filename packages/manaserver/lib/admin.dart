import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'server.dart';
import 'web.dart';

/// One local request per connection. This socket is never bound to a network interface.
Future<void> serveAdmin(
  Socket socket,
  HeadlessShelf host, {
  WebConsole? web,
}) async {
  final input = StreamIterator(
    socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter()),
  );
  Future<Pairing?>? invitation;
  try {
    if (!await input.moveNext().timeout(const Duration(seconds: 5))) return;
    final command = input.current;
    if (command == 'login' && web != null) {
      socket.writeln(
        'Web sign-in code (one use, 5 minutes)  ${web.issueCode()}',
      );
      final pin = web.certificatePin;
      socket.writeln(
        pin == null
            ? 'Use your configured HTTPS certificate.'
            : 'Web certificate SHA-256  $pin',
      );
    } else if (command == 'lock' && web != null) {
      web.lock();
      socket.writeln('All web sessions closed.');
    } else if (command == 'pairing open' || command == 'pairing approval') {
      host.setOpenPairing(command == 'pairing open');
      socket.writeln(
        host.openPairing
            ? 'Open pairing enabled. Local readers can join and sync public books without approval.'
            : 'New readers require approval. Existing pairings are unchanged.',
      );
    } else if (command == 'pair') {
      if (host.openPairing) {
        socket.writeln('Open pairing is on. Connect from Mana Reader.');
        return;
      }
      final invite = host.invite();
      invitation = invite;
      socket.writeln(
        'Waiting for Mana Reader. Enter this host’s LAN address on the tablet.',
      );
      await socket.flush();
      // Disconnecting the administrator cancels the outstanding invitation.
      final decision = input.moveNext();
      final reader = await Future.any([
        invite,
        decision.then<Pairing?>((_) => null),
      ]);
      if (reader == null) {
        socket.writeln('ERROR Pairing closed.');
        return;
      }
      socket.writeln('COMPARE ${reader.code}');
      await socket.flush();
      final accepted = await decision.timeout(
        const Duration(seconds: 90),
        onTimeout: () => false,
      );
      if (!accepted || input.current != 'approve' || !host.approve(reader)) {
        socket.writeln('ERROR Reader not paired.');
      } else {
        socket.writeln('Paired ${reader.id}');
      }
    } else if (command == 'status' ||
        command == 'health' ||
        command == 'scan') {
      if (command == 'scan') await host.scan();
      if (web != null && command != 'scan') {
        final models = await web.ollamaModels();
        if (models == null) {
          socket.writeln(
            'ERROR Ollama unavailable. Check docker compose ps ollama.',
          );
          if (command == 'health') return;
        } else if (command == 'status') {
          socket.writeln('Ollama connected. Local models: $models.');
        }
      }
      socket.writeln('Mana Server: ${host.summary}.');
      if (command == 'status') {
        socket.writeln(
          'Pairing: ${host.openPairing ? "Open" : "Approval required"}',
        );
        for (final id in host.peers) {
          socket.writeln(id);
        }
      }
    } else if (command.startsWith('forget ') &&
        host.forget(command.substring(7))) {
      socket.writeln('Reader removed.');
    } else {
      socket.writeln('ERROR Unknown command or reader.');
    }
  } catch (_) {
    try {
      socket.writeln(
        'ERROR Command failed. Check the mount or pairing window.',
      );
    } catch (_) {}
  } finally {
    if (invitation != null) host.cancel(invitation);
    try {
      await socket.flush();
    } catch (_) {}
    await input.cancel();
    socket.destroy();
  }
}
