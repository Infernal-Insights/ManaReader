import 'dart:convert';
import 'dart:io';

import 'library.dart';

enum Access { public, private, paused }

const sourceNames = {
  'books': 'Library',
  'private': 'Private library',
  'downloads': 'Downloads',
  'private-downloads': 'Private downloads',
};

String validName(Object? value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 80 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    throw const FormatException('Invalid device name.');
  }
  return value.trim();
}

typedef _ReaderAccess = ({
  String name,
  bool private,
  bool paused,
  Set<String>? paths,
});

/// A restrictive ancestor always wins. In particular a public watch never
/// grants private delivery and no child can publish a private mount.
class Sharing {
  Sharing(this.file) {
    if (!file.existsSync()) return;
    final data = jsonDecode(file.readAsStringSync()) as Json;
    if (data['version'] != 1) throw const FormatException();
    _openPairing = data['openPairing'] == true;
    for (final entry in (data['rules'] as Json).entries) {
      final rule = Access.values.byName(entry.value);
      if (rule == Access.public) throw const FormatException();
      _rules[entry.key] = rule;
    }
    for (final entry in (data['devices'] as Json).entries) {
      final value = entry.value as Json;
      final paths = (value['privateFolders'] as List?)?.cast<String>().toSet();
      if (paths != null && paths.isEmpty) throw const FormatException();
      _devices[entry.key] = (
        name: validName(value['name']),
        private: paths != null || (value['private'] as bool),
        paths: paths,
        paused: value['paused'] as bool,
      );
    }
  }

  final File file;
  final _rules = <String, Access>{};
  final _devices = <String, _ReaderAccess>{};
  Map<String, Volume> all = {};
  final visible = <String, Volume>{};
  final hidden = <String, Volume>{};
  final folders = <String, Json>{};
  Set<String> _folders = {};
  int revision = 0;
  bool _openPairing = false;
  bool get openPairing => _openPairing;

  void setOpenPairing(bool value) {
    if (value == _openPairing) return;
    final previous = _openPairing;
    _openPairing = value;
    try {
      _save();
    } catch (_) {
      _openPairing = previous;
      rethrow;
    }
    revision++;
  }

  void _save() {
    saveJson(file, {
      'version': 1,
      'openPairing': _openPairing,
      'rules': _rules.map((path, rule) => MapEntry(path, rule.name)),
      'devices': _devices.map(
        (id, d) => MapEntry(id, {
          'name': d.name,
          // Older servers only understand all-or-nothing access. They must
          // deny restricted grants rather than publish the entire collection.
          'private': d.private && d.paths == null,
          if (d.paths != null) 'privateFolders': d.paths!.toList()..sort(),
          'paused': d.paused,
        }),
      ),
    });
  }

  String name(String id) =>
      _devices[id]?.name ?? 'Reader ${id.substring(0, 6).toUpperCase()}';
  bool isPaused(String id) => _devices[id]?.paused == true;
  bool sendsPrivate(String id) => _devices[id]?.private == true;

  List<String>? privateFolders(String id) => _devices[id]?.paths?.toList();

  bool canDeliver(String id, Volume book) {
    final grant = _devices[id];
    if (grant == null ||
        !grant.private ||
        grant.paused ||
        !hidden.containsKey(book.id)) {
      return false;
    }
    final paths = grant.paths;
    if (paths == null) return true;
    String? path = book.folder;
    while (path != null) {
      final node = folders[path];
      if (node == null || node['scope'] != 'private') return false;
      if (paths.contains(path)) return true;
      path = node['parent'] as String?;
    }
    return false;
  }

  void update(
    String id, {
    String? label,
    bool private = false,
    List<String>? privateFolders,
    bool paused = false,
  }) {
    final old = _devices[id];
    if (label == null) {
      if (old == null) return;
      _devices.remove(id);
    } else {
      final paths = private ? privateFolders?.toSet() : null;
      if (paths != null &&
          (paths.isEmpty ||
              paths.any(
                (path) =>
                    folders[path]?['scope'] != 'private' &&
                    old?.paths?.contains(path) != true,
              ))) {
        throw const FormatException('Choose at least one private folder.');
      }
      _devices[id] = (
        name: validName(label),
        private: private,
        paused: paused,
        paths: paths,
      );
    }
    try {
      _save();
    } catch (_) {
      if (old == null) {
        _devices.remove(id);
      } else {
        _devices[id] = old;
      }
      rethrow;
    }
    revision++;
  }

  void index(ScanResult scan) {
    for (final e in scan.books.entries) {
      e.value.digest = all[e.key]?.digest;
    }
    _folders = scan.folders;
    all = scan.books;
    _refresh();
  }

  void setFolder(String key, String scope) {
    final node = folders[key];
    if (node == null) throw const FormatException('Scan the library again.');
    final access = Access.values.byName(scope);
    // A private child rule survives a change to the parent's visibility.
    if (access == Access.public && node['inherited'] != 'public') {
      throw const FormatException('The parent restricts access.');
    }
    final old = _rules[key];
    if (access == Access.public) {
      _rules.remove(key);
    } else {
      _rules[key] = access;
    }
    try {
      _save();
    } catch (_) {
      if (old == null) {
        _rules.remove(key);
      } else {
        _rules[key] = old;
      }
      rethrow;
    }
    _refresh();
  }

  void _refresh() {
    visible.clear();
    hidden.clear();
    folders.clear();
    // Parents precede children even when directory enumeration order changes.
    for (final path in _folders.toList()..sort()) {
      final pos = path.lastIndexOf('/');
      final parent = pos < 0 ? null : path.substring(0, pos);
      final inherited = parent == null
          ? (path == 'private' || path == 'private-downloads'
                ? Access.private
                : Access.public)
          : Access.values.byName(folders[parent]!['scope']);
      final rule = _rules[path];
      final effective = inherited == Access.paused || rule == Access.paused
          ? Access.paused
          : inherited == Access.private
          ? Access.private
          : rule ?? Access.public;
      folders[path] = {
        'path': path,
        'parent': parent,
        'name': parent == null ? sourceNames[path] : path.substring(pos + 1),
        'inherited': inherited.name,
        'scope': effective.name,
        'rule': rule?.name,
        'total': 0,
        'public': 0,
        'private': 0,
        'paused': 0,
        'children': 0,
      };
      if (parent != null) folders[parent]!['children']++;
    }
    for (final book in all.values) {
      final folder = folders[book.folder]!;
      final scope = folder['scope'];
      if (scope == 'public') visible[book.id] = book;
      if (scope == 'private') hidden[book.id] = book;
      folder['total']++;
      folder[scope]++;
    }
    for (final node in folders.values.toList().reversed) {
      final parent = folders[node['parent']];
      if (parent == null) continue;
      for (final key in ['total', 'private', 'public', 'paused']) {
        parent[key] += node[key];
      }
    }
    revision++;
  }
}
