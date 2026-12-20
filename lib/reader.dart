import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'brand.dart';
import 'catalog.dart';
import 'series_layout.dart';
import 'storage.dart';
import 'device_budget.dart';
import 'translation_workspace.dart';

part 'reading_options.dart';
part 'reading_navigation.dart';

final _panel = night.withValues(alpha: .96);

// Only offer a consecutive item in the same numbering scheme. A missing
// issue, competing editions or an intervening half chapter need a human choice.
Book? nextInSeries(Book current, Iterable<Book> books) => sequentialTitle(
  current,
  books,
  (b) => b.series,
  (b) => b.issue,
  (b) => b.done,
);

T? sequentialTitle<T>(
  T current,
  Iterable<T> books,
  String Function(T) title,
  String Function(T) issue,
  bool Function(T) finished,
) {
  final pattern = RegExp(
    r'^(Vol\.|Book|Ch\.|Ep\.|Part|#)\s*(\d+(?:\.\d+)?)(?:\s*·\s*(.+))?$',
    caseSensitive: false,
  );
  // SE markers distinguish sequences. Ordinary volume subtitles can differ.
  final marker = RegExp(r'^SE0*(\d+)$', caseSensitive: false);
  String? season(RegExpMatch match) => marker.firstMatch(match[3] ?? '')?[1];
  final position = pattern.firstMatch(issue(current));
  final series = keyFor(title(current));
  if (position == null || series.isEmpty) return null;
  final start = int.tryParse(position[2]!.replaceFirst(RegExp(r'\.0+$'), ''));
  if (start == null) return null;
  final kind = position[1]!.toLowerCase();
  final currentSeason = season(position);
  T? next;
  for (final other in books) {
    if (keyFor(title(other)) != series) continue;
    final label = issue(other).toLowerCase();
    if (!label.startsWith(kind)) continue;
    final match = pattern.firstMatch(issue(other));
    if (match == null || match[3] != null && pattern.hasMatch(match[3]!)) {
      return null;
    }
    if (season(match) != currentSeason) continue;
    final number = num.tryParse(match[2]!);
    if (number == null || number > start && number < start + 1) return null;
    if (number == start && other != current) return null;
    if (number != start + 1) continue;
    if (next != null || finished(other)) return null;
    next = other;
  }
  return next;
}

final _readingTheme = ThemeData(
  fontFamily: 'DM Sans',
  colorScheme: ColorScheme.fromSeed(
    seedColor: teal,
    brightness: Brightness.dark,
    primary: mint,
    onPrimary: night,
    surface: night,
    onSurface: paper,
    onSurfaceVariant: ice,
    surfaceContainerHighest: ocean,
  ),
  sliderTheme: const SliderThemeData(
    inactiveTrackColor: Color(0xff52728a),
    trackHeight: 4,
  ),
  visualDensity: VisualDensity.standard,
);

