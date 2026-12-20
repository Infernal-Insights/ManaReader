import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'catalog.dart';
import 'book_translation.dart';
import 'translation_workspace.dart';
import 'local_librarian.dart';
import 'manager.dart';
import 'translation_text.dart';
import 'translation_bubbles.dart';
import 'memory_dialog.dart';
import 'translation_memory.dart';
import 'translation_engine.dart';

class TranslationPage extends StatefulWidget {
  const TranslationPage(
    this.library,
    this.manager, {
    super.key,
    this.initialBook,
  });
  final Book? initialBook;
  final Shelf library;
  final Manager manager;
  @override
  State<TranslationPage> createState() => _TranslationState();
}

class _TranslationState extends State<TranslationPage> {
  final japanese = TextEditingController(), english = TextEditingController();
  TranslationHardware? get hardware => widget.manager.hardware;
  bool auto = true, advanced = false;
  bool get checking => hardware?.running == true;
  late LocalLibrarian model = LocalLibrarian(automatic: hardware);
  void _updateHardware() {
    if (mounted) setState(() {});
  }

  Book? selected;
  int index = 0;
  Uint8List? preview;
  bool busy = false, _cpuOnly = false;
  bool get cpu => !auto && _cpuOnly;
  String notice = '';
  bool eligible(Book b) => canTranslateBook(widget.library, widget.manager, b);
  String _loadedEnglish = '';
  bool _placementChanged = false;
  bool get dirty =>
      _placementChanged ||
      english.text.trim() != _loadedEnglish ||
      japanese.text.trim() != _loadedJapanese;
  TranslationQueue? _queue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final queue = TranslationScope.of(context);
    if (_queue == queue) return;
    _queue?.removeListener(_syncText);
    _queue = queue;
    queue?.addListener(_syncText);
  }

  void _syncText() {
    if (!mounted || selected == null) return;
    setState(() {
      if (!dirty &&
          !busy &&
          available &&
          _loadedEnglish != (selected!.translationAt(index) ?? '')) {
        loadDraft(selected!);
      }
    });
  }

  @override
  void dispose() {
    _queue?.removeListener(_syncText);
    model.close();
    japanese.dispose();
    english.dispose();
    hardware?.removeListener(_updateHardware);
    super.dispose();
  }

  Future<void> run(Future<void> Function() task) async {
    final book = selected;
    if (busy ||
        book == null ||
        !eligible(book) ||
        !widget.library.books.contains(book)) {
      return;
    }
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      await task();
    } on FormatException catch (e) {
      if (mounted) notice = e.message;
    } catch (_) {
      if (mounted) {
        notice =
            'Could not complete this step. Check the file and local Ollama installation.';
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        _syncText();
      }
    }
  }

  Future<void> open(Book book, int page) async {
    if (busy) return;
    if (dirty && !await confirmDiscard()) return;
    if (!mounted || !eligible(book) || !widget.library.books.contains(book)) {
      return;
    }
    selected = book;
    index = page;
    preview = null;
    loadDraft(book);
    await run(() async {
      await book.prepare();
      if (!mounted || !available) return;
      if (!book.indexed || book.count < 1) {
        throw const FormatException(
          'No readable pages found. Check the book and try again.',
        );
      }
      if (index < 0 || index >= book.count) {
        index = book.index;
        loadDraft(book);
      }
      final image = await book.page(index, 1500);
      try {
        final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
        if (encoded == null || encoded.lengthInBytes > 12 << 20) {
          throw const FormatException(
            'This page is too large to preview. You can still paste the dialogue.',
          );
        }
        if (mounted && available) {
          aspect = image.width / image.height;
          preview = Uint8List.sublistView(encoded);
        }
      } finally {
        image.dispose();
      }
    });
  }

  Future<bool> confirmDiscard() async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Discard the unsaved translation?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Keep editing'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Discard'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> choose() async {
    final books = widget.library.books.where(eligible).toList()
      ..sort((a, b) => a.title.compareTo(b.title));
    var matches = books;
    final chosen = await showDialog<Book>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (context, redraw) => AlertDialog(
          title: const Text('Choose a comic or PDF'),
          content: SizedBox(
            width: 480,
            height: 440,
            child: Column(
              children: [
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Find a book',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) {
                    final q = value.toLowerCase().trim();
                    redraw(
                      () => matches = books
                          .where(
                            (b) =>
                                b.title.toLowerCase().contains(q) ||
                                b.name.toLowerCase().contains(q),
                          )
                          .toList(),
                    );
                  },
                ),
                Expanded(
                  child: matches.isEmpty
                      ? Center(
                          child: Text(
                            books.isEmpty
                                ? 'Add a comic or PDF to your main library in Mana Reader on this PC first.'
                                : 'No matching books.',
                          ),
                        )
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (c, i) => ListTile(
                            title: Text(matches[i].title),
                            subtitle: Text(matches[i].name),
                            onTap: () => Navigator.pop(c, matches[i]),
                          ),
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
    if (mounted && chosen != null) await open(chosen, chosen.index);
  }

  String _loadedJapanese = '';
  double aspect = 1;
  bool selecting = false, showEnglish = true;
  List<Map<String, dynamic>> regions = [];
  BookTranslationJob? get job =>
      _queue?.jobs.where((j) => identical(j.book, selected)).firstOrNull;
  bool get available =>
      selected != null &&
      eligible(selected!) &&
      widget.library.books.contains(selected);
  bool get canTranslate => !checking && !busy && (_queue?.active == null);

  @override
  void initState() {
    super.initState();
    hardware?.addListener(_updateHardware);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _queue?.active == null &&
          hardware?.retry == true &&
          !checking) {
        hardware?.start();
      }
    });
    final book = widget.initialBook;
    if (book != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && eligible(book)) open(book, book.index);
      });
    }
  }

  void loadDraft(Book book) {
    english.text = _loadedEnglish = book.translationAt(index) ?? '';
    japanese.text = _loadedJapanese = book.sourceAt(index);
    regions = book.bubblesAt(index);
    scanned = null;
    flags = book.translationWarnings(index);
    snapshot();
    _placementChanged = false;
    selecting = false;
    showEnglish = true;
  }

  Future<void> selectBubble(Rect area) async {
    if (busy || preview == null || !available) return;
    setState(() => selecting = false);
    await run(() async {
      final image = await bubblePng(preview!, area);
      if (!mounted || !available) return;
      final memory = memoryFor(selected!);
      final result = await showDialog<BubbleLines>(
        barrierDismissible: false,
        context: context,
        builder: (_) => BubbleDialog(
          image: image,
          cpu: cpu,
          automatic: auto ? hardware : null,
          memory: memory,
          window: model.window,
          before: model.window.nearby([
            priorDialogue(selected!, index),
            japanese.text,
          ], prior: true),
          allowed: () => mounted && available,
        ),
      );
      if (!mounted || !available || result == null) return;
      String append(String before, String line) =>
          [before.trim(), line].where((s) => s.isNotEmpty).join('\n\n');
      var rebuild = false;
      if (regions.isEmpty &&
          (english.text.trim().isNotEmpty || japanese.text.trim().isNotEmpty)) {
        final decision = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('How should this bubble fit?'),
            content: const Text(
              'Start a fresh draft to rebuild the page in reading order, or add this line after the current text. Your saved page changes only when you save.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Append'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Start fresh'),
              ),
            ],
          ),
        );
        if (decision == null || !mounted || !available) return;
        rebuild = decision;
      }
      final en = append(rebuild ? '' : english.text, result.english);
      final ja = append(rebuild ? '' : japanese.text, result.japanese);
      if (en.length > 6000 ||
          ja.length > maxJapanesePage ||
          regions.length >= 100) {
        throw const FormatException(
          'This page is full. Shorten your draft before adding more bubbles.',
        );
      }
      _placementChanged = true;
      scanned = null;
      regions.add({
        'x': area.left,
        'y': area.top,
        'w': area.width,
        'h': area.height,
        'english': result.english,
        'japanese': result.japanese,
      });
      english.text = en;
      japanese.text = ja;
      if (result.remember) {
        originalPairs[result.japanese] = '';
        remember = true;
      }
      showEnglish = true;
      notice =
          'Added to the end of the draft. Select the next bubble in reading order or save the page.';
    });
  }

  void undoBubble() {
    if (regions.isEmpty) return;
    setState(() {
      final last = regions.removeLast();
      _placementChanged = true;
      void remove(TextEditingController field, String? suffix) {
        if (suffix == null || suffix.isEmpty) return;
        final text = field.text.trim();
        if (text == suffix || text.endsWith('\n\n$suffix')) {
          field.text = text
              .substring(0, text.length - suffix.length)
              .trimRight();
        }
      }

      remove(english, last['english']);
      remove(japanese, last['japanese']);
      notice = 'Removed the last bubble from this draft.';
    });
  }

  Future<void> pageRange(Book book) async {
    var first = index + 1, last = book.count;
    final range = await showDialog<(int, int)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          final valid = first >= 1 && last >= first && last <= book.count;
          return AlertDialog(
            title: const Text('Translate a range'),
            content: SizedBox(
              width: 370,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Choose pages from 1 to ${book.count}. Saved pages will be skipped.',
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          initialValue: '${index + 1}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'First page',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (v) => refresh(
                            () => first = int.tryParse(v.trim()) ?? 0,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          initialValue: '${book.count}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Last page',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (v) =>
                              refresh(() => last = int.tryParse(v.trim()) ?? 0),
                        ),
                      ),
                    ],
                  ),
                  if (!valid) const Text('Enter a valid first and last page.'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(c, (first, last)) : null,
                child: const Text('Start translation'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && range != null && available) {
      _queue?.enqueue(
        book,
        cpu: cpu,
        useAutomatic: auto,
        window: model.window,
        pages: {for (int i = range.$1 - 1; i < range.$2; i++) i},
      );
    }
  }

  Future<String> readPage() async {
    final scan = await scanManga(
      preview!,
      cancelled: () => !mounted || !available,
    );
    final cleaned = scan.source;
    if (cleaned.isEmpty) {
      throw FormatException(
        '${(scan.skipReason ?? ScanSkip.uncertain).label}. Select a bubble or type the dialogue.',
      );
    }
    if (cleaned.length > maxJapanesePage) {
      throw const FormatException(
        'This page contains too much text. Select one bubble at a time.',
      );
    }
    scanned = scan;
    return cleaned;
  }

  Future<bool> replaceDraft(
    String title,
    String message,
    String action,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> translatePage() async {
    if (english.text.trim().isNotEmpty &&
        !await replaceDraft(
          'Generate a new draft?',
          'This will replace the current English draft and bubble placement if translation succeeds. Saved text changes only when you save.',
          'Generate',
        )) {
      return;
    }
    if (!mounted || !canTranslate) return;
    await run(() async {
      if (japanese.text.trim().isEmpty) {
        final text = await readPage();
        if (!mounted || !available) return;
        setState(() => japanese.text = text);
      }
      setState(() => notice = 'Translating on this PC…');
      final b = selected!;
      final input = normalizeJapanese(japanese.text);
      final detected = scanned;
      final scan = detected != null && detected.source == input
          ? detected
          : editableScan(input, regions);
      final draft = await translateScan(
        scan: scan,
        memory: memoryFor(b),
        model: model,
        cpu: cpu,
        previous: priorDialogue(b, index),
        allowed: () => mounted && available,
        progress: (i, n) {
          if (mounted && n > 1) {
            setState(() => notice = 'Translating bubble $i of $n…');
          }
        },
      );
      if (!mounted || !available) return;
      english.text = draft.text;
      _placementChanged =
          _placementChanged || regions.isNotEmpty || draft.regions.isNotEmpty;
      regions = draft.regions;
      flags = draft.warnings.toList();
      snapshot();
      notice = draft.recalled > 0
          ? 'Used series memory for ${draft.recalled} lines.'
          : 'Check names and reading order before saving.';
    });
  }

  Future<void> savePage(Book book) async {
    if (english.text.trim().isEmpty) {
      if (!await replaceDraft(
        'Remove the translation?',
        'This also clears the Japanese draft and bubble placement for this page.',
        'Remove',
      )) {
        return;
      }
    } else if (_loadedEnglish != (book.translationAt(index) ?? '')) {
      if (!await replaceDraft(
        'This page was updated',
        'A background job saved a translation while you were editing. Replace it with your draft?',
        'Save my draft',
      )) {
        return;
      }
    }
    if (!mounted || !available) return;
    await run(() async {
      final updates = remember ? corrections : <String, String>{};
      final memory = updates.isEmpty ? null : memoryFor(book);
      if (memory != null) {
        for (final pair in updates.entries) {
          final item = MemoryEntry(MemoryKind.phrase, pair.key, pair.value);
          memory.entries[item.id] = item;
        }
      }
      book.saveTranslatedPage(
        index,
        english.text,
        japanese: japanese.text,
        regions: regions,
      );
      if (memory != null) {
        try {
          memory.save();
        } catch (_) {
          notice =
              'Page saved. Could not update memory. Open Series memory to check the entries.';
          return;
        }
      }
      loadDraft(book);
      notice = english.text.isEmpty
          ? 'Translation removed.'
          : 'Saved. Open the page in Mana Reader to read the English text.';
    });
  }

  MangaScan? scanned;
  final originalPairs = <String, String>{};
  bool remember = false;
  List<String> flags = [];
  SeriesMemory memoryFor(Book book) => SeriesMemory.open(widget.library, book);

  void snapshot() {
    remember = false;
    originalPairs.clear();
    final ja = japanese.text.trim().split('\n\n'),
        en = english.text.trim().split('\n\n');
    if (ja.length != en.length) return;
    for (int i = 0; i < ja.length; i++) {
      if (ja[i].isNotEmpty && en[i].isNotEmpty) originalPairs[ja[i]] = en[i];
    }
  }

  Map<String, String> get corrections {
    final result = <String, String>{};
    final ja = japanese.text.trim().split('\n\n'),
        en = english.text.trim().split('\n\n');
    if (ja.length != en.length) return result;
    for (int i = 0; i < ja.length; i++) {
      if (ja[i].trim().isEmpty ||
          ja[i].length > 2000 ||
          en[i].length > 3000 ||
          en[i].trim().isEmpty) {
        continue;
      }
      if (ja.indexOf(ja[i]) != ja.lastIndexOf(ja[i])) continue;
      if (originalPairs.containsKey(ja[i]) && originalPairs[ja[i]] != en[i]) {
        result[ja[i]] = en[i];
      }
    }
    return result;
  }

  Future<void> editMemory(Book book) async {
    await run(() async {
      final memory = memoryFor(book);
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => MemoryDialog(
          memory: memory,
          series: book.series,
          allowed: () => mounted && available,
          japanese: japanese.text.trim(),
          english: english.text.trim(),
        ),
      );
      if (saved == true && mounted) {
        notice = 'Series memory updated on this PC.';
      }
    });
  }

  Future<void> acceptReview(Book book) async {
    if (!available || dirty) return;
    await run(() async {
      book.saveTranslatedPage(
        index,
        english.text,
        japanese: japanese.text,
        regions: regions,
      );
      flags = [];
      notice = 'Marked as reviewed.';
    });
  }

  Widget review(Book book, BookTranslationJob? current) {
    final pending = <int, String>{};
    if (current != null && current.finished) {
      for (final e in current.pageErrors.entries) {
        if (book.translationAt(e.key - 1) == null) pending[e.key - 1] = e.value;
      }
      for (final entry in current.skipReasons.entries) {
        final p = entry.key;
        if (book.translationAt(p) == null) {
          pending[p] = entry.value.label;
        }
      }
    }
    final saved = book.data['translationSources'];
    if (saved is Map) {
      for (final key in saved.keys) {
        final p = int.tryParse('$key');
        if (p == null || p < 0 || p >= book.count) continue;
        final warning = book.translationWarnings(p).firstOrNull;
        if (warning != null) pending[p] = warning;
      }
    }
    if (pending.isEmpty) return const SizedBox.shrink();
    final pages = pending.keys.toList()..sort();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(
        'Review pages · ${pending.length}',
        style: Theme.of(context).textTheme.titleSmall,
      ),
      children: [
        SizedBox(
          height: 145,
          child: ListView.builder(
            primary: false,
            itemCount: pages.length,
            itemBuilder: (c, i) {
              final p = pages[i];
              return ListTile(
                dense: true,
                title: Text('Page ${p + 1}'),
                subtitle: Text(pending[p]!),
                trailing: const Icon(Icons.chevron_right),
                onTap: busy ? null : () => open(book, p),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget editor(Book book) {
    if (!book.indexed || book.count < 1) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(book.title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 18),
          if (busy) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            const Text('Opening the book and counting pages…'),
          ] else ...[
            Text(
              notice.isEmpty
                  ? 'Could not read this book. Check the file and try again.'
                  : notice,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => open(book, index),
              child: const Text('Retry'),
            ),
          ],
        ],
      );
    }
    final current = job;
    final queueEnabled =
        !checking &&
        _queue != null &&
        book.indexed &&
        !busy &&
        !dirty &&
        (current == null || current.finished);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(book.title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          '${book.data['translations']?.length ?? 0} of ${book.count} pages saved · Japanese → English',
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.auto_stories_outlined),
              label: const Text('Translate this book'),
              onPressed: queueEnabled
                  ? () => _queue!.enqueue(
                      book,
                      cpu: cpu,
                      useAutomatic: auto,
                      window: model.window,
                    )
                  : null,
            ),
            OutlinedButton(
              onPressed: queueEnabled ? () => pageRange(book) : null,
              child: const Text('Page range'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ExpansionTile(
          initiallyExpanded: advanced,
          onExpansionChanged: (open) => advanced = open,
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          title: Text(
            checking
                ? hardware!.status
                : auto
                ? 'Automatic · ${hardware?.device.label ?? "4B"}'
                : cpu
                ? '4B · CPU only'
                : '4B · Manual',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          subtitle: const Text('Advanced settings'),
          children: [
            if (hardware?.details.isNotEmpty == true)
              Text(
                hardware!.details,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (hardware != null)
              TextButton.icon(
                onPressed: canTranslate
                    ? () => hardware!.start(force: true)
                    : null,
                icon: const Icon(Icons.speed),
                label: const Text('Run check again'),
              ),
            SwitchListTile(
              title: const Text('Automatic hardware and context'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: auto,
              onChanged: busy || checking
                  ? null
                  : (value) => setState(() {
                      final old = model;
                      auto = value;
                      model = LocalLibrarian(
                        automatic: auto ? hardware : null,
                        window: auto ? TranslationWindow.extended : old.window,
                      );
                      old.close();
                    }),
            ),
            if (!auto) ...[
              Tooltip(
                message:
                    'More context lets the translator see more nearby lines. Choose 4K or 8K to reduce memory use.',
                child: DropdownButton<TranslationWindow>(
                  value: model.window,
                  items: [
                    for (final w in TranslationWindow.values)
                      DropdownMenuItem(value: w, child: Text(w.label)),
                  ],
                  onChanged: busy || checking
                      ? null
                      : (value) {
                          if (value == null || value == model.window) {
                            return;
                          }
                          setState(() {
                            model.close();
                            model = LocalLibrarian(window: value);
                          });
                        },
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Use CPU only'),
                value: cpu,
                onChanged: busy || checking
                    ? null
                    : (value) => setState(() => _cpuOnly = value == true),
              ),
            ],
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.bookmarks_outlined),
            label: const Text('Series memory'),
            onPressed: busy ? null : () => editMemory(book),
          ),
        ),
        Text(
          dirty
              ? 'Save or reset the draft before starting a book or range.'
              : 'Book and range jobs run in the background and skip saved pages.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        review(book, current),
        const Divider(height: 26),
        if (book.indexed)
          Row(
            children: [
              IconButton(
                tooltip: 'Previous page',
                onPressed: busy || index == 0
                    ? null
                    : () => open(book, index - 1),
                icon: const Icon(Icons.chevron_left),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        final value = await showDialog<int>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: Text('Go to page 1–${book.count}'),
                            content: TextField(
                              autofocus: true,
                              keyboardType: TextInputType.number,
                              onSubmitted: (s) {
                                final n = int.tryParse(s);
                                if (n != null && n > 0 && n <= book.count) {
                                  Navigator.pop(c, n);
                                }
                              },
                            ),
                          ),
                        );
                        if (value != null && mounted) {
                          await open(book, value - 1);
                        }
                      },
                child: Text('Page ${index + 1} of ${book.count}'),
              ),
              IconButton(
                tooltip: 'Next page',
                onPressed: busy || index + 1 >= book.count
                    ? null
                    : () => open(book, index + 1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        const SizedBox(height: 10),
        if (flags.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final flag in flags.take(6)) Text(flag),
                  if (!dirty && book.translationAt(index) != null)
                    TextButton.icon(
                      onPressed: busy ? null : () => acceptReview(book),
                      icon: const Icon(Icons.done),
                      label: const Text('Mark reviewed'),
                    ),
                ],
              ),
            ),
          ),
        if (busy) const LinearProgressIndicator(),
        if (notice.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Semantics(liveRegion: true, child: Text(notice)),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              icon: const Icon(Icons.crop_free),
              label: Text(selecting ? 'Cancel selection' : 'Select bubble'),
              onPressed: !canTranslate || preview == null
                  ? null
                  : () => setState(() => selecting = !selecting),
            ),
            if (regions.isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.undo),
                onPressed: busy ? null : undoBubble,
                label: const Text('Undo bubble'),
              ),
            OutlinedButton.icon(
              icon: const Icon(Icons.document_scanner_outlined),
              label: const Text('Scan page'),
              onPressed: busy || preview == null
                  ? null
                  : () async {
                      if (japanese.text.isNotEmpty &&
                          !await replaceDraft(
                            'Scan the page again?',
                            'The new scan replaces the Japanese text. Your English draft stays intact.',
                            'Scan',
                          )) {
                        return;
                      }
                      if (mounted) {
                        await run(() async {
                          final text = await readPage();
                          if (mounted && available) {
                            japanese.text = text;
                            final n =
                                scanned?.lines
                                    .where((line) => line.box != null)
                                    .length ??
                                0;
                            notice = n > 0
                                ? 'Found $n bubbles in reading order. Check the Japanese before translating.'
                                : 'Read the whole page. Check the Japanese before translating.';
                          }
                        });
                      }
                    },
            ),
          ],
        ),
        if (selecting)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Drag a box around the Japanese lettering in one bubble.',
            ),
          ),
        if (regions.isNotEmpty)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Preview English on the page'),
            value: showEnglish,
            onChanged: (v) => setState(() => showEnglish = v),
          ),
        const SizedBox(height: 12),
        TextField(
          controller: japanese,
          readOnly: busy,
          minLines: 3,
          maxLines: 7,
          maxLength: maxJapanesePage,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Japanese',
            hintText: 'Paste dialogue or correct the reading order.',
            border: OutlineInputBorder(),
          ),
        ),
        if (_queue?.active != null)
          const Text('You can edit text while the background translator runs.'),
        FilledButton.icon(
          onPressed:
              canTranslate &&
                  (japanese.text.trim().isNotEmpty || preview != null)
              ? translatePage
              : null,
          label: Text(
            japanese.text.trim().isEmpty
                ? 'Translate page'
                : 'Translate to English',
          ),
          icon: const Icon(Icons.translate),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: english,
          readOnly: busy,
          minLines: 4,
          maxLines: 10,
          maxLength: 6000,
          onChanged: (text) => setState(() {
            if (regions.isNotEmpty) {
              final lines = text.trim().split('\n\n');
              if (lines.length >= regions.length) {
                regions = [
                  for (final r in regions.indexed)
                    {
                      ...r.$2,
                      'english': lines[lines.length - regions.length + r.$1],
                    },
                ];
              } else {
                _placementChanged = true;
                regions = [];
                notice =
                    'The paragraph count changed. The draft will be saved as page text.';
              }
            }
          }),
          decoration: const InputDecoration(
            labelText: 'English draft',
            border: OutlineInputBorder(),
          ),
        ),
        if (corrections.isNotEmpty)
          CheckboxListTile(
            value: remember,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            onChanged: busy
                ? null
                : (value) => setState(() => remember = value == true),
            title: Text(
              'Remember corrected lines for this series (${corrections.length})',
            ),
            subtitle: const Text(
              'Saving replaces matching entries in series memory on this PC.',
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.check),
              onPressed:
                  busy ||
                      !book.indexed ||
                      !dirty ||
                      (english.text.trim().isEmpty && _loadedEnglish.isEmpty)
                  ? null
                  : () => savePage(book),
              label: Text(
                english.text.trim().isEmpty && _loadedEnglish.isNotEmpty
                    ? 'Remove translation'
                    : 'Save to this page',
              ),
            ),
            if (dirty)
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        loadDraft(book);
                        notice = '';
                      }),
                child: const Text('Reset draft'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Saved English appears alongside the original art in Mana Reader. Bubble placement is a preview on this PC.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = selected;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && dirty && await confirmDiscard() && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Translation studio'),
          actions: [
            TextButton(
              onPressed: busy ? null : choose,
              child: const Text('Choose book'),
            ),
          ],
        ),
        body: book == null
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(28),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 490),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Japanese to English',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'Translate a book or a range of pages in the background. For tricky dialogue, select one bubble at a time. Your artwork stays intact.',
                        ),
                        const SizedBox(height: 14),
                        Text(
                          checking
                              ? hardware!.status
                              : 'Automatic · ${hardware?.device.label ?? "4B"} · On this PC with Ollama',
                        ),
                        if (!checking && hardware?.retry != false) ...[
                          const Text(
                            'Install the standard model once if needed.',
                          ),
                          const SelectableText('ollama pull translategemma:4b'),
                        ],
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: choose,
                          child: const Text('Choose a comic or PDF'),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : !available
            ? const Center(
                child: Text('This book is no longer in your main library.'),
              )
            : LayoutBuilder(
                builder: (c, size) {
                  final art = preview == null
                      ? const Center(child: Icon(Icons.auto_stories_outlined))
                      : TranslationCanvas(
                          key: ObjectKey(preview),
                          bytes: preview!,
                          aspect: aspect,
                          selecting: selecting && canTranslate,
                          onRegion: selectBubble,
                          regions: regions,
                          showEnglish: showEnglish && !selecting,
                        );
                  if (size.maxWidth < 690) {
                    return Column(
                      children: [
                        Expanded(flex: 2, child: art),
                        Expanded(flex: 3, child: editor(book)),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: art),
                      SizedBox(
                        width: size.maxWidth.clamp(690, 1000) * .48,
                        child: editor(book),
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}
