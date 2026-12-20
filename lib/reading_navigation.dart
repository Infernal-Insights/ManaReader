part of 'reader.dart';

// Inspect a tiny projection for blank margins. Crop at most 18% on
// either side and keep a safety margin around the artwork.
Future<Rect?> _trim(ui.Image img) async {
  const n = 144;
  final recorder = ui.PictureRecorder();
  final full = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
  Canvas(recorder).drawImageRect(
    img,
    full,
    const Rect.fromLTWH(0, 0, 144, 144),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final preview = await picture.toImage(n, n);
  picture.dispose();
  try {
    final data = await preview.toByteData();
    if (data == null) return null;
    int margin(int side) {
      for (int i = 0; i < 26; i++) {
        for (int j = 0; j < n; j++) {
          final pos =
              4 *
              switch (side) {
                0 => j * n + i,
                1 => i * n + j,
                2 => j * n + n - 1 - i,
                _ => (n - 1 - i) * n + j,
              };
          if (data.getUint8(pos + 3) > 15 &&
              (data.getUint8(pos) < 239 ||
                  data.getUint8(pos + 1) < 239 ||
                  data.getUint8(pos + 2) < 239)) {
            return math.max(0, i - 2);
          }
        }
      }
      return 0;
    }

    final rect = Rect.fromLTRB(
      margin(0) * img.width / n,
      margin(1) * img.height / n,
      (n - margin(2)) * img.width / n,
      (n - margin(3)) * img.height / n,
    );
    return rect == full ? null : rect;
  } finally {
    preview.dispose();
  }
}

class _CroppedPage extends CustomPainter {
  const _CroppedPage(this.image, this.crop);
  final ui.Image image;
  final Rect crop;
  @override
  void paint(Canvas canvas, Size size) {
    final fit = applyBoxFit(BoxFit.contain, crop.size, size);
    canvas.drawImageRect(
      image,
      crop,
      Alignment.center.inscribe(fit.destination, Offset.zero & size),
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_CroppedPage old) =>
      image != old.image || crop != old.crop;
}

// Do not let a fast slider drag or a fling start an unbounded queue of decodes.
class _Decode {
  static final _pending = Expando<Future<void>>();
  static Future<ui.Image?> page(
    Book book,
    int page,
    int width,
    bool Function() wanted,
  ) {
    final work = (_pending[book] ?? Future<void>.value()).then((_) async {
      if (!wanted()) return null;
      final image = await book.page(page, width);
      if (wanted()) return image;
      image.dispose();
      return null;
    });
    _pending[book] = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }
}

class _Preview extends StatefulWidget {
  const _Preview(this.book, this.page);
  final Book book;
  final int page;
  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  Timer? timer;
  ui.Image? img;
  @override
  void initState() {
    super.initState();
    schedule();
  }

  @override
  void didUpdateWidget(_Preview old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page) schedule();
  }

  void schedule() {
    timer?.cancel();
    img?.dispose();
    img = null;
    if (DeviceBudget.potato) return;
    final target = widget.page;
    timer = Timer(const Duration(milliseconds: 130), () async {
      try {
        final image = await _Decode.page(
          widget.book,
          target,
          200,
          () => mounted && target == widget.page,
        );
        if (mounted && image != null) {
          setState(() => img = image);
        } else {
          image?.dispose();
        }
      } catch (_) {
        /* Keep the page number available even for damaged images. */
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    img?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Material(
      color: _panel,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (img != null)
              RawImage(
                image: img,
                width: 144,
                height: 188,
                fit: BoxFit.contain,
              ),
            Text(
              'Page ${widget.page + 1} of ${widget.book.count}',
              style: const TextStyle(color: mint, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _navigate(_ReaderState reader) async {
  final book = reader.book;
  final marks = <int>{
    for (final v in (book.data['bookmarks'] as List? ?? []))
      if (v is int && v >= 0 && v < book.count) v,
  };
  final index = book.index;
  final form = GlobalKey<FormState>();
  final input = TextEditingController();
  final chapters = book.chapters();
  final page = await showDialog<int>(
    context: reader.context,
    useRootNavigator: false,
    builder: (c) => Theme(
      data: _readingTheme,
      child: StatefulBuilder(
        builder: (c, change) {
          final marked = marks.contains(index);
          void go() {
            if (form.currentState!.validate()) {
              Navigator.pop(c, int.parse(input.text) - 1);
            }
          }

          return AlertDialog(
            scrollable: true,
            title: const Text('Find a page'),
            content: SizedBox(
              width: 380,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Form(
                    key: form,
                    child: TextFormField(
                      controller: input,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onFieldSubmitted: (_) => go(),
                      decoration: InputDecoration(
                        labelText: 'Page number',
                        hintText: '1 – ${book.count}',
                        suffixText: 'of ${book.count}',
                      ),
                      validator: (v) {
                        final n = int.tryParse(v ?? '') ?? 0;
                        return n < 1 || n > book.count
                            ? 'Choose a page from 1 to ${book.count}'
                            : null;
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    icon: Icon(marked ? Icons.bookmark : Icons.bookmark_border),
                    label: Text(
                      marked ? 'Remove bookmark' : 'Bookmark page ${index + 1}',
                    ),
                    onPressed: () => change(() {
                      if (marked) {
                        marks.remove(index);
                      } else {
                        marks.add(index);
                      }
                      book.data['bookmarks'] = marks.toList()..sort();
                      book.save();
                    }),
                  ),
                  if (marks.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    const Text('Bookmarks', style: TextStyle(color: mint)),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final m in marks.toList()..sort())
                          ActionChip(
                            label: Text('Page ${m + 1}'),
                            onPressed: () => Navigator.pop(c, m),
                          ),
                      ],
                    ),
                  ],
                  FutureBuilder<Map<int, String>>(
                    future: chapters,
                    builder: (c, snapshot) {
                      final list = snapshot.data?.entries.toList();
                      if (list == null || list.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 12),
                          const Text('Chapters', style: TextStyle(color: mint)),
                          SizedBox(
                            height: math.min(list.length * 64.0, 240.0),
                            child: ListView.builder(
                              itemCount: list.length,
                              itemBuilder: (_, i) {
                                final chapter = list[i];
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(
                                    chapter.value,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  trailing: Text('${chapter.key + 1}'),
                                  onTap: () => Navigator.pop(c, chapter.key),
                                );
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Close'),
              ),
              FilledButton(onPressed: go, child: const Text('Go')),
            ],
          );
        },
      ),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    input.dispose();
  });
  if (page != null && reader.mounted) reader.jump(page, seek: true);
}

class _Spread extends StatefulWidget {
  const _Spread({super.key, required this.reader});
  final _ReaderState reader;
  @override
  State<_Spread> createState() => _SpreadState();
}

class _SpreadState extends State<_Spread> {
  final portraits = <int, bool>{};
  final known = <int, (int, int)>{};
  int serial = 0;
  late (int, int) range;
  Book get book => widget.reader.book;
  @override
  void initState() {
    super.initState();
    range = (book.index, book.index);
    select(book.index, false, initial: true);
  }

  @override
  void didUpdateWidget(_Spread old) {
    super.didUpdateWidget(old);
    if (_shift != widget.reader.settings.shift) {
      known.clear();
      select(book.index, false, initial: true);
    }
  }

  bool? _shift;
  Future<bool> portrait(int page, int gen) async {
    if (page <= 0 || page >= book.count || page == book.coverIndex) {
      return false;
    }
    if (portraits[page] != null) return portraits[page]!;
    final info = book.pageInfo(page);
    if (info?['width'] is num && info?['height'] is num) {
      return portraits[page] =
          (info!['width'] as num) < (info['height'] as num);
    }
    try {
      final img = await _Decode.page(
        book,
        page,
        72,
        () => mounted && gen == serial,
      );
      if (img == null) return false;
      final result = img.width < img.height;
      img.dispose();
      return portraits[page] = result;
    } catch (_) {
      return false;
    }
  }

  Future<void> select(int page, bool back, {bool initial = false}) async {
    final generation = ++serial;
    final shift = _shift = widget.reader.settings.shift;
    range = known[page] ?? (page, page);
    if (page == 0 || known.containsKey(page) || book.count == 1) return;
    // Never skip a page when turning. Anchor forward turns on the next
    // unseen page and backward turns on the previous one. For a cold open
    // use the saved pairing if it contains this exact source page.
    var start = back ? page - 1 : page;
    if (initial) {
      if (page == book.data['spreadEnd'] &&
          page - 1 == book.data['spreadStart'] &&
          book.data['spreadShift'] == shift) {
        start = page - 1;
      } else if (page % 2 == (shift ? 1 : 0) &&
          book.data['spreadStart'] != page) {
        start = page - 1;
      }
    }
    if (shift && page == 1) start = 1;
    final pair =
        !(shift && page == 1) &&
        await portrait(start, generation) &&
        await portrait(start + 1, generation);
    if (!mounted || generation != serial) return;
    range = pair ? (start, start + 1) : (page, page);
    known[range.$1] = known[range.$2] = range;
    book.data.addAll({
      'spreadStart': range.$1,
      'spreadEnd': range.$2,
      'spreadShift': shift,
    });
    widget.reader.refreshSpread();
  }

  @override
  Widget build(BuildContext context) => Row(
    textDirection: book.rtl ? TextDirection.rtl : TextDirection.ltr,
    children: [
      for (var i = range.$1; i <= range.$2; i++)
        Expanded(
          key: ValueKey(i),
          child: Sheet(
            book,
            i,
            widget.reader.spreadZoom,
            options: widget.reader.settings,
            paired: range.$1 != range.$2,
          ),
        ),
    ],
  );
}