class Reader extends StatefulWidget {
  const Reader(
    this.book, {
    super.key,
    this.firstOpen = false,
    this.showDirectionTip = false,
  });
  final Book book;
  final bool firstOpen;
  final bool showDirectionTip;
  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> with WidgetsBindingObserver {
  late ReadingOptions settings = ReadingOptions(book);
  void dismissGuide() => setState(() {
    guide = false;
    hintVisible = false;
  });
  late bool guide = widget.firstOpen;
  var spreadKey = GlobalKey<_SpreadState>();
  bool headerOnly = false;
  bool paired = false;
  bool get scroll => settings.scroll;
  static const _keys = MethodChannel('mana_reader/keys');
  double? dim;
  int? returnPage;
  Timer? returnTimer;

  void updateSettings() {
    if (mounted) {
      setState(() {
        spreadKey = GlobalKey<_SpreadState>();
        zoom = false;
        final old = controller;
        controller = PageController(initialPage: book.index);
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      });
      if (Platform.isAndroid) _androidControls(true);
    }
  }

  Future<void> _androidControls(bool active) async {
    try {
      await folderChannel.invokeMethod('readingControls', {
        'brightness': active ? dim ?? -1.0 : -1.0,
        'volume': active && settings.volume,
      });
    } on PlatformException {
      // A platform may restrict brightness overrides.
    } on MissingPluginException {
      // Widget tests and older platform runners.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Platform.isAndroid) {
      _androidControls(state == AppLifecycleState.resumed);
    }
  }

  Book get book => widget.book;
  late PageController controller;

  final stripKey = GlobalKey<_ContinuousPagesState>();
  bool bars = true, zoom = false;
  late bool hintVisible = widget.showDirectionTip;
  bool get atLast =>
      book.onLastPage ||
      (paired && spreadKey.currentState?.range.$2 == book.count - 1);
  double? preview;
  Offset? start;
  int fingers = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    book.reading = true;
    settings.load();
    controller = PageController(initialPage: book.index);
    if (Platform.isAndroid) {
      _keys.setMethodCallHandler((call) async {
        if (mounted &&
            settings.volume &&
            ModalRoute.isCurrentOf(context) == true &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed &&
            TickerMode.valuesOf(context).enabled) {
          advance(call.method == 'forward' ? 1 : -1);
        }
      });
      _androidControls(true);
    }
    remember(book.index);
  }

  void remember(int i) {
    if (i != book.index) {
      book.data.remove('textPosition');
      book.data.remove('stripPosition');
    }
    book.data['index'] = i;
    book.data['opened'] = DateTime.now().millisecondsSinceEpoch;
    book.save();
  }

