import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'brand.dart';
import 'catalog.dart';
import 'categories.dart';
import 'formats.dart' show bookExtensions;
import 'services.dart' show storeBuild;
import 'storage.dart' show freeBytes;
import 'device_budget.dart';
import 'private_access.dart';
import 'secure_transfer.dart';
import 'reading_sync.dart';
import 'package:path/path.dart' as p;

const _catalogLimit = 6000;

// A single optional ASCII header keeps the original request body compatible
// with browser uploads and older Reader versions.
bool _validCatalogLink(String link) =>
    RegExp(
      r'^https://(?:anilist\.co|myanimelist\.net)/manga/\d+$',
    ).hasMatch(link) ||
    (!storeBuild &&
        RegExp(
          r'^https://mangadex\.org/title/[a-zA-Z0-9-]{1,64}$',
        ).hasMatch(link));

String? encodeTransferCatalog(CatalogMatch? match) {
  if (match == null || !_validCatalogLink(match.link)) return null;
  final encoded = base64Url.encode(
    utf8.encode(
      jsonEncode({
        'link': match.link,
        'genres': normalizeCategories(match.genres),
      }),
    ),
  );
  return encoded.length <= _catalogLimit ? encoded : null;
}

CatalogMatch? decodeTransferCatalog(String? raw) {
  if (raw == null || raw.length > _catalogLimit) return null;
  try {
    final value = jsonDecode(utf8.decode(base64Url.decode(raw)));
    if (value case {
      'link': String link,
      'genres': List genres,
    } when _validCatalogLink(link)) {
      return (link: link, genres: normalizeCategories(genres));
    }
  } on FormatException {
    // An unreadable optional header must not prevent a valid book import.
  }
  return null;
}

