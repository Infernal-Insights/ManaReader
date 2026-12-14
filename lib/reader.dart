import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'brand.dart';
import 'catalog.dart';

const _panel = Color(0xf51b1724);
const _accent = Color(0xffd0bcff);
final _readingTheme = ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: plum,
    brightness: Brightness.dark,
    primary: _accent,
  ),
  visualDensity: VisualDensity.standard,
);

class Reader extends StatefulWidget {
  const Reader(this.book, {super.key});
  final Book book;
  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> {
  Book get book => widget.book;
  late final controller = PageController(initialPage: book.index);
  bool bars = true, zoom = false;
  double? preview;
  Offset? start;
  int fingers = 0;
  @override
  void initState() {
    super.initState();
    remember(book.index);
  }

  void remember(int i) {
    book.data['index'] = i;
    book.data['opened'] = DateTime.now().millisecondsSinceEpoch;
    book.save();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void turn(int delta) {
    final target = book.index + (book.rtl ? -delta : delta);
    if (target >= 0 && target < book.count) {
      controller.animateToPage(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    } else {
      setState(() => bars = true);
    }
  }

  // Keep the controls open when navigating with the toolbar. Only decode the
  // page the reader lands on, even when dragging through a very long book.
  void jump(int page) {
    controller.jumpToPage(page);
    setState(() {
      preview = null;
      bars = true;
    });
  }

  void changeDirection() {
    setState(() {
      book.data['rtl'] = !book.rtl;
      book.save();
    });
  }

  void finish() {
    book.data['done'] = true;
    book.save();
    Navigator.pop(context, true);
  }

  Future<void> cover() async {
    try {
      await book.setCover(book.index);
      await FileImage(book.cover).evict();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Cover updated')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Could not set cover')));
      }
    }
  }

  Widget toolbar(bool wide) {
    final direction = book.rtl ? 'Right to left' : 'Left to right';
    return ColoredBox(
      color: _panel,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 16 : 6, vertical: 6),
        child: Row(
          children: [
            const BackButton(),
            const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: book.title,
                child: Text(
                  book.title,
                  style: headline.copyWith(
                    fontSize: wide ? 19 : 17,
                    color: cream,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Set this page as cover',
              onPressed: cover,
              icon: const Icon(Icons.photo_outlined),
            ),
            Tooltip(
              message: book.rtl
                  ? 'Switch to left-to-right reading'
                  : 'Switch to right-to-left reading',
              child: TextButton.icon(
                onPressed: changeDirection,
                style: TextButton.styleFrom(
                  backgroundColor: const Color(0xff393047),
                  foregroundColor: peach,
                ),
                icon: Icon(
                  book.rtl
                      ? Icons.arrow_back_rounded
                      : Icons.arrow_forward_rounded,
                  size: 18,
                ),
                label: Text(
                  wide
                      ? direction
                      : book.rtl
                      ? 'RTL'
                      : 'LTR',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget progress(bool wide) {
    final last = book.count - 1;
    final page = (preview?.round() ?? book.index) + 1;
    final counter =
        '${page.toString().padLeft(book.count.toString().length, '\u2007')} / ${book.count}';
    return ColoredBox(
      color: _panel,
      child: Padding(
        padding: EdgeInsets.fromLTRB(wide ? 24 : 14, 6, wide ? 16 : 8, 6),
        child: Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .3,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  wide ? 'Page $counter' : counter,
                  semanticsLabel: 'Page $page of ${book.count}',
                  style: const TextStyle(
                    color: cream,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [ui.FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
            if (last == 0)
              const Spacer()
            else
              Expanded(
                child: Directionality(
                  textDirection: book.rtl
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  child: Row(
                    children: [
                      if (wide)
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: book.index > 0
                              ? () => jump(book.index - 1)
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                      Expanded(
                        child: Slider(
                          activeColor: _accent,
                          inactiveColor: const Color(0xff544e60),
                          value: preview ?? book.index.toDouble(),
                          max: last.toDouble(),
                          semanticFormatterCallback: (v) =>
                              'Page ${v.round() + 1} of ${book.count}',
                          onChanged: (v) => setState(() => preview = v),
                          onChangeEnd: (v) => jump(v.round()),
                        ),
                      ),
                      if (wide)
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: book.index < last
                              ? () => jump(book.index + 1)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                    ],
                  ),
                ),
              ),
            if (book.index == last)
              FilledButton(onPressed: finish, child: const Text('Finish')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide =
        MediaQuery.sizeOf(context).width >= 560 &&
        MediaQuery.textScalerOf(context).scale(16) <= 22;
    return Theme(
      data: _readingTheme,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  onTapUp: (d) {
                    final fraction =
                        d.localPosition.dx / MediaQuery.sizeOf(context).width;
                    if (!zoom && (fraction < .25 || fraction > .75)) {
                      turn(fraction < .25 ? -1 : 1);
                    } else {
                      setState(() => bars = !bars);
                    }
                  },
                  child: Listener(
                    onPointerDown: (e) {
                      start = ++fingers == 1 && !zoom ? e.position : null;
                    },
                    onPointerCancel: (_) {
                      fingers--;
                      start = null;
                    },
                    onPointerUp: (e) {
                      fingers--;
                      if (start == null || zoom) {
                        return;
                      }
                      final delta = e.position - start!;
                      start = null;
                      if (delta.dx.abs() > 48 &&
                          delta.dx.abs() > delta.dy.abs()) {
                        turn(delta.dx < 0 ? 1 : -1);
                      }
                    },
                    child: PageView.builder(
                      controller: controller,
                      reverse: book.rtl,
                      itemCount: book.count,
                      physics: const NeverScrollableScrollPhysics(),
                      onPageChanged: (i) => setState(() {
                        zoom = false;
                        remember(i);
                        bars = i == book.count - 1;
                      }),
                      itemBuilder: (_, i) => Sheet(book, i, (z) {
                        if (mounted && i == book.index && zoom != z) {
                          setState(() => zoom = z);
                        }
                      }),
                    ),
                  ),
                ),
              ),
              if (bars) ...[
                Positioned(top: 0, left: 0, right: 0, child: toolbar(wide)),
                Positioned(bottom: 0, left: 0, right: 0, child: progress(wide)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class Sheet extends StatefulWidget {
  const Sheet(this.book, this.i, this.zoom, {super.key});
  final Book book;
  final int i;
  final ValueChanged<bool> zoom;
  @override
  State<Sheet> createState() => _SheetState();
}

class _SheetState extends State<Sheet> {
  ui.Image? image;
  bool error = false;
  final transform = TransformationController();
  @override
  void initState() {
    super.initState();
    transform.addListener(
      () => widget.zoom(transform.value.getMaxScaleOnAxis() > 1.01),
    );
    load();
  }

  Future<void> load() async {
    if (widget.book.textAt(widget.i) != null) {
      return;
    }
    try {
      final img = await widget.book.page(widget.i, 1800);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() => image = img);
    } catch (_) {
      if (mounted) {
        setState(() => error = true);
      }
    }
  }

  @override
  void dispose() {
    transform.dispose();
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.book.textAt(widget.i) != null
      ? ColoredBox(
          color: cream,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 76),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Text(
                  widget.book.textAt(widget.i)!,
                  style: headline.copyWith(
                    fontWeight: FontWeight.normal,
                    fontSize: 21,
                    height: 1.55,
                  ),
                ),
              ),
            ),
          ),
        )
      : error
      ? Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.broken_image_outlined, size: 42, color: peach),
              const SizedBox(height: 12),
              const Text('Unable to display this page'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => error = false);
                  load();
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        )
      : image == null
      ? const Center(child: CircularProgressIndicator())
      : GestureDetector(
          onDoubleTap: () {
            transform.value = Matrix4.identity();
          },
          child: InteractiveViewer(
            transformationController: transform,
            maxScale: 5,
            child: RawImage(image: image, fit: BoxFit.contain),
          ),
        );
}
