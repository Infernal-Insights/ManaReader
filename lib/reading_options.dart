part of 'reader.dart';

class ReadingOptions {
  ReadingOptions(this.book);
  final Book book;
  bool get text =>
      book.data['externalPages'] == true ||
      book.format == 'TXT' ||
      book.format == 'EPUB' ||
      book.textAt(book.index) != null;
  bool get scroll => mode == 'Scroll';
  String mode = 'Auto', theme = 'Paper';
  bool fitWidth = false, volume = false, shift = false, trim = false;
  double size = 21, height = 1.6;
  File get file => File(p.join(book.dir.parent.path, '.reading.json'));
  String get series => keyFor(book.series);
  Map<String, dynamic> defaults = {};
  void load() {
    try {
      if (file.existsSync()) {
        defaults = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      }
    } catch (_) {
      defaults = {};
    }
    final group = defaults['series']?[series];
    final layout = book.data['view'] ?? group;
    if (!text && layout is Map) {
      mode = layout['mode'] ?? 'Auto';
      fitWidth = layout['width'] == true;
      trim = layout['trim'] == true;
    } else if (book.scrolled) {
      mode = 'Scroll';
    }
    if (group is Map &&
        group['rtl'] is bool &&
        book.data['directionOverride'] != true &&
        book.data['view'] == null) {
      book.data['rtl'] = group['rtl'];
    }
    shift = book.data['shift'] == true;
    volume = defaults['volume'] == true;
    size = (defaults['size'] as num? ?? 21).toDouble().clamp(14, 36);
    height = (defaults['height'] as num? ?? 1.6).toDouble().clamp(1.1, 2.1);
    theme = defaults['theme'] ?? 'Paper';
  }

  void save({required bool applySeries, required bool rtl}) {
    final next = {'mode': mode, 'width': fitWidth, 'trim': trim, 'rtl': rtl};
    // Another series may have synced since this book was opened.
    final current = SeriesLayouts(book.dir.parent);
    defaults = current.defaults;
    defaults.addAll({
      'size': size,
      'height': height,
      'theme': theme,
      'volume': volume,
    });
    if (applySeries && series.isNotEmpty) {
      (defaults['series'] ??= <String, dynamic>{})[series] = next;
    }
    current.save();
    if (applySeries && series.isNotEmpty) {
      book.data.remove('view');
      book.data.remove('directionOverride');
    } else {
      book.data['view'] = next;
      book.data['directionOverride'] = true;
    }
    book.data.addAll({'rtl': rtl, 'shift': shift});
    book.save();
  }
}

