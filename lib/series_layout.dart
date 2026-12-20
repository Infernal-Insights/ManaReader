import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

// Only share values controlled by "Use for this series". Hardware controls,
// brightness, text appearance and book-specific exceptions stay local.
typedef SeriesLayout = Map<String, dynamic>;

SeriesLayout? checkedLayout(Object? raw) {
  if (raw == null) return null;
  if (raw case {
    'mode': String mode,
    'width': bool width,
    'trim': bool trim,
    'rtl': bool rtl,
  } when const {'Auto', 'One page', 'Two pages', 'Scroll'}.contains(mode)) {
    return {'mode': mode, 'width': width, 'trim': trim, 'rtl': rtl};
  }
  throw const FormatException('Unsupported series layout.');
}

class SeriesLayouts {
  SeriesLayouts(Directory root)
    : file = File(p.join(root.path, '.reading.json')) {
    final raw = file.existsSync()
        ? jsonDecode(file.readAsStringSync())
        : <String, dynamic>{};
    if (raw is! Map<String, dynamic> ||
        (raw['series'] != null && raw['series'] is! Map)) {
      throw const FormatException('Invalid series settings.');
    }
    defaults = raw;
  }
  final File file;
  late final Map<String, dynamic> defaults;
  SeriesLayout? get(String series) =>
      checkedLayout(defaults['series']?[series]);
  void set(String series, SeriesLayout view) {
    if (series.isEmpty) throw const FormatException();
    (defaults['series'] ??= <String, dynamic>{})[series] = checkedLayout(view);
    save();
  }

  void save() {
    final tmp = File('${file.path}.new');
    tmp.writeAsStringSync(jsonEncode(defaults), flush: true);
    tmp.renameSync(file.path);
  }
}
