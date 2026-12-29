import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:manaserver/server.dart';
import 'package:manaserver/admin.dart';
import 'package:manaserver/ollama.dart';
import 'package:manaserver/web.dart';

const _socket = '/tmp/manaserver-admin.sock';
final _address = InternetAddress(_socket, type: InternetAddressType.unix);

Future<void> _client(String command) async {
  final socket = await Socket.connect(
    _address,
    0,
    timeout: const Duration(seconds: 5),
  );
  try {
    socket.writeln(command);
    var seen = false;
    await for (final line
        in socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      seen = true;
      if (line.startsWith('COMPARE ')) {
        stdout.writeln(
          'Compare ${line.substring(8)} with the code on your reader.',
        );
        stdout.write(
          'Allow public books and shared reading progress? Type yes only for a match. ',
        );
        socket.writeln(
          stdin.readLineSync()?.trim() == 'yes' ? 'approve' : 'deny',
        );
      } else {
        if (line.startsWith('ERROR ')) exitCode = 1;
        stdout.writeln(line);
      }
    }
    if (!seen) exitCode = 1;
  } finally {
    socket.destroy();
  }
}

Future<void> main(List<String> args) async {
  try {
    final command = args.isEmpty ? 'serve' : args.join(' ');
    if (command != 'serve') {
      if (!const {
            'login',
            'lock',
            'pair',
            'pairing open',
            'pairing approval',
            'status',
            'health',
            'scan',
          }.contains(command) &&
          !RegExp(r'^forget [a-f0-9]{64}$').hasMatch(command)) {
        stderr.writeln(
          'Usage: /manaserver [serve | health | status | scan | login | lock | pair | pairing open | pairing approval | forget READER_ID]',
        );
        exitCode = 64;
        return;
      }
      await _client(command);
      return;
    }
    final seconds = int.parse(Platform.environment['SCAN_SECONDS'] ?? '900');
    if (seconds != 0 && (seconds < 30 || seconds > 86400)) {
      throw const FormatException('Use SCAN_SECONDS=0 or 30 through 86400.');
    }
    final ollama = Ollama(
      Platform.environment['OLLAMA_HOST'] ?? 'http://ollama:11434',
    );
    if (await ollama.modelCount() == null) {
      stderr.writeln(
        'Mana Server requires Ollama. Start both services with docker compose up -d --wait.',
      );
      exitCode = 1;
      return;
    }
    final host = await HeadlessShelf.start(
      library: Directory('/books'),
      privateLibrary: Directory('/private').existsSync()
          ? Directory('/private')
          : null,
      data: Directory('/data'),
      address: InternetAddress.anyIPv4,
      interval: Duration(seconds: seconds),
    );
    late final ServerSocket control;
    WebConsole? console;
    try {
      final cert = File('/run/manashelf/tls.crt'),
          key = File('/run/manashelf/tls.key');
      final tls = cert.existsSync() || key.existsSync()
          ? (SecurityContext()
              ..useCertificateChain(cert.path)
              ..usePrivateKey(key.path))
          : null;
      console = await WebConsole.start(
        host,
        ollamaModels: ollama.modelCount,
        assets: Directory('/web'),
        bind: InternetAddress.anyIPv4,
        advertise: Platform.environment['READER_IP'],
        readerPort: int.parse(Platform.environment['READER_PORT'] ?? '49736'),
        tls: tls,
      );
      control = await ServerSocket.bind(_address, 0);
    } catch (_) {
      await console?.close();
      await host.close();
      rethrow;
    }
    control.listen(
      (socket) => unawaited(serveAdmin(socket, host, web: console)),
    );
    stdout.writeln(
      'Mana Server listening on port ${host.port}. Web console on HTTPS port $webPort. ${host.summary}. ${host.openPairing ? "Open pairing enabled." : "Pairing closed."}',
    );
    final done = Completer<void>();
    final signals = [ProcessSignal.sigterm, ProcessSignal.sigint]
        .map(
          (s) => s.watch().listen((_) {
            if (!done.isCompleted) done.complete();
          }),
        )
        .toList();
    await done.future;
    for (final s in signals) {
      await s.cancel();
    }
    await control.close();
    await console.close();
    await host.close();
  } on FormatException {
    stderr.writeln(
      'Invalid Mana Server configuration or state. Check OLLAMA_HOST, SCAN_SECONDS and the data volume.',
    );
    exitCode = 1;
  } catch (_) {
    stderr.writeln(
      'Mana Server unavailable. Check the running container and access to /books, /data and /tmp.',
    );
    exitCode = 1;
  }
}