Future<void> _showOptions(_ReaderState reader) async {
  final s = reader.settings;
  final temp = ReadingOptions(reader.book)..load();
  var rtl = reader.book.rtl, series = false;
  double? light = reader.dim;
  final ok = await showModalBottomSheet<bool>(
    context: reader.context,
    useRootNavigator: false,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: night,
    builder: (context) => StatefulBuilder(
      builder: (context, change) {
        Widget choices(
          String label,
          List<String> items,
          String selected,
          ValueChanged<String> pick,
        ) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: ice, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final entry in items)
                  ChoiceChip(
                    label: Text(entry),
                    selected: selected == entry,
                    onSelected: (_) => change(() => pick(entry)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        );
        Widget toggle(String name, bool value, ValueChanged<bool> update) =>
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(name),
              value: value,
              onChanged: (v) => change(() => update(v)),
            );
        return Theme(
          data: _readingTheme,
          child: Material(
            color: night,
            child: SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .9,
                  maxWidth: 640,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              s.text ? 'Text settings' : 'Reading view',
                              style: headline.copyWith(
                                fontSize: 23,
                                color: paper,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('Apply'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (!s.text) ...[
                        choices(
                          'Layout',
                          ['Auto', 'One page', 'Two pages', 'Scroll'],
                          temp.mode,
                          (v) => temp.mode = v,
                        ),
                        if (temp.mode != 'Scroll') ...[
                          choices(
                            'Direction',
                            ['Left to right', 'Right to left'],
                            rtl ? 'Right to left' : 'Left to right',
                            (v) => rtl = v == 'Right to left',
                          ),
                          if (temp.mode != 'Two pages')
                            choices(
                              'Page size',
                              ['Fit page', 'Fit width'],
                              temp.fitWidth ? 'Fit width' : 'Fit page',
                              (v) => temp.fitWidth = v == 'Fit width',
                            ),
                          if (temp.mode == 'Two pages' ||
                              (temp.mode == 'Auto' && reader.paired))
                            toggle(
                              'Shift pairing',
                              temp.shift,
                              (v) => temp.shift = v,
                            ),
                          toggle(
                            'Trim blank borders',
                            temp.trim,
                            (v) => temp.trim = v,
                          ),
                        ],
                        if (temp.series.isNotEmpty)
                          toggle(
                            'Use for this series',
                            series,
                            (v) => series = v,
                          ),
                      ] else ...[
                        choices(
                          'Theme',
                          ['Paper', 'Warm', 'Dark'],
                          temp.theme,
                          (v) => temp.theme = v,
                        ),
                        Container(
                          padding: const EdgeInsets.all(14),
                          color: _paper(temp.theme),
                          child: Text(
                            'A quiet afternoon, one more chapter.',
                            style: headline.copyWith(
                              fontSize: temp.size,
                              height: temp.height,
                              color: temp.theme == 'Dark' ? ice : ink,
                            ),
                          ),
                        ),
                        Text('Text size · ${temp.size.round()}'),
                        Slider(
                          value: temp.size,
                          min: 14,
                          max: 36,
                          divisions: 22,
                          onChanged: (v) => change(() => temp.size = v),
                        ),
                        Text(
                          'Line spacing · ${temp.height.toStringAsFixed(1)}',
                        ),
                        Slider(
                          value: temp.height,
                          min: 1.1,
                          max: 2.1,
                          divisions: 10,
                          onChanged: (v) => change(() => temp.height = v),
                        ),
                      ],
                      if (Platform.isAndroid)
                        toggle(
                          'Turn pages with volume buttons',
                          temp.volume,
                          (v) => temp.volume = v,
                        ),
                      Row(
                        children: [
                          const Expanded(child: Text('Reading brightness')),
                          TextButton(
                            onPressed: () => change(() => light = null),
                            child: Text(
                              light == null ? 'Device default' : 'Reset',
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        min: .12,
                        value: light ?? 1,
                        onChanged: (v) => change(() => light = v),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.bookmarks_outlined),
                        label: const Text('Pages, chapters & bookmarks'),
                        onPressed: () {
                          Navigator.pop(context);
                          _navigate(reader);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
  if (ok != true || !reader.mounted) return;
  try {
    temp.save(applySeries: series, rtl: rtl);
    reader.settings = temp;
    reader.dim = light;
    reader.updateSettings();
  } on FileSystemException {
    ScaffoldMessenger.of(reader.context).showSnackBar(
      const SnackBar(
        content: Text('Couldn’t save your reading settings. Check free space.'),
      ),
    );
  }
}

Color _paper(String theme) => switch (theme) {
  'Dark' => night,
  'Warm' => const Color(0xfffff1d8),
  _ => canvas,
};

class _TouchGuide extends StatelessWidget {
  const _TouchGuide(this.reader);
  final _ReaderState reader;
  @override
  Widget build(BuildContext context) {
    final rtl = reader.book.rtl;
    Widget zone(String text, IconData icon, {bool side = false}) => Container(
      alignment: Alignment.center,
      margin: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: night.withValues(alpha: .73),
        border: Border.all(color: mint.withValues(alpha: .5)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Flex(
            mainAxisSize: MainAxisSize.min,
            direction: side ? Axis.vertical : Axis.horizontal,
            children: [
              Icon(icon, color: mint, size: 24),
              const SizedBox(height: 8, width: 8),
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: paper,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: Column(
            children: [
              Expanded(
                child: zone('Show title & Back', Icons.arrow_back_rounded),
              ),
              Expanded(
                flex: 7,
                child: Row(
                  children: [
                    if (!reader.scroll)
                      Expanded(
                        child: zone(
                          rtl ? 'Next' : 'Previous',
                          Icons.chevron_left,
                          side: true,
                        ),
                      ),
                    Expanded(
                      flex: 2,
                      child: zone(
                        reader.scroll
                            ? 'Scroll to read\nTap for controls'
                            : 'Show or hide\ncontrols',
                        Icons.touch_app_outlined,
                        side: true,
                      ),
                    ),
                    if (!reader.scroll)
                      Expanded(
                        child: zone(
                          rtl ? 'Previous' : 'Next',
                          Icons.chevron_right,
                          side: true,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(child: zone('Drag to seek', Icons.swap_horiz)),
            ],
          ),
        ),
        Align(
          alignment: const Alignment(0, .58),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: FilledButton(
              onPressed: reader.dismissGuide,
              child: const Text('Got it'),
            ),
          ),
        ),
      ],
    );
  }
}