  @override
  void dispose() {
    book.reading = false;
    returnTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      _keys.setMethodCallHandler(null);
      _androidControls(false);
    }
    controller.dispose();
    super.dispose();
  }

  void refreshSpread() {
    if (mounted) {
      setState(() {
        if (atLast) bars = true;
      });
    }
  }

  void spreadZoom(bool value) {
    if (mounted) setState(() => zoom = value);
  }

  void turn(int delta) => advance(book.rtl ? -delta : delta, hide: true);

  void advance(int delta, {bool hide = false}) {
    if (zoom && hide) return;
    final range = paired ? spreadKey.currentState?.range : null;
    final target = (delta > 0 ? range?.$2 : range?.$1) ?? book.index;
    final next = target + delta;
    if (next < 0 || next >= book.count) {
      setState(() {
        bars = true;
        headerOnly = false;
      });
      return;
    }
    if (hide &&
        !scroll &&
        !paired &&
        controller.hasClients &&
        !DeviceBudget.potato) {
      controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    } else {
      jump(next, hide: hide, backward: delta < 0);
    }
  }

  void jump(
    int page, {
    bool hide = false,
    bool seek = false,
    bool backward = false,
  }) {
    if (seek && page != book.index) {
      returnPage = book.index;
      returnTimer?.cancel();
      returnTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => returnPage = null);
      });
    }
    if (scroll) {
      stripKey.currentState?.jump(page);
      book.data.remove('stripPosition');
    } else if (!paired && controller.hasClients) {
      controller.jumpToPage(page);
    }
    setState(() {
      zoom = false;
      if (paired) spreadKey.currentState?.select(page, backward);
      remember(page);
      headerOnly = false;
      bars = !hide || page == book.count - 1;
      preview = null;
    });
  }

  void changeDirection() {
    setState(() {
      book.data['rtl'] = !book.rtl;
      book.data['directionOverride'] = true;
      book.save();
    });
  }

  void finish() {
    if (atLast && !book.onLastPage) remember(book.count - 1);
    book.data['done'] = true;
    book.save();
    Navigator.pop(context, true);
  }

  String get direction => book.rtl ? 'Right to left' : 'Left to right';

  String get directionHint =>
      'Tap “$direction” to change direction. Tap the center to hide or show controls.';

  String get pageHint => scroll
      ? 'Scroll down to read. Tap the page to hide or show controls.'
      : 'Tap the ${book.rtl ? "left" : "right"} edge to turn the page. Tap the center to hide or show controls.';

  void showHelp() {
    showDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (c) => AlertDialog(
        insetPadding: const EdgeInsets.all(16),
        scrollable: true,
        title: const Text('Reading controls'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(pageHint),
              if (!scroll) ...[
                const SizedBox(height: 14),
                Text(
                  book.rtl
                      ? 'Swipe right to advance. Tap “$direction” to switch to left-to-right reading.'
                      : 'Swipe left to advance. Tap “$direction” for right-to-left manga.',
                ),
                if (book.textAt(book.index) == null) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Pinch or double-tap to zoom into a detail. Double-tap again to reset.',
                  ),
                ],
              ],
              if (book.count > 1) ...[
                const SizedBox(height: 14),
                const Text(
                  'Drag across the bottom to seek, even with controls hidden. Tap the page count for bookmarks, chapters or a page number.',
                ),
                if (Theme.of(c).platform == TargetPlatform.windows)
                  const Text(
                    'Use Page Down to go forward and Page Up to go back.',
                  ),
              ],
              const SizedBox(height: 14),
              const Text(
                'On the last page, tap Finish to mark the book as read and give it a rating.',
              ),
              const SizedBox(height: 14),
              const Text(
                'Your place is saved automatically. Use the photo button to make the current page your cover.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(c);
              setState(() => guide = true);
            },
            child: const Text('Show touch zones'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  Future<void> cover() async {
    try {
      await book.setCover(book.index);
      await FileImage(book.cover).evict();
      await const DeviceBudget(mode: PotatoMode.on).cover(book.cover).evict();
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

  Widget directionButton() => Tooltip(
    message: book.rtl
        ? 'Switch to left-to-right reading'
        : 'Switch to right-to-left reading',
    child: TextButton.icon(
      onPressed: changeDirection,
      style: TextButton.styleFrom(
        backgroundColor: ocean,
        foregroundColor: mint,
      ),
      icon: Icon(
        book.rtl ? Icons.arrow_back_rounded : Icons.arrow_forward_rounded,
        size: 18,
      ),
      label: Text(
        direction,
        semanticsLabel: 'Reading direction, $direction',
        textAlign: TextAlign.center,
      ),
    ),
  );

  Widget translation() {
    final pages = paired ? spreadKey.currentState?.range : null;
    final first = pages?.$1 ?? book.index;
    final last = pages?.$2 ?? book.index;
    final entries = <int, String>{
      for (var i = first; i <= last; i++)
        if (book.translationAt(i) case final String text) i: text,
    };
    if (entries.isEmpty) return const SizedBox.shrink();
    return FilledButton.tonalIcon(
      icon: const Icon(Icons.translate, size: 18),
      label: const Text('English'),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              for (final entry in entries.entries) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Page ${entry.key + 1}'),
                  trailing: entry.key == entries.keys.first
                      ? const CloseButton()
                      : null,
                ),
                SelectableText(
                  entry.value,
                  style: Theme.of(c).textTheme.bodyLarge,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget toolbar(bool wide, bool compact) {
    final stacked = !wide && !compact;
    final actions = [
      IconButton(
        tooltip: settings.text ? 'Text settings' : 'View settings',
        icon: Icon(settings.text ? Icons.text_fields : Icons.tune_rounded),
        onPressed: () => _showOptions(this),
      ),
      IconButton(
        tooltip: 'Reading controls',
        icon: const Icon(Icons.help_outline_rounded),
        onPressed: showHelp,
      ),
      IconButton(
        tooltip: 'Set this page as cover',
        onPressed: cover,
        icon: const Icon(Icons.photo_outlined),
      ),
    ];
    return Material(
      color: _panel,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: wide ? 16 : 6,
          vertical: compact ? 0 : 4,
        ),
        child: Column(
          children: [
            Row(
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
                        color: paper,
                      ),
                      maxLines: wide && !compact ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (!stacked) ...actions,
                if (!stacked && !scroll)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .345,
                    ),
                    child: directionButton(),
                  ),
              ],
            ),
            if (stacked)
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: scroll ? const Text('Scroll') : directionButton(),
                    ),
                  ),
                  ...actions,
                ],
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
    return Material(
      color: _panel,
      child: Padding(
        padding: EdgeInsets.fromLTRB(wide ? 24 : 14, 6, wide ? 16 : 8, 6),
        child: Row(
          children: [
            InkWell(
              onTap: () => _navigate(this),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: 44,
                  maxWidth: MediaQuery.sizeOf(context).width * .3,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    page == book.count
                        ? (last == 0 ? 'Single page' : 'Last page\n$counter')
                        : wide
                        ? 'Page $counter'
                        : counter,
                    semanticsLabel: 'Page $page of ${book.count}',
                    style: const TextStyle(
                      color: paper,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
            if (last == 0)
              const Spacer()
            else
              Expanded(
                child: Directionality(
                  textDirection: book.rtl && !scroll
                      ? TextDirection.rtl
                      : TextDirection.ltr,
                  child: Row(
                    children: [
                      if (wide)
                        IconButton(
                          tooltip: 'Previous page',
                          onPressed: book.index > 0 ? () => advance(-1) : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                      Expanded(
                        child: Slider(
                          value: preview ?? book.index.toDouble(),
                          max: last.toDouble(),
                          semanticFormatterCallback: (v) =>
                              'Page ${v.round() + 1} of ${book.count}',
                          onChanged: (v) => setState(() => preview = v),
                          onChangeEnd: (v) => jump(v.round(), seek: true),
                        ),
                      ),
                      if (wide)
                        IconButton(
                          tooltip: 'Next page',
                          onPressed: !atLast ? () => advance(1) : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                    ],
                  ),
                ),
              ),
            if (atLast)
              FilledButton(
                onPressed: finish,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: const Text(
                  'Finish',
                  semanticsLabel: 'Finish book and rate it',
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 450 && size.width >= 460;
    final wide =
        size.width >= 560 && MediaQuery.textScalerOf(context).scale(16) <= 22;
    final wantPair =
        !settings.text &&
        !scroll &&
        book.count > 1 &&
        (settings.mode == 'Two pages' ||
            (settings.mode == 'Auto' &&
                !DeviceBudget.potato &&
                !settings.fitWidth &&
                size.width >= 960 &&
                size.width > size.height));
    if (paired != wantPair) {
      paired = wantPair;
      zoom = false;
      if (!paired) {
        final old = controller;
        controller = PageController(initialPage: book.index);
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    }
    final pages = LayoutBuilder(
      builder: (context, bounds) {
        void seekAt(double x) {
          final part = (x / bounds.maxWidth).clamp(0.0, 1.0);
          setState(
            () => preview =
                (book.rtl && !scroll ? 1 - part : part) * (book.count - 1),
          );
        }

        final content = scroll
            ? _ContinuousPages(
                key: stripKey,
                book: book,
                changed: (i) => setState(() {
                  remember(i);
                  if (i == book.count - 1) bars = true;
                }),
              )
            : paired
            ? _Spread(key: spreadKey, reader: this)
            : PageView.builder(
                key: ObjectKey(settings),
                controller: controller,
                reverse: book.rtl,
                itemCount: book.count,
                physics: const NeverScrollableScrollPhysics(),
                onPageChanged: (i) => setState(() {
                  zoom = false;
                  remember(i);
                  headerOnly = false;
                  bars = i == book.count - 1;
                }),
                itemBuilder: (_, i) => Sheet(book, i, (z) {
                  if (mounted && i == book.index && zoom != z) {
                    setState(() => zoom = z);
                  }
                }, options: settings),
              );
        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (guide) dismissGuide();
                if (!bars && d.localPosition.dy < bounds.maxHeight / 9) {
                  setState(() => headerOnly = true);
                  return;
                }
                final fraction = d.localPosition.dx / bounds.maxWidth;
                if (!scroll && !zoom && (fraction < .25 || fraction > .75)) {
                  turn(fraction < .25 ? -1 : 1);
                } else {
                  setState(() {
                    bars = !bars;
                    headerOnly = false;
                  });
                }
              },
              child: Listener(
                onPointerDown: (e) {
                  start = ++fingers == 1 && !zoom && !scroll
                      ? e.position
                      : null;
                },
                onPointerCancel: (_) {
                  fingers--;
                  start = null;
                },
                onPointerUp: (e) {
                  fingers--;
                  if (start == null || zoom) return;
                  final delta = e.position - start!;
                  start = null;
                  if (delta.dx.abs() > 48 && delta.dx.abs() > delta.dy.abs()) {
                    if (guide) dismissGuide();
                    turn(delta.dx < 0 ? 1 : -1);
                  }
                },
                child: content,
              ),
            ),
            if (!bars && !zoom)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: bounds.maxHeight / 9,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // Without a competing tap recognizer Flutter can award a
                  // tap to the horizontal drag before there is any movement.
                  onTap: () {},
                  onVerticalDragStart: (_) {},
                  onHorizontalDragStart: (d) {
                    if (!zoom && fingers == 0 && book.count > 1) {
                      seekAt(d.localPosition.dx);
                    }
                  },
                  onHorizontalDragUpdate: (d) {
                    if (preview != null) seekAt(d.localPosition.dx);
                  },
                  onHorizontalDragEnd: (_) {
                    if (preview != null) {
                      jump(preview!.round(), hide: true, seek: true);
                    }
                  },
                  onHorizontalDragCancel: () => setState(() => preview = null),
                ),
              ),
            if (bars && !guide && preview == null)
              Align(
                alignment: const Alignment(.90, .52),
                child: switch (TranslationScope.of(context)) {
                  final queue? => ListenableBuilder(
                    listenable: queue,
                    builder: (_, _) => translation(),
                  ),
                  null => translation(),
                },
              ),
            if (guide) _TouchGuide(this),
            if (preview != null)
              IgnorePointer(
                child: Center(child: _Preview(book, preview!.round())),
              ),
            if (returnPage != null && preview == null)
              Align(
                alignment: const Alignment(0, .65),
                child: FilledButton.tonalIcon(
                  icon: const Icon(Icons.undo_rounded),
                  label: Text('Back to page ${returnPage! + 1}'),
                  onPressed: () {
                    final old = returnPage!;
                    returnPage = null;
                    jump(old);
                  },
                ),
              ),
          ],
        );
      },
    );
    final header = Column(
      children: [
        toolbar(wide, compact),
        if (hintVisible && size.height >= (compact ? 300 : 450))
          Material(
            color: ocean,
            child: Padding(
              padding: const EdgeInsets.only(
                left: 18,
                right: 6,
                top: 4,
                bottom: 4,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      MediaQuery.textScalerOf(context).scale(16) > 22
                          ? 'Tap center to hide controls.'
                          : directionHint,
                      style: const TextStyle(color: paper),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Dismiss reading tip',
                    onPressed: dismissGuide,
                    icon: const Icon(Icons.close, color: mint),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    // Reserve the actual height of the controls, including wrapped tips. A
    // center tap expands the same page into the space the controls occupied.
    final surface = Theme(
      data: _readingTheme,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              if (bars || headerOnly) header,
              // Keep the PageView mounted across toolbar toggles and EPUBs
              // that alternate between text and full-page illustrations.
              Expanded(
                key: const ValueKey('pages'),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    pages,
                    if (dim != null && !Platform.isAndroid)
                      IgnorePointer(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: 1 - dim!),
                        ),
                      ),
                  ],
                ),
              ),
              if (bars) progress(wide),
            ],
          ),
        ),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.pageDown): () {
          if (!atLast) advance(1);
        },
        const SingleActivator(LogicalKeyboardKey.pageUp): () {
          if (book.index > 0) advance(-1);
        },
      },
      child: Focus(autofocus: true, child: surface),
    );
  }
}

class _ContinuousPages extends StatefulWidget {
  const _ContinuousPages({
    super.key,
    required this.book,
    required this.changed,
  });
  final Book book;
  final ValueChanged<int> changed;

  @override
  State<_ContinuousPages> createState() => _ContinuousPagesState();
}

class _ContinuousPagesState extends State<_ContinuousPages>
    with WidgetsBindingObserver {
  ScrollController? _scroll;
  double _width = 0;
  bool _aligning = false;
  late List<double> _offsets;
  final _measured = <int, double>{};
  Timer? save;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  double get anchor {
    final page = widget.book.index;
    final fraction = widget.book.data['stripPosition'] as num? ?? 0;
    return _offsets[page] + fraction * (_offsets[page + 1] - _offsets[page]);
  }

  void flush() {
    if (save?.isActive == true) {
      save!.cancel();
      widget.book.save();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) flush();
  }

  void measured(int i, double ratio) {
    if (!mounted || widget.book.pageInfo(i)?['width'] != null) return;
    final next = ratio.clamp(.1, 40.0);
    if (((_measured[i] ?? 1.45) - next).abs() < .001) return;
    setState(() {
      _measured[i] = next;
      _width = 0;
    });
  }

  void _reportPage() {
    if (_aligning) return;
    final position = _scroll!.offset + 1;
    var low = 0, high = widget.book.count;
    while (low + 1 < high) {
      final middle = (low + high) ~/ 2;
      if (_offsets[middle] <= position) {
        low = middle;
      } else {
        high = middle;
      }
    }
    if (widget.book.index != low) widget.changed(low);
    widget.book.data['stripPosition'] =
        ((_scroll!.offset - _offsets[low]) /
                (_offsets[low + 1] - _offsets[low]))
            .clamp(0.0, 1.0);
    save?.cancel();
    save = Timer(const Duration(milliseconds: 350), widget.book.save);
  }

  void jump(int page) {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    _aligning = true;
    scroll.jumpTo(_offsets[page].clamp(0, scroll.position.maxScrollExtent));
    _aligning = false;
  }

  void _layout(double width) {
    if (_width == width) return;
    _width = width;
    _offsets = [0];
    for (var i = 0; i < widget.book.count; i++) {
      final info = widget.book.pageInfo(i);
      final horizontal = info?['width'];
      final vertical = info?['height'];
      final ratio = horizontal is num && horizontal > 0 && vertical is num
          ? (vertical / horizontal).clamp(.1, 40.0)
          : _measured[i] ?? 1.45;
      _offsets.add(_offsets.last + width * ratio);
    }
    if (_scroll == null) {
      _scroll = ScrollController(
        keepScrollOffset: false,
        initialScrollOffset: anchor,
      )..addListener(_reportPage);
    } else {
      _aligning = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scroll!.hasClients) {
          _scroll!.jumpTo(anchor.clamp(0, _scroll!.position.maxScrollExtent));
        }
        _aligning = false;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    flush();
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) {
      final width = math.min(viewport.maxWidth, 1000.0);
      if (width <= 0) return const SizedBox.shrink();
      _layout(width);
      final decodeWidth = math
          .min(
            DeviceBudget.potato ? 960 : 1600,
            (width * MediaQuery.devicePixelRatioOf(context)).round(),
          )
          .clamp(1, 1600);
      return Center(
        child: SizedBox(
          width: width,
          child: ListView.builder(
            controller: _scroll,
            padding: EdgeInsets.only(
              bottom: math.max(
                0,
                viewport.maxHeight -
                    (_offsets.last - _offsets[widget.book.count - 1]),
              ),
            ),
            itemCount: widget.book.count,
            itemExtentBuilder: (i, _) => _offsets[i + 1] - _offsets[i],
            itemBuilder: (_, i) => Sheet(
              widget.book,
              i,
              (_) {},
              scrollWidth: decodeWidth,
              measure: (ratio) => measured(i, ratio),
            ),
          ),
        ),
      );
    },
  );
}

