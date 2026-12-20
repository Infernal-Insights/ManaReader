import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'tablet_optimization_dialog.dart' show bookSizeLabel;
import 'transfer.dart';
import 'secure_transfer.dart';
import 'reading_sync.dart';
import 'package:path/path.dart' as p;

/// A verified tablet copy supplies the bytes. Its original supplies the
/// selection identity and approved metadata for every attempt.
typedef _Item = ({
  DesktopFile file,
  String stamp,
  Labels? labels,
  CatalogMatch? match,
  bool private,
});

enum _Reader { legacy, preflight, private }

Uri? transferTarget(String value) {
  final parsed = RegExp(
    r'^(?:(https?)://)?((?:\d{1,3}\.){3}\d{1,3})(?::(\d{1,5}))?/?$',
    caseSensitive: false,
  ).firstMatch(value.trim());
  if (parsed == null) return null;
  final scheme = parsed[1]?.toLowerCase() ?? 'https';
  final ip = InternetAddress.tryParse(parsed[2]!);
  if (ip == null ||
      ip.type != InternetAddressType.IPv4 ||
      !RegExp(
        r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|127\.)',
      ).hasMatch(ip.address)) {
    return null;
  }
  // Legacy browser receivers must be explicitly addressed and never receive private books.
  if (scheme == 'http' && parsed[3] == null) return null;
  final port = parsed[3] == null ? readerPort : int.parse(parsed[3]!);
  if (port < 1 || port > 65535) return null;
  return Uri(scheme: scheme, host: ip.address, port: port);
}

