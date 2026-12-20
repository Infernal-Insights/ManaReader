import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'brand.dart';
import 'catalog.dart';
import 'manager.dart';
import 'tablet_export.dart';
import 'tablet_optimizer.dart';

String bookSizeLabel(int bytes) {
  if (bytes < 1000) return '$bytes B';
  if (bytes < 1000000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
  if (bytes < 1000000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
}

String _difference(int before, int after) {
  if (before == after || before == 0) return 'No change in size';
  final change = (before - after).abs();
  final percent = (100 * change / before).round();
  return '${bookSizeLabel(change)} ${before > after ? "smaller" : "larger"} · ${percent == 0 ? "<1" : percent}%';
}

/// Returns a verified copy only when the user chooses to send it.
class TabletOptimizationDialog extends StatefulWidget {
  const TabletOptimizationDialog(this.source, {this.approved, super.key});
  final DesktopFile source;
  final Labels? approved;

  @override
  State<TabletOptimizationDialog> createState() => _OptimizationState();
}

class _OptimizationState extends State<TabletOptimizationDialog> {
  final settingsKey = GlobalKey();
  Widget get formatNote => Text(
    lossless
        ? 'Lossless WebP keeps every pixel. Your original file stays unchanged.'
        : 'Lossy WebP can soften fine details. Your original file stays unchanged.',
    style: const TextStyle(color: muted),
  );
  TabletPreview? sample;
  TabletResult? result;
  DesktopFile? copy;
  int width = 0, quality = 90;
  int done = 0, total = 0;
  bool enhanced = true, lossless = true, loading = false, choosing = false;
  bool exporting = false, stopping = false;
  String? error;
  late String outputName =
      '${p.basenameWithoutExtension(widget.source.filename)} (tablet).cbz';

  bool get locked => loading || choosing || exporting;
  int? get maxWidth => lossless || width == 0 ? null : width;

  @override
  void initState() {
    super.initState();
    preview();
  }

  Future<File> sourceFile() async {
    final book = widget.source;
    final source = File(book.path);
    final info = await source.stat();
    if (info.type != FileSystemEntityType.file ||
        info.size != book.size ||
        info.modified.millisecondsSinceEpoch != book.modified) {
      throw const FormatException(
        'The original changed or moved. Scan your sources again.',
      );
    }
    return source;
  }

  Future<void> preview([int? page]) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final source = await sourceFile();
      if (!mounted) return;
      sample = await previewForTablet(
        source,
        lossless: lossless,
        maxWidth: maxWidth,
        quality: quality,
        pageIndex: page,
        cancelled: () => !mounted,
      );
    } catch (e) {
      sample = null;
      error = e is FormatException
          ? e.message
          : 'Could not preview this book. Check that it opens and contains image pages.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<String?> chooseOutput() async {
    if (!Platform.isMacOS) {
      return FilePicker.platform.saveFile(
        dialogTitle: 'Save a new tablet copy',
        fileName: outputName,
        type: FileType.custom,
        allowedExtensions: ['cbz'],
      );
    }

    // A sandboxed Save panel grants access only to the chosen file. Request
    // the folder so we can stage, verify and exclusively rename beside it.
    final name = outputName.trim();
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\x00')) {
      throw const FormatException('Enter a filename without a folder path.');
    }
    final directory = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Choose a folder for the tablet copy',
    );
    return directory == null ? null : p.join(directory, name);
  }

  Future<void> export() async {
    setState(() {
      choosing = true;
      error = null;
    });
    try {
      final path = await chooseOutput();
      if (!mounted || path == null) return;
      final destination = File(p.extension(path).isEmpty ? '$path.cbz' : path);
      if (p.extension(destination.path).toLowerCase() != '.cbz') {
        throw const FormatException('Choose a filename ending in .cbz.');
      }
      if (await FileSystemEntity.type(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const FormatException(
          'That name is already in use. Choose a new name to keep both files.',
        );
      }
      final source = await sourceFile();
      if (!mounted) return;
      setState(() {
        exporting = true;
        stopping = false;
        done = total = 0;
      });
      final approved = widget.approved;
      final includeManifest = enhanced;
      final finished = await optimizeForTablet(
        source,
        destination,
        lossless: lossless,
        maxWidth: maxWidth,
        quality: quality,
        keepSeparateCover: includeManifest,
        extraEntries: (book, pages) => tabletExportEntries(
          book,
          pages,
          includeManifest: includeManifest,
          series: approved?.series,
          issue: approved?.issue,
        ),
        cancelled: () => stopping || !mounted,
        progress: (page, count) {
          if (mounted) {
            setState(() {
              done = page;
              total = count;
            });
          }
        },
      );
      final info = await destination.stat();
      if (info.type != FileSystemEntityType.file ||
          info.size != finished.outputBytes) {
        throw const FormatException(
          'Could not confirm the saved copy. Check the destination folder.',
        );
      }
      copy = DesktopFile(
        destination.path,
        info.size,
        info.modified.millisecondsSinceEpoch,
        'Tablet copy',
      );
      result = finished;
      sample = null;
    } on TabletCancelled {
      error = 'Export stopped. Your original is unchanged.';
    } catch (e) {
      error = e is FormatException
          ? e.message
          : 'Could not save the copy. Check free space and folder access.';
    } finally {
      if (mounted) {
        setState(() {
          choosing = exporting = false;
        });
      }
    }
  }

  Widget setting(
    String label,
    int value,
    Map<int, String> options,
    ValueChanged<int> update,
  ) => DropdownButtonFormField<int>(
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: label,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    items: [
      for (final entry in options.entries)
        DropdownMenuItem(
          value: entry.key,
          child: Text(entry.value, overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: locked
        ? null
        : (next) {
            if (next == null || next == value) return;
            update(next);
            preview(sample?.pageIndex);
          },
  );

  Widget summary(int before, int after, {bool estimated = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    decoration: BoxDecoration(
      color: peach,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          estimated ? 'Estimated book size' : 'Verified copy',
          style: const TextStyle(color: muted, fontWeight: FontWeight.w600),
        ),
        Text(
          !lossless
              ? 'Some detail may be lost.'
              : after >= before
              ? 'Same image quality.'
              : estimated
              ? 'Same quality. Smaller file expected.'
              : 'Smaller file. Same image quality.',
          style: const TextStyle(
            color: plum,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 4),
        Tooltip(
          message: '$before bytes → $after bytes',
          child: Text(
            '${bookSizeLabel(before)} → ${bookSizeLabel(after)}',
            style: const TextStyle(
              color: ink,
              fontWeight: FontWeight.bold,
              fontSize: 20,
            ),
          ),
        ),
        Text(_difference(before, after)),
        if (estimated)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Based on this page. Actual size may vary.',
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ),
      ],
    ),
  );

  Widget estimate() => loading
      ? const SizedBox(
          height: 144,
          child: Center(child: Text('Updating estimate…')),
        )
      : summary(widget.source.size, sample!.estimatedBytes, estimated: true);

  Widget settings({bool showEstimate = true}) => Column(
    key: settingsKey,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (showEstimate) ...[estimate(), const SizedBox(height: 12)],
      SegmentedButton<bool>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: plum,
          selectedForegroundColor: Colors.white,
        ),
        segments: const [
          ButtonSegment(
            value: true,
            label: Text('Same image quality', textAlign: TextAlign.center),
          ),
          ButtonSegment(
            value: false,
            label: Text('More savings', textAlign: TextAlign.center),
          ),
        ],
        selected: {lossless},
        onSelectionChanged: locked
            ? null
            : (v) {
                lossless = v.single;
                preview(sample?.pageIndex);
              },
      ),
      if (lossless)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            'Pages keep their original dimensions. We check every optimized page pixel by pixel.',
            style: TextStyle(color: muted),
          ),
        )
      else ...[
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, bounds) {
            final qualityField = setting('Page quality', quality, const {
              95: 'High · 95',
              90: 'Balanced · 90',
              80: 'Small · 80',
            }, (v) => quality = v);
            final widthField = setting('Max width', width, const {
              0: 'No resize',
              2048: '2,048 px',
              1800: '1,800 px',
              1600: '1,600 px',
              1200: '1,200 px',
            }, (v) => width = v);
            if (bounds.maxWidth < 310 ||
                MediaQuery.textScalerOf(context).scale(14) > 15) {
              return Column(
                children: [
                  qualityField,
                  const SizedBox(height: 14),
                  widthField,
                ],
              );
            }
            return Row(
              children: [
                Expanded(flex: 11, child: qualityField),
                const SizedBox(width: 10),
                Expanded(flex: 10, child: widthField),
              ],
            );
          },
        ),
      ],
      const SizedBox(height: 12),
      const Text(
        'Export format',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      RadioGroup<bool>(
        groupValue: enhanced,
        onChanged: (v) {
          if (!locked && v != null) setState(() => enhanced = v);
        },
        child: Column(
          children: [
            for (final (value, title, detail) in const [
              (
                true,
                'CBZ with Mana metadata',
                'Save page order and reading direction for Mana Reader.',
              ),
              (
                false,
                'Standard CBZ',
                'Omit the Mana manifest and any separate cover file.',
              ),
            ])
              RadioListTile<bool>(
                value: value,
                enabled: !locked,
                contentPadding: EdgeInsets.zero,
                title: Text(title),
                subtitle: Text(detail),
              ),
          ],
        ),
      ),
      if (Platform.isMacOS)
        TextFormField(
          initialValue: outputName,
          enabled: !locked,
          decoration: const InputDecoration(labelText: 'Copy filename'),
          onChanged: (name) => outputName = name,
        ),
      if (!showEstimate) formatNote,
    ],
  );

  Widget editor() {
    if (sample == null) {
      if (loading) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(36),
            child: Column(
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Preparing your preview…'),
              ],
            ),
          ),
        );
      }
      return Center(
        child: TextButton.icon(
          icon: const Icon(Icons.refresh),
          label: const Text('Retry preview'),
          onPressed: preview,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final compare = _Comparison(
          key: ValueKey(sample!.pageIndex),
          sample: sample!,
          loading: loading,
          turn: locked ? null : preview,
        );
        if (bounds.maxWidth < 820 ||
            MediaQuery.textScalerOf(context).scale(14) > 17) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              estimate(),
              const SizedBox(height: 8),
              compare,
              const SizedBox(height: 18),
              settings(showEstimate: false),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: compare),
            const SizedBox(width: 24),
            SizedBox(width: 312, child: settings()),
          ],
        );
      },
    );
  }

  Widget progress() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          stopping
              ? 'Stopping export…'
              : done == 0
              ? 'Preparing the tablet copy…'
              : done == total
              ? 'Verifying the copy…'
              : 'Processing page $done of $total',
          semanticsLabel: 'Export progress, $done of $total pages',
        ),
        const SizedBox(height: 14),
        LinearProgressIndicator(
          value: total > 0 && done < total ? done / total : null,
        ),
      ],
    ),
  );

  Widget completed(TabletResult saved) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      summary(saved.originalBytes, saved.outputBytes),
      const SizedBox(height: 16),
      Text(
        '${saved.pages} pages · ${saved.converted} optimized. Your original is unchanged.',
      ),
      const SizedBox(height: 8),
      SelectableText(copy!.path, style: const TextStyle(color: muted)),
      if (saved.outputBytes > 1073741824)
        const Text('This copy exceeds the 1 GiB Wi-Fi transfer limit.'),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !exporting && !choosing,
    child: Dialog(
      insetPadding: const EdgeInsets.all(16),
      backgroundColor: cream,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: exporting || result != null ? 520 : 1080,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      result == null
                          ? 'Optimize for tablet'
                          : 'Tablet copy saved',
                      style: headline.copyWith(fontSize: 24),
                    ),
                    Tooltip(
                      message: widget.source.path,
                      child: Text(
                        widget.source.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: muted),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (exporting)
                      progress()
                    else if (result != null)
                      completed(result!)
                    else
                      editor(),
                  ],
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xff8a3816)),
                  ),
                ),
              ),
            const Divider(height: 1, color: rule),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 20),
              child: Row(
                children: [
                  if (result == null && !exporting && sample != null)
                    if (MediaQuery.sizeOf(context).width >= 900 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 17)
                      Expanded(child: formatNote)
                    else
                      IconButton(
                        tooltip: 'Quality and format',
                        icon: const Icon(Icons.tune_rounded),
                        onPressed: () => Scrollable.ensureVisible(
                          settingsKey.currentContext!,
                          duration: const Duration(milliseconds: 200),
                        ),
                      ),
                  Expanded(
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: 12,
                      children: [
                        if (exporting)
                          TextButton(
                            onPressed: stopping
                                ? null
                                : () => setState(() => stopping = true),
                            child: const Text('Stop export'),
                          )
                        else if (result != null) ...[
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Done'),
                          ),
                          if (copy!.size <= 1073741824)
                            FilledButton.icon(
                              style: actionStyle,
                              onPressed: () => Navigator.pop(context, copy),
                              icon: const Icon(Icons.wifi_rounded),
                              label: const Text('Send over Wi-Fi'),
                            ),
                        ] else ...[
                          TextButton(
                            onPressed: choosing
                                ? null
                                : () => Navigator.pop(context),
                            child: const Text('Cancel'),
                          ),
                          FilledButton.icon(
                            style: actionStyle,
                            onPressed: locked || sample == null ? null : export,
                            icon: const Icon(Icons.save_alt_rounded),
                            label: const Text('Export copy…'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Comparison extends StatefulWidget {
  const _Comparison({
    super.key,
    required this.sample,
    required this.loading,
    required this.turn,
  });
  final TabletPreview sample;
  final bool loading;
  final ValueChanged<int>? turn;

  @override
  State<_Comparison> createState() => _ComparisonState();
}

class _ComparisonState extends State<_Comparison> {
  final view = TransformationController();
  bool showTablet = true;

  @override
  void dispose() {
    view.dispose();
    super.dispose();
  }

  // Both panes share a viewport. Zoom around the current center, even after panning.
  void zoom(Size size, double ratio) {
    final scale = (view.value.getMaxScaleOnAxis() * ratio).clamp(1.0, 12.0);
    final center = size.center(Offset.zero);
    final point = view.toScene(center);
    final dx = (center.dx - point.dx * scale).clamp(
      size.width * (1 - scale),
      0.0,
    );
    final dy = (center.dy - point.dy * scale).clamp(
      size.height * (1 - scale),
      0.0,
    );
    view.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(dx, dy, 0);
  }

  Widget pane(bool tablet, Size size) {
    final sample = widget.sample;
    final label = tablet ? 'Tablet copy' : 'Original';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '$label · ${bookSizeLabel(tablet ? sample.outputBytes : sample.originalBytes)}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
            color: const Color(0xffeee9e4),
            child: SizedBox(
              height: size.height,
              child: InteractiveViewer(
                transformationController: view,
                maxScale: 12,
                child: Image.memory(
                  tablet ? sample.optimized : sample.original,
                  fit: BoxFit.contain,
                  semanticLabel: '$label page ${sample.pageIndex + 1}',
                  errorBuilder: (_, _, _) =>
                      const Center(child: Text('Page unavailable')),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final sample = widget.sample;
      final page = sample.pageIndex;
      final narrow =
          bounds.maxWidth < 440 ||
          MediaQuery.textScalerOf(context).scale(14) > 17;
      final size = Size(
        narrow ? bounds.maxWidth : (bounds.maxWidth - 12) / 2,
        (MediaQuery.sizeOf(context).height * .52).clamp(240.0, 460.0),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Previous page',
                    onPressed: widget.turn == null || page == 0
                        ? null
                        : () => widget.turn!(page - 1),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Flexible(child: Text('Page ${page + 1} of ${sample.pages}')),
                  IconButton(
                    tooltip: 'Next page',
                    onPressed: widget.turn == null || page + 1 >= sample.pages
                        ? null
                        : () => widget.turn!(page + 1),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Zoom out',
                    onPressed: () => zoom(size, .5),
                    icon: const Icon(Icons.zoom_out_rounded),
                  ),
                  TextButton(
                    onPressed: () => view.value = Matrix4.identity(),
                    child: const Text('Fit'),
                  ),
                  IconButton(
                    tooltip: 'Zoom in',
                    onPressed: () => zoom(size, 2),
                    icon: const Icon(Icons.zoom_in_rounded),
                  ),
                ],
              ),
            ],
          ),
          if (narrow) ...[
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Original')),
                ButtonSegment(value: true, label: Text('Tablet')),
              ],
              selected: {showTablet},
              showSelectedIcon: false,
              onSelectionChanged: (v) => setState(() => showTablet = v.single),
            ),
            const SizedBox(height: 8),
          ],
          if (widget.loading)
            const LinearProgressIndicator()
          else
            const SizedBox(height: 4),
          Opacity(
            opacity: widget.loading ? .45 : 1,
            child: narrow
                ? pane(showTablet, size)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: pane(false, size)),
                      const SizedBox(width: 12),
                      Expanded(child: pane(true, size)),
                    ],
                  ),
          ),
          const SizedBox(height: 8),
          Text(
            sample.outputBytes == sample.originalBytes
                ? 'This page keeps its original image. Try another page to compare.'
                : narrow
                ? 'Zoom and drag, then switch views to compare the same detail.'
                : 'Zoom and drag either page to compare the same detail.',
            style: const TextStyle(color: muted),
          ),
        ],
      );
    },
  );
}