final uploadPage =
    r'''<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="theme-color" content="#04192f">
  <title>Send books over Wi-Fi — Mana Reader</title>
  <style>
    * { box-sizing: border-box; }
    body {
      margin: 0;
      color: #0c263c;
      background: #f6fafb;
      font: 16px/1.55 "DM Sans", "Segoe UI", system-ui, sans-serif;
    }
    main { width: min(92%, 34rem); margin: clamp(1rem, 8vh, 6rem) auto; }
    header {
      background: #04192f;
      color: white;
      border-radius: 24px 24px 0 0;
      padding: clamp(1.25rem, 5vw, 2rem);
    }
    h1 {
      margin: 0;
      font: 600 clamp(2rem, 7.5vw, 2.6rem)/1.1 Fraunces, Georgia, serif;
      letter-spacing: -.04em;
    }
    em { color: #79f1d4; display: inline-block; }
    header p { color: #e2edf6; margin: .8rem 0 0; }
    form {
      background: white;
      padding: clamp(1.25rem, 5vw, 2rem);
      border: 1px solid #cfdfdf;
      border-top: none;
      border-radius: 0 0 24px 24px;
    }
    label, input, button { display: block; font: inherit; font-weight: 650; }
    input, button { width: 100%; padding: .75rem 1rem; border-radius: 12px; }
    input {
      margin: .4rem 0 1.25rem;
      border: 1px solid #879ca5;
      color: inherit;
      background: #f6fafb;
    }
    #pin { letter-spacing: .18em; font-size: 1.25rem; }
    #books { padding: .55rem; font-weight: 400; }
    #books::file-selector-button {
      margin-right: .7rem;
      border: 0;
      border-radius: 8px;
      background: #e9f6f5;
      color: #006d62;
      padding: .55rem .7rem;
      font: inherit;
      font-weight: 650;
      cursor: pointer;
    }
    button {
      border: 0;
      border-radius: 2rem;
      background: #006d62;
      color: white;
      cursor: pointer;
    }
    button:hover { background: #0c263c; }
    button:disabled { opacity: .65; cursor: progress; }
    :focus-visible { outline: 3px solid #006d62; outline-offset: 3px; }
    #results p { overflow-wrap: anywhere; margin: 1rem 0 0; }
  </style>
</head>
<body>
  <main>
    <header>
      <h1>Send to <em>Mana Reader</em></h1>
      <p>Enter the eight-digit code from <strong>Receive over Wi-Fi</strong> in Mana Reader. Keep that screen open until your books arrive.</p>
    </header>
    <form>
      <label for="pin">Transfer code</label>
      <input id="pin" inputmode="numeric" maxlength="8" autocomplete="off">
      <label for="books">Books to send</label>
      <input type="file" multiple id="books" accept="__BOOK_TYPES__">
      <button id="send" type="submit">Send books</button>
      <p id="summary" role="status"></p>
      <div id="results" aria-live="polite"></div>
    </form>
  </main>
  <script>
    const button = document.querySelector('#send');
    const books = document.querySelector('#books');
    const code = document.querySelector('#pin');
    const summary = document.querySelector('#summary');
    const results = document.querySelector('#results');
    const delivered = new Map();
    books.onchange = () => {
      delivered.clear();
      summary.textContent = results.textContent = '';
      button.textContent = 'Send books';
    };
    document.querySelector('form').onsubmit = async event => {
      event.preventDefault();
      if (button.disabled) return;
      const files = Array.from(books.files);
      const pin = code.value.trim();
      if (!files.length || !/^[0-9]{8}$/.test(pin)) {
        summary.textContent = 'Enter the eight-digit code and choose at least one book.';
        return;
      }
      button.disabled = books.disabled = code.disabled = true;
      button.textContent = 'Sending…';
      summary.textContent = results.textContent = '';
      let failed = 0;
      for (const [index, file] of files.entries()) {
        const line = document.createElement('p');
        results.append(line);
        if (delivered.has(index)) {
          line.textContent = file.name + ' — ' + delivered.get(index);
          continue;
        }
        line.textContent = file.name + ' — Sending…';
        try {
          const check = await fetch('/', {
            method: 'POST', redirect: 'error',
            headers: { 'X-Code': pin, 'X-Mana-Size': String(file.size) }
          });
          if (check.status !== 204) {
            line.textContent = file.name + ' — ' + (check.ok ? 'Unrecognized response' : await check.text());
            if (check.status === 403 || check.ok || check.headers.get('X-Mana-Error') === 'busy') break;
            failed++;
            continue;
          }
          const response = await fetch('/', {
            method: 'POST', redirect: 'error',
            headers: { 'X-Code': pin, 'X-File': encodeURIComponent(file.name) },
            body: file
          });
          const message = (await response.text()).trim();
          if (response.status === 200 && (message.startsWith('Added ') || message === 'Already in library')) {
            delivered.set(index, message);
          } else if (response.ok) {
            line.textContent = file.name + ' — Couldn’t confirm delivery';
            break;
          } else if (response.status !== 403) {
            failed++;
          }
          line.textContent = file.name + ' — ' + message;
          if (response.status === 403 || response.headers.get('X-Mana-Error') === 'busy') break;
        } catch {
          line.textContent = file.name + ' — Connection lost';
          break;
        }
      }
      const duplicates = [...delivered.values()].filter(m => m === 'Already in library').length;
      const remaining = files.length - delivered.size;
      summary.textContent = [
        (delivered.size - duplicates) + ' sent',
        duplicates && duplicates + ' already in library',
        failed && failed + ' failed',
        remaining > failed && (remaining - failed) + ' still to send'
      ].filter(Boolean).join(' · ');
      button.disabled = books.disabled = code.disabled = false;
      button.textContent = remaining ? 'Retry unsent' : 'Send books';
      if (!remaining) {
        code.value = books.value = '';
        delivered.clear();
      }
    };
  </script>
</body>
</html>'''
        .replaceFirst('__BOOK_TYPES__', bookExtensions.join(','));

const readerPort = 49737;

class Receiver {
  Receiver(
    this.shelf,
    this.notify, {
    this.availableBytes = freeBytes,
    this.secure = false,
    this.securePort = readerPort,
  });
  final bool secure;
  final int securePort;
  String? verification;
  bool allowProgress = false;
  final _delivered = <String, Book>{};
  final Shelf shelf;
  Shelf? _privateDestination;
  final void Function(String) notify;
  final Future<int?> Function(Directory) availableBytes;
  final code = Random.secure().nextInt(100000000).toString().padLeft(8, '0');
  HttpServer? server;
  bool busy = false, closed = false;
  int attempts = 0;
  bool get locked => attempts >= 10;
  int added = 0, duplicates = 0, failed = 0;
  double? progress;
  Future<String> start([InternetAddress? address]) async {
    final ip =
        address ??
        (await NetworkInterface.list(type: InternetAddressType.IPv4))
            .expand((n) => n.addresses)
            .firstWhere(
              (a) => a.address.startsWith(
                RegExp(r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)'),
              ),
            );
    final identity = secure ? await TransferIdentity.create() : null;
    if (closed) return '';
    if (identity != null) {
      verification = verificationNumber(identity.fingerprint);
    }
    final s = server = identity == null
        ? await HttpServer.bind(ip, 0)
        : await HttpServer.bindSecure(ip, securePort, identity.context);
    if (closed) {
      await s.close(force: true);
      return '';
    }
    s.listen(handle);
    return '${secure ? "https" : "http"}://${ip.address}:${s.port}';
  }