class Sheet extends StatefulWidget {
  const Sheet(
    this.book,
    this.i,
    this.zoom, {
    super.key,
    this.scrollWidth,
    this.options,
    this.paired = false,
    this.measure,
  });
  final ReadingOptions? options;
  final bool paired;
  final ValueChanged<double>? measure;
  final int? scrollWidth;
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
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pixels =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .round();
    final next =
        widget.scrollWidth ??
        (widget.paired ? pixels ~/ 2 : pixels).clamp(
          DeviceBudget.potato ? 360 : 720,
          DeviceBudget.current.maxWidth,
        );
    if (next != decodedWidth) {
      decodedWidth = next;
      load();
    }
  }

  int decodedWidth = 0, generation = 0;
  Offset tap = Offset.zero;
  Rect? crop;
  Future<void> load() async {
    final gen = ++generation;
    if (widget.book.textAt(widget.i) != null) {
      return;
    }
    try {
      final img = await _Decode.page(
        widget.book,
        widget.i,
        decodedWidth,
        () => mounted && generation == gen,
      );
      if (img == null) return;
      final bounds = widget.options?.trim == true && widget.scrollWidth == null
          ? await _trim(img)
          : null;
      if (!mounted || generation != gen) {
        img.dispose();
        return;
      }
      widget.measure?.call(img.height / img.width);
      final old = image;
      setState(() {
        image = img;
        crop = bounds;
      });
      old?.dispose();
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
      ? _TextPage(
          widget.book,
          widget.i,
          widget.book.textAt(widget.i)!,
          widget.options,
        )
      : error
      ? Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.broken_image_outlined, size: 42, color: mint),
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
      : widget.scrollWidth != null
      ? RawImage(image: image, fit: BoxFit.contain)
      : LayoutBuilder(
          builder: (context, bounds) {
            final img = image!;
            final rect =
                crop ??
                Rect.fromLTWH(
                  0,
                  0,
                  img.width.toDouble(),
                  img.height.toDouble(),
                );
            final fitWidth = widget.options?.fitWidth == true && !widget.paired;
            final height = fitWidth
                ? math.max(
                    bounds.maxHeight,
                    bounds.maxWidth * rect.height / rect.width,
                  )
                : bounds.maxHeight;
            final child = InteractiveViewer(
              transformationController: transform,
              maxScale: 5,
              panEnabled: transform.value.getMaxScaleOnAxis() > 1.01,
              child: SizedBox(
                width: bounds.maxWidth,
                height: height,
                child: crop == null
                    ? RawImage(image: img, fit: BoxFit.contain)
                    : CustomPaint(painter: _CroppedPage(img, rect)),
              ),
            );
            final zoomable = GestureDetector(
              onDoubleTapDown: (details) => tap = details.localPosition,
              onDoubleTap: () {
                if (transform.value.getMaxScaleOnAxis() > 1.01) {
                  transform.value = Matrix4.identity();
                } else {
                  const scale = 2.5;
                  final x = (bounds.maxWidth / 2 - tap.dx * scale).clamp(
                    bounds.maxWidth * (1 - scale),
                    0.0,
                  );
                  final y = (height / 2 - tap.dy * scale).clamp(
                    height * (1 - scale),
                    0.0,
                  );
                  transform.value = Matrix4.identity()
                    ..translateByDouble(x, y, 0, 1)
                    ..scaleByDouble(scale, scale, 1, 1);
                }
              },
              child: child,
            );
            return height > bounds.maxHeight
                ? SingleChildScrollView(
                    physics: transform.value.getMaxScaleOnAxis() > 1.01
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    child: zoomable,
                  )
                : zoomable;
          },
        );
}

