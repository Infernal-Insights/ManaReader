import 'package:flutter/material.dart';

class FormatHelp extends StatelessWidget {
  const FormatHelp({super.key});

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (c) => AlertDialog(
        title: const Text('Supported files'),
        scrollable: true,
        content: const SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Comics and scans',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                'CBZ, ZIP, CBR, RAR, CB7, 7Z, CBT, TAR, PDF and DjVu (DJVU or DJV).',
              ),
              SizedBox(height: 16),
              Text('Ebooks', style: TextStyle(fontWeight: FontWeight.bold)),
              Text(
                'EPUB, TXT, FB2, MOBI, AZW, AZW3, Mobipocket or PalmDOC PRC, and text UMD.',
              ),
              SizedBox(height: 16),
              Text(
                'Documents and saved pages',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                'DOCX, ODT, RTF, Markdown (MD or MARKDOWN), HTML, HTM, MHT, MHTML and CHM.',
              ),
              SizedBox(height: 16),
              Text(
                'Use DRM-free files. Documents open in a simplified reading layout. Web pages use embedded content only.',
              ),
              SizedBox(height: 12),
              Text(
                'DjVu, Kindle, PRC, FB2, CHM and office documents support up to 64 MiB. Saved web archives and UMD support 32 MiB. HTML, Markdown and TXT support 16 MiB.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Done'),
          ),
        ],
      ),
    ),
    child: const Text('Supported files'),
  );
}
