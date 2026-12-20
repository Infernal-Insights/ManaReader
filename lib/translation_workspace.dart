import 'dart:async';
import 'package:flutter/material.dart';
import 'book_translation.dart';
import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'translation_context.dart';

/// One queue belongs to the desktop window, independent of the current route.
/// Process one volume at a time to avoid competing for OCR and model memory.
class TranslationQueue extends ChangeNotifier {
  TranslationQueue(this.library, this.manager, {this.createJob}) {
    manager.addListener(_privacyChanged);
  }
  final Shelf library;
  final Manager manager;
  final BookTranslationJob Function(Book, bool)? createJob;
  final _jobs = <BookTranslationJob>[];
  Iterable<BookTranslationJob> get jobs => _jobs.reversed;
  bool expanded = false, _closed = false;
  BookTranslationJob? active;
  BookTranslationJob? get current => active ?? jobs.firstOrNull;

  void _privacyChanged() {
    if (_closed || _jobs.isEmpty) return;
    for (final job in _jobs.where((job) => !job.available).toList()) {
      if (!job.finished) job.cancel();
    }
    notifyListeners();
  }

  void toggle() {
    expanded = !expanded;
    notifyListeners();
  }

  void enqueue(
    Book book, {
    bool cpu = false,
    Set<int>? pages,
    bool useAutomatic = true,
    TranslationWindow window = TranslationWindow.extended,
  }) {
    if (_closed ||
        !library.books.contains(book) ||
        !canTranslateBook(library, manager, book)) {
      return;
    }
    final existing = _jobs.where((j) => identical(j.book, book)).firstOrNull;
    if (existing != null) {
      if (!existing.finished || existing == active) {
        expanded = true;
        notifyListeners();
        return;
      }
      _remove(existing);
    }
    final job =
        createJob?.call(book, cpu) ??
        BookTranslationJob(
          library,
          manager,
          book,
          cpu: cpu,
          pages: pages,
          automatic: useAutomatic && !cpu ? manager.hardware : null,
          window: window,
        );
    _jobs.add(job);
    job.addListener(_changed);
    if (active != null) expanded = true;
    _changed();
    unawaited(_drain());
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> _drain() async {
    if (active != null || _closed) return;
    while (!_closed) {
      final next = _jobs.where((job) => !job.finished).firstOrNull;
      if (next == null) break;
      active = next;
      await next.run();
      active = null;
      _changed();
    }
  }

  void _remove(BookTranslationJob job) {
    _jobs.remove(job);
    job.removeListener(_changed);
    job.dispose();
  }

  void dismiss(BookTranslationJob job) {
    if (!job.finished || job == active) return;
    _remove(job);
    if (_jobs.isEmpty) expanded = false;
    _changed();
  }

  @override
  void dispose() {
    _closed = true;
    manager.removeListener(_privacyChanged);
    for (final job in _jobs.toList()) {
      _remove(job);
    }
    super.dispose();
  }
}

class TranslationScope extends InheritedWidget {
  const TranslationScope({
    super.key,
    required this.queue,
    required super.child,
  });
  final TranslationQueue queue;
  static TranslationQueue? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TranslationScope>()?.queue;
  @override
  bool updateShouldNotify(TranslationScope oldWidget) =>
      oldWidget.queue != queue;
}

/// The Navigator has its own space above the status bar. The bar never covers
/// page controls, captures the back button or places a barrier over the library.
class TranslationWorkspace extends StatefulWidget {
  const TranslationWorkspace({
    super.key,
    required this.queue,
    required this.child,
  });
  final TranslationQueue queue;
  final Widget child;

  @override
  State<TranslationWorkspace> createState() => _TranslationWorkspaceState();
}

class _TranslationWorkspaceState extends State<TranslationWorkspace> {
  TranslationQueue get queue => widget.queue;
  // The strip lives beside the navigator. Its tooltips and selectable error
  // messages need an overlay of their own at the application root.
  late final _content = OverlayEntry(builder: _buildContent);
  @override
  void didUpdateWidget(TranslationWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.child != widget.child || oldWidget.queue != queue) {
      _content.markNeedsBuild();
    }
  }

