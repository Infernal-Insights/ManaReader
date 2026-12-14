import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'catalog.dart';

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

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(),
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
            if (bars)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ColoredBox(
                  color: Colors.black87,
                  child: Row(
                    children: [
                      const BackButton(),
                      Expanded(
                        child: Text(
                          book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Set this page as cover',
                        onPressed: cover,
                        icon: const Icon(Icons.photo_outlined),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          book.data['rtl'] = !book.rtl;
                          book.save();
                        }),
                        child: Text(book.rtl ? 'RTL ←' : 'LTR →'),
                      ),
                    ],
                  ),
                ),
              ),
            if (bars)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: ColoredBox(
                  color: Colors.black87,
                  child: Row(
                    children: [
                      const SizedBox(width: 16),
                      Text('${book.index + 1} / ${book.count}'),
                      Expanded(
                        child: Slider(
                          value: book.index.toDouble(),
                          max: (book.count - 1).toDouble(),
                          onChanged: (v) => controller.jumpToPage(v.round()),
                        ),
                      ),
                      if (book.index == book.count - 1)
                        TextButton(
                          onPressed: () {
                            book.data['done'] = true;
                            book.save();
                            Navigator.pop(context, true);
                          },
                          child: const Text('Finish'),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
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
          color: const Color(0xfffffaf2),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 76),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Text(
                  widget.book.textAt(widget.i)!,
                  style: const TextStyle(
                    color: Color(0xff30273c),
                    fontFamily: 'serif',
                    fontSize: 21,
                    height: 1.55,
                  ),
                ),
              ),
            ),
          ),
        )
      : error
      ? const Center(child: Text('Unable to display this page'))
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
