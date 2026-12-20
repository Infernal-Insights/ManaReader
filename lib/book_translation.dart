import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:http/http.dart' as http;
import 'catalog.dart';
import 'local_librarian.dart';
import 'manager.dart';
import 'translation_text.dart';

import 'manga_ocr.dart';
import 'translation_memory.dart';
import 'translation_engine.dart';
export 'manga_ocr.dart'
    show
        JapaneseLayout,
        recognizeJapanese,
        scanManga,
        MangaScan,
        ScanSkip,
        Dialogue;

bool canTranslateBook(Shelf library, Manager manager, Book b) =>
    Platform.isWindows &&
    !library.isPrivate &&
    canTranslateFormat(b.format) &&
    (!b.linked || !manager.isPrivatePath(b.path));

bool canTranslateFormat(String format) => const {
  'CBZ',
  'ZIP',
  'CBR',
  'RAR',
  'CB7',
  '7Z',
  'CBT',
  'TAR',
  'PDF',
  'DJVU',
  'DJ',
  'DJV',
  'MANA',
}.contains(format);

enum TranslationStage {
  queued,
  checking,
  opening,
  scanning,
  starting,
  translating,
  saving,
  releasing,
  finished,
}

class BookTranslationJob extends ChangeNotifier {
  BookTranslationJob(
    this.library,
    this.manager,
    this.book, {
    LocalLibrarian? model,
    this.recognizer,
    this.helperPath,
    TranslationHardware? automatic,
    TranslationWindow window = TranslationWindow.extended,
    this.cpu = false,
    Set<int>? pages,
  }) : requested = pages == null ? null : Set.unmodifiable(pages),
       model = model ?? LocalLibrarian(automatic: automatic, window: window);

  final Shelf library;
  final Manager manager;
  final String? helperPath;
  final reviewPages = <int, String>{};
  int recovered = 0, recalled = 0, bubbles = 0, rechecked = 0;
  final Book book;
  final LocalLibrarian model;
  final bool cpu;
  final Set<int>? requested;
  final _targets = <int>[];
  final skipReasons = <int, ScanSkip>{};
  Set<int> get emptyPages => skipReasons.keys.toSet();
  int _pageNumber = 1;
  Set<int>? get retryPages =>
      _targets.isEmpty || (completed == total && pageErrors.isEmpty)
      ? requested
      : {..._targets.skip(completed), for (final n in pageErrors.keys) n - 1};
  final Future<String> Function(Uint8List)? recognizer;
  Process? _worker;
  bool _disposed = false, _started = false, cancelled = false, finished = false;
  int completed = 0, total = 0, saved = 0, kept = 0, empty = 0, failed = 0;
  String status = 'Queued';
  String? problem;
  final pageErrors = <int, String>{};
  TranslationStage stage = TranslationStage.queued;
  bool modelStarted = false;
  bool modelAttempted = false;
  bool get started => _started;
  bool get available =>
      library.books.contains(book) && canTranslateBook(library, manager, book);
  String get modelStatus {
    if (!modelAttempted) {
      if (finished) return 'TranslateGemma did not run.';
      if (stage == TranslationStage.checking) return 'Checking local Ollama…';
      return 'TranslateGemma starts when Japanese dialogue is found.';
    }
    if (!modelStarted) {
      return finished
          ? 'TranslateGemma did not start.'
          : 'Starting TranslateGemma on this PC…';
    }
    return finished
        ? 'TranslateGemma ran locally.'
        : 'TranslateGemma started on this PC.';
  }

  void _stage(TranslationStage next, String label) {
    stage = next;
    status = label;
    _notify();
  }

  double? get fraction => total == 0 ? null : completed / total;
  bool get _valid =>
      !_disposed &&
      !cancelled &&
      !library.isPrivate &&
      library.books.contains(book) &&
      canTranslateBook(library, manager, book);
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void cancel() {
    if (finished || cancelled) return;
    cancelled = true;
    status = 'Stopping…';
    if (!_started) {
      finished = true;
      stage = TranslationStage.finished;
      status = 'Translation cancelled';
    }
    _worker?.kill();
    model.close();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    if (!finished) cancel();
    super.dispose();
  }