  @override
  Widget build(BuildContext context) => TranslationScope(
    queue: queue,
    child: Overlay(initialEntries: [_content]),
  );

  Widget _buildContent(BuildContext context) => Column(
    children: [
      Expanded(child: widget.child),
      ListenableBuilder(
        listenable: queue,
        builder: (context, _) {
          final current = queue.current;
          if (current == null) return const SizedBox.shrink();
          final height = MediaQuery.sizeOf(context).height;
          return Material(
            color: paper,
            elevation: 6,
            shadowColor: night.withValues(alpha: .35),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height * .44),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (queue.expanded)
                      Flexible(
                        child: ListView(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 8,
                          ),
                          shrinkWrap: true,
                          children: [
                            for (final job in queue.jobs)
                              _JobInfo(
                                key: ObjectKey(job),
                                queue: queue,
                                job: job,
                              ),
                          ],
                        ),
                      ),
                    _TranslationBar(queue: queue, job: current),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ],
  );
}

String _title(BookTranslationJob job) =>
    job.available ? job.book.title : 'Unavailable book';
bool _attention(BookTranslationJob job) =>
    job.problem != null || job.failed > 0;
String _counts(BookTranslationJob job) =>
    '${job.saved} translated · ${job.kept} already saved · ${job.empty} skipped by OCR';
String _percent(BookTranslationJob job) =>
    '${((job.fraction ?? 0) * 100).floor()}%';

class _TranslationBar extends StatelessWidget {
  const _TranslationBar({required this.queue, required this.job});
  final TranslationQueue queue;
  final BookTranslationJob job;
  @override
  Widget build(BuildContext context) {
    final alerts = queue.jobs.where(_attention).length;
    final pending = queue.jobs.where((j) => !j.started && !j.finished).length;
    final error = _attention(job);
    final color = error ? const Color(0xff973e16) : teal;
    final progress = job.finished ? job.fraction ?? 0 : job.fraction;
    final status =
        job.problem ??
        (job.failed > 0
            ? '${job.status} · ${job.failed} ${job.failed == 1 ? "page error" : "page errors"}'
            : job.finished &&
                  !job.cancelled &&
                  job.saved == 0 &&
                  !job.modelAttempted
            ? '${job.status} · Model not needed'
            : job.status);
    final compact =
        MediaQuery.sizeOf(context).width < 680 ||
        MediaQuery.textScalerOf(context).scale(14) > 19;
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _title(job),
                style: const TextStyle(fontWeight: FontWeight.bold, color: ink),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (job.total > 0)
              Text(
                '  ${job.completed}/${job.total} · ${_percent(job)}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: color,
                  fontSize: 13,
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          status,
          maxLines: error ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: error ? color : muted, fontSize: 13),
        ),
      ],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: error ? const Color(0xfffff5ed) : ice,
        border: const Border(top: BorderSide(color: rule)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(
            value: progress,
            color: color,
            backgroundColor: rule,
            minHeight: 4,
            semanticsLabel: 'Book translation progress',
          ),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 18,
              vertical: 6,
            ),
            child: Row(
              children: [
                if (!compact) ...[
                  Icon(
                    error
                        ? Icons.warning_amber_rounded
                        : job.finished && !job.cancelled
                        ? Icons.check_circle_outline
                        : Icons.translate_rounded,
                    color: color,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: InkWell(
                    onTap: queue.toggle,
                    child: Tooltip(message: status, child: summary),
                  ),
                ),
                if (!compact &&
                    (pending > 0 || alerts > 0 || queue.jobs.length > 1))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      [
                        if (pending > 0) '$pending queued',
                        if (alerts > 0)
                          '$alerts ${alerts == 1 ? "needs" : "need"} review',
                        if (pending == 0 && alerts == 0)
                          '${queue.jobs.length} books',
                      ].join(' · '),
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ),
                if (!compact &&
                    job.finished &&
                    (job.cancelled || error) &&
                    job.available)
                  TextButton(
                    onPressed: () => queue.enqueue(
                      job.book,
                      cpu: job.cpu,
                      useAutomatic: job.model.automatic != null,
                      window: job.model.window,
                      pages: job.retryPages,
                    ),
                    child: Text(job.cancelled ? 'Resume' : 'Retry'),
                  ),
                if (!compact)
                  TextButton(
                    onPressed: queue.toggle,
                    child: Text(queue.expanded ? 'Hide details' : 'Details'),
                  )
                else
                  IconButton(
                    onPressed: queue.toggle,
                    tooltip: queue.expanded ? 'Hide details' : 'Details',
                    icon: Icon(
                      queue.expanded ? Icons.expand_more : Icons.expand_less,
                    ),
                  ),
                if (job.finished)
                  IconButton(
                    onPressed: () => queue.dismiss(job),
                    tooltip: 'Dismiss translation',
                    icon: const Icon(Icons.close),
                  )
                else
                  IconButton(
                    onPressed: job.cancelled ? null : job.cancel,
                    tooltip: 'Stop translation',
                    icon: const Icon(Icons.stop_circle_outlined),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _JobInfo extends StatelessWidget {
  const _JobInfo({super.key, required this.queue, required this.job});
  final TranslationQueue queue;
  final BookTranslationJob job;
  @override
  Widget build(BuildContext context) {
    final warning = TextStyle(
      color: Theme.of(context).colorScheme.error,
      fontSize: 13,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _title(job),
            style: const TextStyle(fontWeight: FontWeight.bold, color: ink),
          ),
          Text(job.status),
          if (job.started) ...[
            Text(
              '${job.model.automatic?.device.label ?? (job.cpu ? "4B on CPU" : "4B")} · ${job.model.window.label} · ${job.modelStatus}',
              style: const TextStyle(color: muted),
            ),
            if (job.bubbles + job.recalled + job.rechecked > 0)
              Text(
                '${job.bubbles} bubbles · ${job.recovered} pages recovered · ${job.recalled} from memory · ${job.rechecked} rechecked',
              ),
            if (job.reviewPages.isNotEmpty)
              Text(
                'Check ${job.reviewPages.length} pages in Translation studio. Your drafts are saved.',
                style: warning,
              ),
            if (job.total > 0)
              Text(
                '${job.completed} of ${job.total} pages checked · ${_counts(job)}',
              ),
          ],
          if (job.problem case final error?) ...[
            SelectableText(error, style: warning),
            if (error.startsWith('Install the supported'))
              SelectableText('ollama pull ${job.model.selectedModel}'),
          ],
          if (job.pageErrors.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('Page errors (${job.failed})', style: warning),
              subtitle: Text(
                'Page ${job.pageErrors.keys.first} — ${job.pageErrors.values.first}',
              ),
              children: [
                for (final entry in job.pageErrors.entries)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(
                      'Page ${entry.key} — ${entry.value}',
                      style: warning,
                    ),
                  ),
              ],
            ),
          if (job.finished && job.saved + job.kept > 0 && job.available)
            const Text(
              'Open a translated page and choose English to read the saved dialogue.',
            ),
          Wrap(
            spacing: 8,
            children: [
              if (job.finished) ...[
                if (job.available && (_attention(job) || job.cancelled))
                  OutlinedButton(
                    onPressed: () => queue.enqueue(
                      job.book,
                      cpu: job.cpu,
                      useAutomatic: job.model.automatic != null,
                      window: job.model.window,
                      pages: job.retryPages,
                    ),
                    child: Text(job.cancelled ? 'Resume book' : 'Retry book'),
                  ),
                TextButton(
                  onPressed: () => queue.dismiss(job),
                  child: const Text('Dismiss'),
                ),
              ] else
                TextButton(
                  onPressed: job.cancelled ? null : job.cancel,
                  child: Text(
                    job.started ? 'Stop translation' : 'Remove from queue',
                  ),
                ),
            ],
          ),
          const Divider(height: 1),
        ],
      ),
    );
  }
}