  Future<bool> _hasSpace(int size) async {
    try {
      final available = await availableBytes(shelf.root);
      return available == null ||
          available >= size + DeviceBudget.current.reserve;
    } on Exception {
      // Some devices can't report free space. A write failure still aborts
      // the staged import and removes its partial file.
      return true;
    }
  }

  void _reject(HttpResponse response, String reason) {
    failed++;
    final message = switch (reason) {
      'size' => 'Choose a nonempty book with a known size.',
      'storage' => 'Check storage on the receiving device.',
      'incomplete' => 'Transfer interrupted. Send this book again.',
      _ => 'Import failed. Check the file and available storage.',
    };
    response.statusCode = reason == 'storage' ? 507 : HttpStatus.badRequest;
    response.headers.set('X-Mana-Error', reason);
    response.write(message);
    notify(
      reason == 'storage'
          ? (DeviceBudget.potato
                ? 'Not enough space. Potato Phone mode leaves 128 MiB free.'
                : 'Not enough free space. Free up storage and try again.')
          : message,
    );
  }

  Stream<List<int>> _receive(HttpRequest request, String name) async* {
    final total = request.contentLength;
    var received = 0;
    final timer = Stopwatch()..start();
    await for (final chunk in request.timeout(const Duration(seconds: 60))) {
      received += chunk.length;
      if (received > total) throw const HttpException('Invalid book size');
      yield chunk;
      if (timer.elapsedMilliseconds >= 250) {
        timer.reset();
        progress = received / total;
        notify('Receiving $name · ${(progress! * 100).floor()}%');
      }
    }
    if (received != total) throw const HttpException('Incomplete upload');
    progress = null;
    notify('Importing $name…');
  }

