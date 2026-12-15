import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'brand.dart';
import 'catalog.dart';

const uploadPage =
    '''<!doctype html><meta charset=utf-8><meta name="viewport" content="width=device-width, initial-scale=1"><title>Mana Reader</title>
<style>
body{background:#fffaf2;color:#30273c;font:16px/1.5 system-ui;max-width:520px;margin:8vh auto;padding:24px}
h1{font:bold 34px Georgia,serif}label{display:block;margin-top:24px;font-weight:600}
input,button{box-sizing:border-box;max-width:100%;display:block;padding:12px 18px;margin:8px 0;border-radius:14px;border:1px solid #d4cddd;background:white;font:inherit}
#pin{width:100%;letter-spacing:.2em;font-weight:bold;font-size:20px}
button{margin-top:24px;border:0;background:#5531ad;color:white;font-weight:600;cursor:pointer;border-radius:30px}
button:disabled{opacity:.6}p{overflow-wrap:anywhere}
</style>
<h1>Send to Mana Reader</h1>Enter the code shown in Mana Reader and choose your books. ZIP comics open just like CBZ files.
<label for=pin>Transfer code</label><input id=pin inputmode=numeric maxlength=8 autocomplete=off>
<label for=books>Books to send</label>
<input type=file multiple id=books accept=".pdf,.cbz,.zip,.epub,.txt,.rar,.cbr,.cb7,.7z,.tar,.cbt">
<button id=send>Send books</button><div id=results aria-live=polite></div>
<script>
const btn=document.querySelector('#send');
btn.onclick=async()=>{
if(!document.querySelector('#books').files.length || document.querySelector('#pin').value.trim().length!==8){document.querySelector('#results').textContent='Enter the eight-digit code and choose at least one book.';return;}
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
    scrollable: true,
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
    title: const Text('Wi-Fi transfer'),
    content: SizedBox(
      width: 420,
      child: FutureBuilder(
        future: address,
        builder: (_, s) => s.hasError
            ? const Text('Connect to a private Wi-Fi network and try again.')
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Connect both devices to the same Wi-Fi. On your computer, choose Send in ManaShelf or open this address in a browser.',
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xfff1ebfc),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Device address',
                          style: TextStyle(color: muted),
                        ),
                        SelectableText(
                          s.data ?? 'Starting…',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Transfer code',
                          style: TextStyle(color: muted),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            receiver.code,
                            style: const TextStyle(
                              fontSize: 27,
                              letterSpacing: 4,
                              fontWeight: FontWeight.bold,
                              color: plum,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 20),
                  const Text(
                    'Use trusted networks only. Transfers are unencrypted. Keep this window open until complete.',
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ),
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