// Check for a mistyped address without disclosing the code or book details.
// This identifies the upload interface, not the owner of the device.
Future<_Reader?> _findReader(Uri target, HttpClient client) async {
  Future<_Reader?> check() async {
    client.findProxy = (_) => 'DIRECT';
    final request = await client.getUrl(target);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) return null;
    if (response.headers['X-Mana-Receiver']?.singleOrNull == '1') {
      if (response.headers['X-Mana-Private-Transfers']?.singleOrNull == '1') {
        return _Reader.private;
      }
      return response.headers['X-Mana-Preflight']?.singleOrNull == '1'
          ? _Reader.preflight
          : _Reader.legacy;
    }

    // Earlier receivers serve the upload controls with unquoted attributes.
    final bytes = <int>[];
    await for (final part in response) {
      if (bytes.length + part.length > 16384) return null;
      bytes.addAll(part);
    }
    final page = utf8.decode(bytes).replaceAll('"', '');
    return (page.contains('<title>Mana Reader</title>') ||
                page.contains(
                  '<title>Send books over Wi-Fi — Mana Reader</title>',
                )) &&
            page.contains('id=pin') &&
            page.contains('type=file') &&
            page.contains('id=books') &&
            page.contains('X-Code') &&
            page.contains('X-File')
        ? _Reader.legacy
        : null;
  }

  try {
    return await check().timeout(const Duration(seconds: 5));
  } on Exception {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<Set<String>> sendToDevice(
  BuildContext context,
  Manager manager,
  List<DesktopFile> books, {
  DesktopFile? original,
  Shelf? library,
  HttpClient Function()? transport,
}) async {
  assert(original == null || books.length == 1);
  final completed = <String>{};
  final items = books.map((file) {
    final stamp = original?.stamp ?? file.stamp;
    return (
      file: file,
      stamp: stamp,
      labels: manager.approved[stamp],
      match: manager.matches[stamp],
      private:
          manager.isPrivatePath((original ?? file).path) ||
          manager.isPrivatePath(file.path),
    );
  }).toList();
  await showDialog<void>(
    context: context,
    useRootNavigator: false,
    barrierDismissible: false,
    builder: (_) =>
        _SendDialog(items, completed, original != null, transport, library),
  );
  return completed;
}

class _SendDialog extends StatefulWidget {
  const _SendDialog(
    this.items,
    this.completed,
    this.copy,
    this.transport,
    this.library,
  );
  final Shelf? library;
  final List<_Item> items;
  final Set<String> completed;
  final bool copy;
  final HttpClient Function()? transport;

  @override
  State<_SendDialog> createState() => _SendDialogState();
}

class _SendDialogState extends State<_SendDialog> {
  final form = GlobalKey<FormState>();
  final address = TextEditingController(), code = TextEditingController();
  final failures = <String, String>{};
  final duplicates = <String>{};
  final skippedMetadata = <String>{};
  final unsynced = <String>{};
  bool exchange = false;
  bool sending = false, stopping = false, attempted = false;
  String progress = '', problem = '';
  double? fraction;
  String byteProgress = '';
  late final bytes = widget.items.fold(0, (sum, i) => sum + i.file.size);

  int get remaining => widget.items.length - widget.completed.length;
  int get sent => widget.completed.length - duplicates.length;

  @override
  void dispose() {
    address.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (sending || !form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final dest = transferTarget(address.text)!;
    final pin = code.text.trim();
    final batch = widget.items
        .where((i) => !widget.completed.contains(i.stamp))
        .toList();
    setState(() {
      sending = attempted = true;
      stopping = false;
      progress = 'Checking for Mana Reader…';
      fraction = null;
      byteProgress = '';
      problem = '';
    });
    TransferPeer? peer;
    if (dest.scheme == 'https') {
      try {
        peer = await TransferPeer.inspect(dest);
      } catch (_) {
        if (mounted) {
          setState(() {
            sending = false;
            problem =
                'Couldn’t start an encrypted connection. Check the address in Receive over Wi-Fi.';
          });
        }
        return;
      }
      if (!mounted) return;
      final number = verificationNumber(peer.fingerprint);
      final matches = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (c) => AlertDialog(
          title: const Text('Check your tablet'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Only continue if the tablet shows this verification number.',
              ),
              const SizedBox(height: 16),
              SelectableText(
                number,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Numbers match'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (matches != true) {
        setState(() {
          sending = false;
          attempted = false;
          problem =
              'Connection cancelled. Check the address before trying again.';
        });
        return;
      }
    } else if (batch.any((b) => b.private) &&
        InternetAddress.tryParse(dest.host)?.isLoopback != true) {
      setState(() {
        sending = false;
        problem =
            'Private books need an encrypted connection. Use the HTTPS address in the updated Mana Reader.';
      });
      return;
    }
    HttpClient client() =>
        peer?.client() ?? widget.transport?.call() ?? HttpClient();
    final reader = await _findReader(dest, client());
    if (!mounted) return;
    if (reader == null) {
      setState(() {
        sending = false;
        problem =
            'Couldn’t find Mana Reader at this address. Check the Wi-Fi network and the address shown in Receive over Wi-Fi.';
      });
      return;
    }
    for (final (index, item) in batch.indexed) {
      if (!mounted || stopping) break;
      final f = item.file;
      setState(() {
        failures.remove(item.stamp);
        progress = '${index + 1} of ${batch.length} · ${f.filename}';
        byteProgress = '';
        fraction = 0;
      });
      try {
        if (item.private && reader != _Reader.private) {
          throw const FormatException(
            'Update Mana Reader on the tablet to receive private books. Nothing private was sent.',
          );
        }
        final file = File(f.path);
        final info = await file.stat();
        if (info.type != FileSystemEntityType.file ||
            info.size != f.size ||
            info.modified.millisecondsSinceEpoch != f.modified) {
          throw FormatException(
            widget.copy
                ? 'This tablet copy changed or moved. Export a new copy.'
                : 'File changed or moved. Scan the folder again.',
          );
        }
        if (!mounted) return;
        String? digest;
        final result = await sendBook(
          dest,
          pin,
          file,
          f.filename,
          item.labels,
          match: item.match,
          transport: client(),
          preflight: reader != _Reader.legacy,
          private: item.private,
          onDigest: (value) => digest = value,
          onProgress: (sent, total) {
            if (!mounted) return;
            setState(() {
              fraction = sent == total ? null : sent / total;
              byteProgress = sent == total
                  ? 'Waiting for Mana Reader to confirm the import…'
                  : '${bookSizeLabel(sent)} of ${bookSizeLabel(total)}';
            });
          },
        );
        if (result.startsWith('Already')) {
          duplicates.add(item.stamp);
        } else if (item.match != null &&
            result.endsWith(' · Catalog details skipped')) {
          skippedMetadata.add(item.stamp);
        }
        widget.completed.add(item.stamp);
        if (exchange && !item.private && widget.library != null) {
          final id = digest;
          final book = widget.library!.books
              .where(
                (b) => b.linked
                    ? p.equals(b.path, file.path)
                    : p.basename(b.dir.path) == id,
              )
              .firstOrNull;
          if (peer == null || id == null || book == null || !mounted) {
            unsynced.add(item.stamp);
            continue;
          }
          try {
            await book.prepare();
            final saved = await syncReading(
              peer,
              pin,
              id,
              book,
              (pc, tablet) async =>
                  mounted ? chooseReading(context, book, pc, tablet) : null,
            );
            if (!saved) unsynced.add(item.stamp);
          } catch (_) {
            unsynced.add(item.stamp);
          }
        }
      } on FormatException catch (e) {
        if (!mounted) return;
        if (item.private && e.message.toLowerCase().contains('private')) {
          // An incompatible or unconfigured receiver affects the whole
          // batch. Show one actionable message instead of retrying each file.
          problem = e.message;
          break;
        }
        if (e.message.contains('code')) {
          code.clear();
          problem = e.message.startsWith('Restart')
              ? 'Tap Start new transfer in Mana Reader. Enter the new address and code.'
              : 'That code didn’t match. Enter the eight digits on the receiving device.';
          break;
        }
        if (e.message.startsWith('Receiver busy')) {
          problem =
              'Mana Reader is receiving another book. Retry when it finishes.';
          break;
        }
        failures[item.stamp] = e.message;
      } on FileSystemException {
        failures[item.stamp] = 'Check access to this file on the PC.';
      } on HttpException {
        problem =
            'Couldn’t confirm delivery. Check the device address and retry unsent books.';
        break;
      } catch (_) {
        problem =
            'Can’t reach Mana Reader. Check the Wi-Fi network and address. Keep Receive over Wi-Fi open.';
        break;
      }
    }
    if (!mounted) return;
    if (remaining == 0) code.clear();
    setState(() => sending = false);
  }

  Future<void> review() => showDialog<void>(
    context: context,
    useRootNavigator: false,
    builder: (context) => AlertDialog(
      insetPadding: const EdgeInsets.all(16),
      title: const Text('Books in this transfer'),
      content: SizedBox(
        width: 470,
        height: 380,
        child: ListView.separated(
          itemCount: widget.items.length,
          separatorBuilder: (_, _) => const Divider(),
          itemBuilder: (_, index) {
            final item = widget.items[index];
            final f = item.file;
            final labels = item.labels ?? f.guess;
            final match = item.match;
            final problem = failures[item.stamp];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayTitle(labels.series, labels.issue),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '${item.private ? "Private library · " : ""}${f.filename} · ${bookSizeLabel(f.size)}',
                    style: const TextStyle(color: muted),
                  ),
                  if (match != null)
                    Text(
                      encodeTransferCatalog(match) == null ||
                              skippedMetadata.contains(item.stamp)
                          ? 'Catalog details unavailable'
                          : [
                              Uri.parse(match.link).host,
                              ...match.genres,
                            ].join(' · '),
                    ),
                  if (problem != null)
                    Text(
                      problem,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    )
                  else if (attempted)
                    Text(
                      duplicates.contains(item.stamp)
                          ? 'Already in library'
                          : widget.completed.contains(item.stamp)
                          ? 'Sent'
                          : 'Waiting to send',
                      style: const TextStyle(color: teal),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Back'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final count = widget.items.length;
    final hasNext = remaining > 0;
    final pending = remaining - failures.length;
    final finished = attempted && !hasNext;
    final summary = [
      '$sent sent',
      if (duplicates.isNotEmpty) '${duplicates.length} already in library',
      if (failures.isNotEmpty) '${failures.length} failed',
      if (pending > 0) '$pending still to send',
    ].join(' · ');
    final error = TextStyle(color: Theme.of(context).colorScheme.error);
    return PopScope(
      canPop: !sending,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Text(
          !attempted || sending
              ? 'Send $count ${count == 1 ? "book" : "books"} over Wi-Fi'
              : !finished
              ? 'Transfer incomplete'
              : sent == 0
              ? 'Already in library'
              : skippedMetadata.isNotEmpty || duplicates.isNotEmpty
              ? 'Transfer results'
              : 'Transfer complete',
          style: headline.copyWith(fontSize: 22),
        ),
        content: SizedBox(
          width: 450,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sending) ...[
                LinearProgressIndicator(value: fraction),
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(progress)),
                if (byteProgress.isNotEmpty) Text(byteProgress),
                if (stopping) const Text('Stopping after this book…'),
              ] else ...[
                if (widget.items.any((b) => b.private))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      '${widget.items.where((b) => b.private).length} going to the tablet’s private library. Set up its PIN once, then use Receive over Wi-Fi from the main library.',
                      style: const TextStyle(
                        color: teal,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (attempted) ...[
                  if (unsynced.isNotEmpty)
                    Text(
                      'Progress skipped for ${unsynced.length}. Check that both devices have sync enabled and the same book in their main libraries.',
                    ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      summary,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Material(
                  color: ice,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    title: Text(
                      widget.copy
                          ? 'Tablet copy · ${bookSizeLabel(bytes)}'
                          : 'Review selection · ${bookSizeLabel(bytes)}',
                    ),
                    subtitle: Text(
                      count == 1
                          ? widget.items.single.file.filename
                          : 'View all $count books',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: review,
                  ),
                ),
                const SizedBox(height: 12),
                if (attempted) ...[
                  if (skippedMetadata.isNotEmpty)
                    Text(
                      'Catalog details were skipped for ${skippedMetadata.length} ${skippedMetadata.length == 1 ? "book" : "books"}. Check the Reader version.',
                    ),
                  if (problem.isNotEmpty) Text(problem, style: error),
                  if (failures.isNotEmpty) ...[
                    Text(failures.values.first, style: error),
                    if (count > 1)
                      TextButton(
                        onPressed: review,
                        child: const Text('Review transfer results'),
                      ),
                  ],
                  if (hasNext && widget.copy)
                    const Text(
                      'Your exported copy is saved on this PC. Retry sends that same copy.',
                    ),
                  if (finished)
                    const Text(
                      'Choose Done on the receiving device to see your books.',
                    ),
                ],
                if (hasNext) ...[
                  if (!attempted) ...[
                    const Text(
                      '1   On the tablet, open Library settings → Wi-Fi sync → Receive a one-time transfer. Keep that screen open.',
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '2   Enter just the tablet IP and transfer code.',
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (widget.library != null &&
                      !widget.copy &&
                      widget.items.any((f) => !f.private))
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: exchange,
                      title: const Text('Sync reading progress'),
                      subtitle: const Text(
                        'Enable on both devices for main-library books. Sync ratings and favorites, combine bookmarks, genres and categories, and copy saved PC translations.',
                      ),
                      onChanged: (v) => setState(() => exchange = v == true),
                    ),
                  Form(
                    key: form,
                    child: Column(
                      children: [
                        TextFormField(
                          controller: address,
                          onChanged: (s) => setState(() {}),
                          inputFormatters: [
                            FilteringTextInputFormatter.deny(
                              RegExp(r'^\s*https://', caseSensitive: false),
                            ),
                          ],
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                            labelText: 'Device IP address',
                            prefixText:
                                address.text.trim().toLowerCase().startsWith(
                                  'http://',
                                )
                                ? null
                                : 'https://',
                            floatingLabelBehavior: FloatingLabelBehavior.always,
                            hintText: '192.168.1.10',
                            helperText:
                                'Port $readerPort is automatic. You can also paste an older address with a port.',
                            helperMaxLines: 3,
                            errorMaxLines: 3,
                          ),
                          validator: (v) => transferTarget(v!) == null
                              ? 'Enter the local IP shown in Mana Reader.'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: code,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: const InputDecoration(
                            labelText: 'Transfer code',
                            hintText: '8 digits',
                            errorMaxLines: 2,
                          ),
                          validator: (v) => RegExp(r'^\d{8}$').hasMatch(v!)
                              ? null
                              : 'Enter the eight-digit transfer code.',
                          onFieldSubmitted: (_) => send(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Use HTTPS and compare the numbers on both devices. Legacy HTTP transfers are unencrypted.',
                    style: TextStyle(color: muted, fontSize: 13),
                  ),
                ],
              ],
            ],
          ),
        ),
        actions: [
          if (sending)
            TextButton(
              onPressed: stopping
                  ? null
                  : () => setState(() => stopping = true),
              child: const Text('Stop after this book'),
            )
          else ...[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                finished
                    ? 'Done'
                    : attempted || !hasNext
                    ? 'Close'
                    : 'Cancel',
              ),
            ),
            if (hasNext)
              FilledButton(
                onPressed: send,
                child: Text(attempted ? 'Retry unsent' : 'Send'),
              ),
          ],
        ],
      ),
    );
  }
}