  Future<void> handle(HttpRequest r) async {
    final out = r.response;
    out.headers.set('Cache-Control', 'no-store');
    out.headers.set('X-Frame-Options', 'DENY');
    out.headers.contentType = ContentType.text;
    try {
      if (r.method == 'GET') {
        out.headers.set('X-Mana-Receiver', '1');
        out.headers.set('X-Mana-Preflight', '1');
        if (secure || r.connectionInfo?.remoteAddress.isLoopback == true) {
          out.headers.set('X-Mana-Private-Transfers', '1');
        }
        out.headers.contentType = ContentType.html;
        out.write(uploadPage);
      } else if (r.method != 'POST' ||
          locked ||
          r.headers.value('x-code') != code) {
        if (r.method == 'POST' && !locked) {
          attempts++;
          if (locked) notify('Too many incorrect codes. Start a new transfer.');
        }
        out.statusCode = 403;
        out.headers.set('X-Mana-Error', locked ? 'lockout' : 'code');
        out.write(locked ? 'Restart transfer on tablet' : 'Check your code');
      } else if (busy) {
        out.statusCode = 400;
        out.headers.set('X-Mana-Error', 'busy');
        out.write('Receiver busy. Try again.');
      } else {
        busy = true;
        String result;
        try {
          if (r.uri.path == '/progress') {
            final id = r.headers.value('X-Mana-Content');
            final book = _delivered[id];
            await receiveReading(
              r,
              secure &&
                      allowProgress &&
                      !shelf.isPrivate &&
                      book != null &&
                      shelf.books.contains(book)
                  ? book
                  : null,
            );
            return;
          }
          final privateHeader = r.headers.value('X-Mana-Private');
          final private = privateHeader == '1';
          if (((private || shelf.isPrivate) &&
                  !secure &&
                  r.connectionInfo?.remoteAddress.isLoopback != true) ||
              private != (r.uri.path == '/private') ||
              (privateHeader != null && !private)) {
            out.statusCode = HttpStatus.badRequest;
            out.headers.set('X-Mana-Error', 'private');
            out.write('Private destination not confirmed.');
            return;
          }
          if (private &&
              !shelf.isPrivate &&
              !PrivateAccess(shelf.root).readyForDelivery) {
            out.statusCode = HttpStatus.conflict;
            out.headers.set('X-Mana-Error', 'private-setup');
            out.write('Set up the private library on the receiving device.');
            notify(
              'Set up Private library in Library settings, then start a new transfer.',
            );
            return;
          }
          final destination = private && !shelf.isPrivate
              ? (_privateDestination ??= shelf.loadPrivateLibrary())
              : shelf;
          if (private) out.headers.set('X-Mana-Private', '1');
          // New senders can check a large upload without sending its body.
          // Check the actual length again for all clients, including legacy
          // senders that post the book directly.
          final check = r.headers.value('X-Mana-Size');
          final size = check == null
              ? r.contentLength
              : int.tryParse(check, radix: 10) ?? 0;
          if (size <= 0 || (check != null && r.contentLength != 0)) {
            _reject(out, 'size');
            return;
          }
          final digest = r.headers.value('X-Mana-Content');
          if (secure &&
              check != null &&
              digest != null &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
            final existing = destination.books
                .where((b) => !b.linked && p.basename(b.dir.path) == digest)
                .firstOrNull;
            if (existing != null &&
                (await File(existing.path).stat()).size == size) {
              out.headers.set('X-Mana-Present', digest);
              if (allowProgress && !private && !shelf.isPrivate) {
                _delivered[digest] = existing;
              }
              duplicates++;
              notify('Already in library');
              out.statusCode = HttpStatus.noContent;
              return;
            }
          }
          if (!await _hasSpace(size)) {
            _reject(out, 'storage');
            return;
          }
          if (check != null) {
            out.statusCode = HttpStatus.noContent;
            return;
          }
          final name = Uri.decodeComponent(r.headers.value('x-file')!);
          final title = Uri.decodeComponent(
            r.headers.value('x-series') ?? '',
          ).trim();
          final issue = Uri.decodeComponent(
            r.headers.value('x-issue') ?? '',
          ).trim();
          if (title.length > 1024 ||
              issue.length > 512 ||
              RegExp(r'[\x00-\x1f]').hasMatch(title + issue)) {
            throw const FormatException('Invalid labels');
          }
          final metadata = r.headers['x-mana-catalog'];
          final match = decodeTransferCatalog(metadata?.singleOrNull);
          progress = 0;
          // An unmarked retry can still be an exact duplicate of a private
          // book. Wait for the content check before displaying a public title.
          final display = private
              ? 'private book'
              : !shelf.isPrivate && PrivateAccess(shelf.root).configured
              ? 'book'
              : name;
          notify('Receiving $display');
          final b = await destination.add(
            name,
            _receive(r, display),
            override: title.isEmpty ? null : (series: title, issue: issue),
            match: match,
            privatizeDuplicate: private,
          );
          if (metadata != null) {
            out.headers.set(
              'X-Mana-Catalog-Status',
              b == null
                  ? 'duplicate'
                  : match == null
                  ? 'skipped'
                  : 'saved',
            );
          }
          if (b == null) {
            duplicates++;
            result = 'Already in library';
          } else {
            added++;
            if (secure && allowProgress && !private && !shelf.isPrivate) {
              _delivered[p.basename(b.dir.path)] = b;
            }
            result = private ? 'Added private book' : 'Added ${b.title}';
          }
        } catch (e) {
          final full = Platform.isWindows ? const {39, 112} : const {28};
          _reject(out, switch (e) {
            FileSystemException(:final osError)
                when full.contains(osError?.errorCode) =>
              'storage',
            HttpException() ||
            SocketException() ||
            TimeoutException() => 'incomplete',
            _ => 'import',
          });
          return;
        } finally {
          progress = null;
          busy = false;
        }
        notify(result);
        out.write(result);
      }
    } catch (_) {
      out.statusCode = 400;
      out.write('Import failed');
    } finally {
      try {
        await out.close();
      } on IOException {
        // An interrupted upload may already have closed the connection.
      }
    }
  }

  void stop() {
    closed = true;
    server?.close(force: true);
  }
}

Future<void> receiveBooks(BuildContext context, Shelf shelf) =>
    showDialog<void>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (_) => Transfer(shelf),
    );

class Transfer extends StatefulWidget {
  const Transfer(this.shelf, {super.key, this.connect});
  final Shelf shelf;
  final Future<String> Function(Receiver)? connect;
  @override
  State<Transfer> createState() => _TransferState();
}