  Future<Uint8List> _render(int page) async {
    final image = await book.page(page, 1500);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes > 12 << 20) {
        throw const FormatException('Page exceeds the OCR size limit.');
      }
      return Uint8List.sublistView(data);
    } finally {
      image.dispose();
    }
  }

  // Avoid sending English lettering, empty artwork and stray OCR marks
  // to a translator that would otherwise invent Japanese dialogue.
  static bool hasDialogue(String value) => hasJapaneseDialogue(value);

  void _failed(int page, String message) {
    failed++;
    pageErrors[page + 1] = message;
  }

  Future<void> _page(int page) async {
    if (book.translationAt(page) != null) {
      kept++;
      return;
    }
    MangaScan scan;
    try {
      final bytes = await _render(page);
      if (!_valid) return;
      scan = recognizer == null
          ? await scanManga(
              bytes,
              helperPath: helperPath,
              cancelled: () => !_valid,
              track: (p) {
                _worker = p;
                if (!_valid) p?.kill();
              },
            )
          : MangaScan.plain(cleanJapaneseOcr(await recognizer!(bytes)));
    } on FormatException catch (e) {
      if (e.message.contains('unavailable')) rethrow;
      _failed(page, e.message);
      return;
    } on ProcessException {
      throw const FormatException(
        'Could not start Windows text recognition. Check the PC installation.',
      );
    } catch (_) {
      _failed(page, 'Could not read the page.');
      return;
    }
    if (!_valid) return;
    final source = scan.source;
    if (source.isEmpty) {
      skipReasons[page] = scan.skipReason ?? ScanSkip.uncertain;
      empty++;
      return;
    }
    if (source.length > maxJapanesePage) {
      _failed(page, 'Too much text on this page. Select individual bubbles.');
      return;
    }
    final memory = SeriesMemory.open(library, book);
    late EnglishDraft draft;
    try {
      draft = await translateScan(
        scan: scan,
        memory: memory,
        model: model,
        cpu: cpu,
        batch: true,
        previous: priorDialogue(book, page),
        allowed: () => _valid,
        start: () async {
          if (!modelStarted) {
            modelAttempted = true;
            _stage(
              TranslationStage.starting,
              'Starting TranslateGemma for page ${page + 1}…',
            );
            if (!_valid) return;
            await model.startTranslation(cpu: cpu);
            modelStarted = true;
          }
          if (_valid) {
            _stage(
              TranslationStage.translating,
              'Translating page ${page + 1} of ${book.count}',
            );
          }
        },
        progress: (i, n) {
          if (n > 1 && modelStarted) {
            _stage(
              TranslationStage.translating,
              'Page ${page + 1} · bubble $i of $n',
            );
          }
        },
      );
    } on FormatException catch (e) {
      if (!e.message.contains('complete translation for this page')) rethrow;
      _failed(page, e.message);
      return;
    }
    if (!_valid) return;
    if (book.translationAt(page) != null) {
      kept++;
      return;
    }
    stage = TranslationStage.saving;
    book.saveTranslatedPage(
      page,
      draft.text,
      japanese: source,
      regions: draft.regions,
      review: draft.warnings,
    );
    if (scan.rescued) recovered++;
    if (draft.warnings.isNotEmpty) reviewPages[page] = draft.warnings.first;
    recalled += draft.recalled;
    bubbles += draft.regions.length;
    rechecked += draft.retried;
    saved++;
  }

  Future<void> run() async {
    if (_started || cancelled) return;
    _started = true;
    try {
      if (!_valid) {
        throw const FormatException(
          'Choose a public comic or PDF in the Windows library.',
        );
      }
      _stage(
        TranslationStage.checking,
        'Checking Ollama and TranslateGemma on this PC…',
      );
      if (!_valid) return;
      if (model.automatic != null) {
        _stage(TranslationStage.checking, 'Choosing a translator for this PC…');
        await model.automatic!.start();
        if (!_valid) return;
      }
      await model.checkTranslationModel();
      if (!_valid) return;
      _stage(TranslationStage.opening, 'Opening the book…');
      await book.prepare();
      if (!_valid) return;
      if (requested == null) {
        _targets.addAll(Iterable.generate(book.count));
      } else {
        if (requested!.any((i) => i < 0 || i >= book.count)) {
          throw const FormatException('Page range outside this book.');
        }
        _targets.addAll(requested!.toList()..sort());
      }
      total = _targets.length;
      if (total < 1) {
        throw const FormatException('No readable pages were found.');
      }
      for (final i in _targets) {
        _pageNumber = i + 1;
        if (!_valid) break;
        _stage(
          TranslationStage.scanning,
          'Checking page ${i + 1} of ${book.count} for Japanese',
        );
        if (!_valid) break;
        await _page(i);
        if (!_valid) break;
        completed++;
        _notify();
      }
    } on FileSystemException {
      problem =
          'Could not open or save the book. Check file access and free space.';
    } on FormatException catch (e) {
      problem = switch (stage) {
        TranslationStage.starting =>
          'Couldn’t start TranslateGemma. ${e.message}',
        TranslationStage.translating =>
          'Page $_pageNumber could not be translated. ${e.message}',
        _ => e.message,
      };
    } catch (error) {
      final timeout =
          error is TimeoutException || error is http.RequestAbortedException;
      problem = switch (stage) {
        TranslationStage.checking =>
          timeout
              ? 'Ollama did not respond. Restart it on this PC and retry.'
              : 'Cannot reach Ollama. Start Ollama on this PC and retry.',
        TranslationStage.starting =>
          timeout
              ? 'TranslateGemma did not start within two minutes. Check available memory and retry.'
              : 'Could not start TranslateGemma. Check that Ollama is running and has enough memory.',
        TranslationStage.translating =>
          timeout
              ? 'Translation timed out on page $_pageNumber. Retry to continue.'
              : 'Lost contact with Ollama on page $_pageNumber. Start Ollama and retry.',
        TranslationStage.saving =>
          'Could not save page $_pageNumber. Check disk space.',
        _ => 'Could not open this book. Check the file and try again.',
      };
    } finally {
      if (!cancelled && !_valid) {
        problem = 'This book is no longer available in the main library.';
      }
      if (cancelled) problem = null;
      if (!cancelled && modelStarted) {
        _stage(TranslationStage.releasing, 'Releasing TranslateGemma…');
        await model.endTranslation();
      }
      stage = TranslationStage.finished;
      model.close();
      finished = true;
      status = cancelled
          ? 'Translation stopped'
          : problem != null
          ? 'Translation paused'
          : failed > 0
          ? 'Finished with skipped pages'
          : saved + kept == 0
          ? 'No Japanese dialogue detected'
          : 'Translation complete';
      _notify();
    }
  }
}
