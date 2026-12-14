import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'catalog.dart';

const uploadPage =
    '''<!doctype html><meta charset=utf-8><title>Mana Reader</title>
<style>body{background:#faf6ee;color:#322640;font:18px system-ui;max-width:540px;margin:12vh auto;padding:24px}h1{font: bold 42px Georgia}input,button{display:block;padding:15px;margin:18px 0;border-radius:14px;border:1px solid #bbb;font:inherit}button{background:#5c396d;color:white;cursor:pointer}p{overflow-wrap:anywhere}</style>
<h1>Send to Mana Reader</h1>Enter the code on your tablet and choose comics, PDFs, EPUBs or text files.
<input id=pin placeholder="Transfer code" autocomplete=off>
<input type=file multiple id=books accept=".pdf,.cbz,.zip,.epub,.txt,.rar,.cbr,.cb7,.7z,.tar,.cbt">
<button id=send>Send books</button><div id=results></div>
<script>
const btn=document.querySelector('#send');
btn.onclick=async()=>{
btn.disabled=true;
for(const file of document.querySelector('#books').files){
const line=document.createElement('p');
document.querySelector('#results').append(line);
line.textContent=file.name+' — Sending…';
try{
const res=await fetch('/',{method:'POST',headers:{'X-Code':document.querySelector('#pin').value.trim(),'X-File':encodeURIComponent(file.name)},body:file});
line.textContent=file.name+' — '+await res.text();
if(res.status===403)break;
}catch(e){line.textContent=file.name+' — Connection lost';break;}
}
btn.disabled=false;
}</script>''';

class Receiver {
  Receiver(this.shelf, this.notify);
  final Shelf shelf;
  final void Function(String) notify;
  final code = Random.secure().nextInt(100000000).toString().padLeft(8, '0');
  HttpServer? server;
  bool busy = false, closed = false;
  int attempts = 0;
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
    final s = server = await HttpServer.bind(ip, 0);
    if (closed) {
      await s.close(force: true);
      return '';
    }
    s.listen(handle);
    return 'http://${ip.address}:${s.port}';
  }

  Future<void> handle(HttpRequest r) async {
    final out = r.response;
    out.headers.set('Cache-Control', 'no-store');
    out.headers.set('X-Frame-Options', 'DENY');
    out.headers.contentType = ContentType.text;
    try {
      if (r.method == 'GET') {
        out.headers.contentType = ContentType.html;
        out.write(uploadPage);
      } else if (r.method != 'POST' ||
          attempts >= 10 ||
          r.headers.value('x-code') != code) {
        if (r.method == 'POST') {
          attempts++;
        }
        out.statusCode = 403;
        out.write(
          attempts >= 10 ? 'Restart transfer on tablet' : 'Check your code',
        );
      } else if (busy || r.contentLength <= 0 || r.contentLength > 1073741824) {
        out.statusCode = 400;
        out.write('Busy or invalid size (1 GB limit)');
      } else {
        busy = true;
        try {
          final name = Uri.decodeComponent(r.headers.value('x-file')!);
          final title = Uri.decodeComponent(
            r.headers.value('x-series') ?? '',
          ).trim();
          final issue = Uri.decodeComponent(
            r.headers.value('x-issue') ?? '',
          ).trim();
          if (title.length > 300 ||
              issue.length > 100 ||
              RegExp(r'[\x00-\x1f]').hasMatch(title + issue)) {
            throw const FormatException('Invalid labels');
          }
          notify('Receiving $name');
          final b = await shelf.add(
            name,
            r.timeout(const Duration(seconds: 60)),
            override: title.isEmpty ? null : (series: title, issue: issue),
          );
          final msg = b == null ? 'Already in library' : 'Added ${b.title}';
          notify(msg);
          out.write(msg);
        } finally {
          busy = false;
        }
      }
    } catch (_) {
      out.statusCode = 400;
      out.write('Import failed');
      notify('Import failed');
    } finally {
      await out.close();
    }
  }

  void stop() {
    closed = true;
    server?.close(force: true);
  }
}

class Transfer extends StatefulWidget {
  const Transfer(this.shelf, {super.key});
  final Shelf shelf;
  @override
  State<Transfer> createState() => _TransferState();
}

class _TransferState extends State<Transfer> {
  String message = 'Waiting for files';
  late final receiver = Receiver(widget.shelf, (m) {
    if (mounted) {
      setState(() => message = m);
    }
  });
  late final address = receiver.start();
  @override
  void dispose() {
    receiver.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Wi-Fi transfer'),
    content: FutureBuilder(
      future: address,
      builder: (_, s) => s.hasError
          ? const Text('Connect to a private Wi-Fi network and try again.')
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'In Mana Reader for Windows, select books in ManaShelf and choose Send. Enter this address and code there, or open the address in a browser.',
                ),
                SelectableText(
                  s.data ?? 'Starting…',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 20),
                Text(
                  'Transfer code   ${receiver.code}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 20),
                const Text(
                  'Use trusted networks only. Transfers are unencrypted. Keep this window open until complete.',
                  style: TextStyle(fontSize: 13),
                ),
              ],
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Stop transfer'),
      ),
    ],
  );
}