class _TransferState extends State<Transfer> {
  String message = '';
  late Receiver receiver;
  String? address;
  bool offline = false, portBusy = false;
  bool browser = false;

  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    late final Receiver session;
    session = Receiver(widget.shelf, (m) {
      if (mounted && !session.closed) {
        setState(() => message = m);
      }
    }, secure: !browser && widget.connect == null);
    receiver = session;
    try {
      final url = await (widget.connect?.call(session) ?? session.start());
      if (mounted && !session.closed) setState(() => address = url);
    } catch (error) {
      if (mounted && !session.closed) {
        setState(() {
          offline = true;
          portBusy =
              error is SocketException &&
              const {48, 98, 10048}.contains(error.osError?.errorCode);
        });
      }
    }
  }

  void restart() {
    if (receiver.busy) return;
    receiver.stop();
    setState(() {
      address = null;
      message = '';
      offline = false;
    });
    start();
  }

  @override
  void dispose() {
    receiver.stop();
    super.dispose();
  }

  Widget details(String url) => Container(
    width: double.infinity,
    decoration: BoxDecoration(
      color: night,
      borderRadius: BorderRadius.circular(16),
    ),
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          receiver.secure ? 'Device IP address' : 'Device address',
          style: const TextStyle(color: rule),
        ),
        SelectableText(
          receiver.secure && Uri.parse(url).port == readerPort
              ? Uri.parse(url).host
              : url,
          style: const TextStyle(
            color: paper,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (receiver.secure)
          Text(
            'HTTPS · Port $readerPort is filled in by Mana Server. For older versions, enter $url',
            style: const TextStyle(color: rule),
          ),
        const Divider(height: 28, color: ocean),
        const Text('Transfer code', style: TextStyle(color: rule)),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            receiver.code,
            style: const TextStyle(
              fontSize: 27,
              letterSpacing: 4,
              fontWeight: FontWeight.bold,
              color: mint,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final results = receiver.added + receiver.duplicates + receiver.failed > 0;
    final locked = receiver.locked;
    final busy = receiver.busy;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: const Text('Receive over Wi-Fi'),
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (offline && portBusy)
                const Text(
                  'The transfer port is busy. Close any other transfer and try again.',
                )
              else if (offline)
                const Text(
                  'Connect this device to your home Wi-Fi and allow local network access, then try again.',
                )
              else if (locked)
                const Text(
                  'Too many incorrect codes. Start a new transfer and use the new address and code on your PC.',
                )
              else if (address == null)
                const LinearProgressIndicator()
              else ...[
                Text(
                  receiver.secure
                      ? '1   In Mana Server, select books, choose Send to device and use a one-time transfer. Private books go to your private library.'
                      : '1   Open this address in your PC browser to send regular books.',
                ),
                const SizedBox(height: 10),
                const Text(
                  '2   Enter these details on your PC. Keep this screen open until the last book arrives.',
                ),
                const SizedBox(height: 14),
                details(address!),
                if (receiver.verification != null) ...[
                  const SizedBox(height: 10),
                  const Text(
                    'Check that Mana Server shows the same number before sending.',
                  ),
                  SelectableText(
                    receiver.verification!,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
                if (receiver.secure && !widget.shelf.isPrivate)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Sync reading progress'),
                    subtitle: const Text(
                      'Sync main-library positions, ratings and favorites. Combine bookmarks, genres and categories. Saved PC translations replace those on this device.',
                    ),
                    value: receiver.allowProgress,
                    onChanged: busy
                        ? null
                        : (v) => setState(
                            () => receiver.allowProgress = v == true,
                          ),
                  ),
                const SizedBox(height: 14),
                if (busy) ...[
                  LinearProgressIndicator(value: receiver.progress),
                  const SizedBox(height: 10),
                ],
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message.isEmpty ? 'Waiting for books…' : message,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  receiver.secure
                      ? 'Encrypted transfer over your local Wi-Fi.'
                      : 'Use the same trusted Wi-Fi. Transfers are unencrypted.',
                  style: const TextStyle(fontSize: 13, color: muted),
                ),
                if (!widget.shelf.isPrivate &&
                    widget.connect == null &&
                    !results)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () {
                            browser = !browser;
                            restart();
                          },
                    child: Text(
                      browser
                          ? 'Switch to encrypted transfer'
                          : 'Use browser or older Mana Server (unencrypted)',
                    ),
                  ),
              ],
              if (results) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    [
                      '${receiver.added} added',
                      '${receiver.duplicates} already in library',
                      if (receiver.failed > 0) '${receiver.failed} failed',
                    ].join(' · '),
                    style: const TextStyle(
                      color: teal,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy
                ? null
                : () {
                    if (!receiver.busy) Navigator.pop(context);
                  },
            child: Text(
              results
                  ? 'Done'
                  : offline || locked
                  ? 'Close'
                  : 'Stop transfer',
            ),
          ),
          if (offline || locked)
            FilledButton(
              onPressed: busy ? null : restart,
              child: Text(locked ? 'Start new transfer' : 'Try again'),
            ),
        ],
      ),
    );
  }
}
