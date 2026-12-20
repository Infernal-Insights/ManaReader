import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;

import 'book_translation.dart';
import 'local_librarian.dart';
import 'translation_memory.dart';
import 'translation_engine.dart';
import 'translation_text.dart';

/// Crop the rendered preview in memory. A white margin and large glyphs help
/// OCR on narrow columns. Neither the source file nor a temporary PNG is written.
Future<Uint8List> bubblePng(Uint8List page, Rect region) async {
  final codec = await ui.instantiateImageCodec(page);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final rect =
          Rect.fromLTRB(
            region.left * image.width,
            region.top * image.height,
            region.right * image.width,
            region.bottom * image.height,
          ).intersect(
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
          );
      if (rect.width < 6 || rect.height < 6) {
        throw const FormatException(
          'Select a larger area around the lettering.',
        );
      }
      // Enlarging already legible glyphs can split strokes into extra kana.
      // Only boost small lettering and keep large selections within OCR bounds.
      final boost = math
          .max(88 / rect.shortestSide, 280 / rect.longestSide)
          .clamp(1.0, 3.0);
      final scale = math.min(boost, 1800 / rect.longestSide);
      final w = (rect.width * scale).ceil() + 32,
          h = (rect.height * scale).ceil() + 32;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
      canvas.drawImageRect(
        image,
        rect,
        Rect.fromLTWH(16, 16, w - 32.0, h - 32.0),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      try {
        final result = await picture.toImage(w, h);
        try {
          final bytes = await result.toByteData(format: ui.ImageByteFormat.png);
          if (bytes == null || bytes.lengthInBytes > 12 << 20) {
            throw const FormatException('Choose a smaller area.');
          }
          return Uint8List.sublistView(bytes);
        } finally {
          result.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

class TranslationCanvas extends StatefulWidget {
  const TranslationCanvas({
    super.key,
    required this.bytes,
    required this.aspect,
    required this.selecting,
    required this.onRegion,
    required this.regions,
    required this.showEnglish,
  });
  final Uint8List bytes;
  final double aspect;
  final bool selecting, showEnglish;
  final ValueChanged<Rect> onRegion;
  final List<Map<String, dynamic>> regions;
  @override
  State<TranslationCanvas> createState() => _CanvasState();
}

class _CanvasState extends State<TranslationCanvas> {
  Offset? origin;
  Rect? rect;
  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      maxScale: 6,
      panEnabled: !widget.selecting,
      scaleEnabled: !widget.selecting,
      child: Center(
        child: AspectRatio(
          aspectRatio: widget.aspect,
          child: LayoutBuilder(
            builder: (c, b) {
              final size = b.biggest;
              Offset normalized(Offset point) => Offset(
                (point.dx / size.width).clamp(0, 1),
                (point.dy / size.height).clamp(0, 1),
              );
              Rect local(Rect r) => Rect.fromLTWH(
                r.left * size.width,
                r.top * size.height,
                r.width * size.width,
                r.height * size.height,
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(widget.bytes, fit: BoxFit.fill),
                  if (widget.showEnglish)
                    for (final row in widget.regions)
                      Positioned.fromRect(
                        rect: local(
                          Rect.fromLTWH(row['x'], row['y'], row['w'], row['h']),
                        ),
                        child: Tooltip(
                          message: row['english'],
                          child: ColoredBox(
                            color: Colors.white,
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: LayoutBuilder(
                                builder: (c, box) => FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: SizedBox(
                                    width: math.max(82.0, box.maxWidth),
                                    child: Text(
                                      row['english'],
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.black,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  if (widget.selecting && rect != null)
                    Positioned.fromRect(
                      rect: local(rect!),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.teal.withValues(alpha: .18),
                          border: Border.all(
                            color: Colors.tealAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  if (widget.selecting)
                    MouseRegion(
                      cursor: SystemMouseCursors.precise,
                      child: GestureDetector(
                        key: const ValueKey('bubbleRegion'),
                        behavior: HitTestBehavior.opaque,
                        dragStartBehavior: DragStartBehavior.down,
                        onPanStart: (d) {
                          origin = normalized(d.localPosition);
                        },
                        onPanUpdate: (d) {
                          if (origin != null) {
                            setState(
                              () => rect = Rect.fromPoints(
                                origin!,
                                normalized(d.localPosition),
                              ),
                            );
                          }
                        },
                        onPanCancel: () => setState(() {
                          rect = null;
                          origin = null;
                        }),
                        onPanEnd: (_) {
                          final selection = rect;
                          setState(() {
                            rect = null;
                            origin = null;
                          });
                          if (selection != null && !selection.isEmpty) {
                            widget.onRegion(selection);
                          }
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

typedef BubbleLines = ({String japanese, String english, bool remember});

class BubbleDialog extends StatefulWidget {
  const BubbleDialog({
    super.key,
    required this.image,
    required this.cpu,
    required this.allowed,
    required this.memory,
    this.automatic,
    required this.before,
    this.window = TranslationWindow.extended,
  });
  final Uint8List image;
  final bool cpu;
  final bool Function() allowed;
  final SeriesMemory memory;
  final TranslationHardware? automatic;
  final TranslationWindow window;
  final String before;
  @override
  State<BubbleDialog> createState() => _BubbleState();
}

class _BubbleState extends State<BubbleDialog> {
  final ja = TextEditingController(), en = TextEditingController();
  late final model = LocalLibrarian(
    automatic: widget.automatic,
    window: widget.window,
  );
  String quality = '';
  bool remember = false;
  bool busy = false;
  String message = '';
  JapaneseLayout layout = JapaneseLayout.vertical;
  @override
  void initState() {
    super.initState();
    scan(layout);
  }

  @override
  void dispose() {
    ja.dispose();
    en.dispose();
    model.close();
    super.dispose();
  }

  Future<void> run(String label, Future<void> Function() action) async {
    if (busy || !widget.allowed()) return;
    setState(() {
      busy = true;
      message = label;
    });
    try {
      await action();
      message = '';
    } on FormatException catch (e) {
      message = e.message;
    } catch (_) {
      message =
          'Could not finish this step. Check the Windows OCR helper and local Ollama service.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void scan(JapaneseLayout mode) {
    run('Reading this bubble…', () async {
      layout = mode;
      final text = normalizeJapanese(
        await recognizeJapanese(widget.image, layout: mode),
      );
      if (!mounted || !widget.allowed()) return;
      ja.text = text;
      remember = false;
      en.clear();
      quality = '';
    });
  }

  void translate() {
    run('Translating on this PC…', () async {
      final result = await translateScan(
        scan: MangaScan.plain(normalizeJapanese(ja.text)),
        memory: widget.memory,
        model: model,
        cpu: widget.cpu,
        previous: widget.before,
        allowed: () => mounted && widget.allowed(),
      );
      if (mounted && widget.allowed()) {
        en.text = result.text;
        quality = result.recalled > 0
            ? 'From series memory'
            : result.warnings.join(' ');
      }
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Translate a bubble'),
    content: SizedBox(
      width: 450,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 134,
              child: Image.memory(widget.image, fit: BoxFit.contain),
            ),
            const SizedBox(height: 14),
            SegmentedButton<JapaneseLayout>(
              segments: const [
                ButtonSegment(
                  value: JapaneseLayout.vertical,
                  label: Text('Vertical'),
                ),
                ButtonSegment(
                  value: JapaneseLayout.horizontal,
                  label: Text('Horizontal'),
                ),
              ],
              selected: {layout},
              onSelectionChanged: busy ? null : (s) => scan(s.single),
            ),
            const SizedBox(height: 12),
            if (busy) const LinearProgressIndicator(),
            if (message.isNotEmpty) Text(message),
            if (quality.isNotEmpty) Text(quality),
            const SizedBox(height: 12),
            TextField(
              controller: ja,
              readOnly: busy,
              minLines: 2,
              maxLines: 5,
              maxLength: 1800,
              onChanged: (_) => setState(() {
                remember = false;
                quality = '';
              }),
              decoration: const InputDecoration(
                labelText: 'Check the Japanese',
                border: OutlineInputBorder(),
              ),
            ),
            OutlinedButton.icon(
              onPressed: busy || ja.text.trim().isEmpty ? null : translate,
              icon: const Icon(Icons.translate),
              label: const Text('Translate to English'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: en,
              readOnly: busy,
              minLines: 2,
              maxLines: 5,
              maxLength: 2000,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'English',
                border: OutlineInputBorder(),
              ),
            ),
            if (ja.text.trim().isNotEmpty && en.text.trim().isNotEmpty)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: remember,
                title: const Text('Remember this line when I save the page'),
                onChanged: busy
                    ? null
                    : (v) => setState(() => remember = v == true),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy || en.text.trim().isEmpty || !widget.allowed()
            ? null
            : () => Navigator.pop(context, (
                japanese: ja.text.trim(),
                english: en.text.trim(),
                remember: remember && ja.text.trim().isNotEmpty,
              )),
        child: const Text('Add to draft'),
      ),
    ],
  );
}