// A text page may span several screens. Anchor it to the first visible
// character and a fraction of its line, so the position survives reflow.
class _TextPage extends StatefulWidget {
  const _TextPage(this.book, this.page, this.text, this.options);
  final ReadingOptions? options;
  final Book book;
  final int page;
  final String text;

  @override
  State<_TextPage> createState() => _TextPageState();
}

class _TextPageState extends State<_TextPage> with WidgetsBindingObserver {
  static const inset = 16.0;
  final scroll = ScrollController(keepScrollOffset: false);
  final paragraphKey = GlobalKey();
  (Size, TextScaler, double?, double?)? layout;
  bool restoring = false;
  bool dirty = false;

  RenderParagraph? get paragraph =>
      paragraphKey.currentContext?.findRenderObject() as RenderParagraph?;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void flush() {
    if (dirty && widget.page == widget.book.index) widget.book.save();
    dirty = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) flush();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    flush();
    scroll.dispose();
    super.dispose();
  }

  bool track(ScrollNotification event) {
    if (restoring || widget.page != widget.book.index) return false;
    if (event is ScrollEndNotification) flush();
    if (event is! ScrollUpdateNotification) return false;
    final render = paragraph;
    if (render == null || !render.hasSize) return false;
    final pixels = event.metrics.pixels.clamp(
      0.0,
      event.metrics.maxScrollExtent,
    );
    if (pixels <= 0) {
      widget.book.data.remove('textPosition');
    } else {
      final y = pixels - inset;
      final pos = render.getPositionForOffset(Offset(0, y));
      final top = render.getOffsetForCaret(pos, Rect.zero).dy;
      final height = math.max(1.0, render.getFullHeightForCaret(pos));
      widget.book.data['textPosition'] = {
        'page': widget.page,
        'offset': pos.offset,
        'fraction': (y - top) / height,
      };
    }
    // Book.save writes synchronously. Flush once when scrolling settles.
    dirty = true;
    return false;
  }

  void restore() {
    if (!mounted || !scroll.hasClients || widget.page != widget.book.index) {
      return;
    }
    final saved = widget.book.data['textPosition'];
    final render = paragraph;
    if (render == null || saved is! Map || saved['page'] != widget.page) return;
    final offset = saved['offset'], fraction = saved['fraction'];
    if (offset is! int ||
        fraction is! num ||
        offset < 0 ||
        offset > widget.text.length) {
      return;
    }
    final pos = TextPosition(offset: offset);
    final y =
        render.getOffsetForCaret(pos, Rect.zero).dy +
        fraction * render.getFullHeightForCaret(pos) +
        inset;
    scroll.jumpTo(y.clamp(0.0, scroll.position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final next = (
        constraints.biggest,
        MediaQuery.textScalerOf(context),
        widget.options?.size,
        widget.options?.height,
      );
      if (layout != next) {
        layout = next;
        restoring = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          restore();
          restoring = false;
        });
      }
      return ColoredBox(
        color: _paper(widget.options?.theme ?? 'Paper'),
        child: NotificationListener<ScrollNotification>(
          onNotification: track,
          child: SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.symmetric(
              horizontal: 28,
              vertical: inset,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Text(
                  widget.text,
                  key: paragraphKey,
                  style: headline.copyWith(
                    fontWeight: FontWeight.normal,
                    color: widget.options?.theme == 'Dark' ? ice : ink,
                    fontSize: widget.options?.size ?? 21,
                    letterSpacing: 0,
                    height: widget.options?.height ?? 1.6,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
