import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'catalog.dart';
import 'manager.dart';

void _notice(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

enum ShelfUpdate { shelfOnly, both }

/// Null cancels the entire change. Validate after the dialog, since the
/// source can disappear while the user decides which title to keep.
Future<ShelfUpdate?> confirmShelfUpdate(
  BuildContext context,
  Manager manager,
  DesktopFile file,
  Book? linked,
  Labels proposal, {
  bool preserveIssue = false,
}) async {
  final current = manager.label(file);
  final before = linked == null
      ? null
      : (series: linked.series, issue: linked.issue);
  var update = linked == null ? ShelfUpdate.shelfOnly : ShelfUpdate.both;
  if (before != null &&
      (preserveIssue
          ? before.series != proposal.series && before.series != current.series
          : before != proposal && before != current)) {
    final decision = await showDialog<ShelfUpdate>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Update the linked book too?'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This book has a different title in Mana Reader.'),
            const SizedBox(height: 14),
            Text('In Reader  ·  ${displayTitle(before.series, before.issue)}'),
            const SizedBox(height: 8),
            Text(
              'New title  ·  ${displayTitle(proposal.series, preserveIssue ? before.issue : proposal.issue)}',
            ),
            const SizedBox(height: 14),
            const Text(
              'Either choice keeps your reading progress, rating and original file.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(c, ShelfUpdate.shelfOnly),
            child: const Text('Mana Server only'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ShelfUpdate.both),
            child: const Text('Update both'),
          ),
        ],
      ),
    );
    if (decision == null || !context.mounted) return null;
    update = decision;
  }

  if (p.isAbsolute(file.path)) {
    FileStat? stat;
    try {
      stat = await File(file.path).stat();
    } on FileSystemException {
      // A disconnected or inaccessible drive also invalidates this save.
    }
    if (!context.mounted || manager.closed) return null;
    if (stat == null ||
        stat.type != FileSystemEntityType.file ||
        stat.size != file.size ||
        stat.modified.millisecondsSinceEpoch != file.modified) {
      _notice(
        context,
        'This file changed or is unavailable. Scan again before saving.',
      );
      return null;
    }
  }
  if (!manager.files.any((f) => f.stamp == file.stamp) ||
      manager.label(file) != current ||
      (update == ShelfUpdate.both &&
          linked != null &&
          (series: linked.series, issue: linked.issue) != before)) {
    _notice(
      context,
      'The book changed. Check the current title and try again.',
    );
    return null;
  }
  return update;
}

/// A watched file and a linked book share a path. A local library copy, even one
/// with exactly the same name, is independent.
Future<bool> approveShelfTitle(
  BuildContext context,
  Manager manager,
  Shelf shelf,
  DesktopFile file,
  Labels proposal,
) async {
  final linked = shelf.books
      .where((b) => b.linked && p.equals(file.path, b.path))
      .firstOrNull;
  final before = linked == null
      ? null
      : (series: linked.series, issue: linked.issue);
  final update = await confirmShelfUpdate(
    context,
    manager,
    file,
    linked,
    proposal,
  );
  if (update == null || !context.mounted) return false;
  try {
    manager.resolve(file, proposal);
  } on FileSystemException {
    _notice(
      context,
      'Could not save your title. Check library access and try again.',
    );
    return false;
  }
  if (update == ShelfUpdate.both &&
      linked != null &&
      before != null &&
      before != proposal) {
    try {
      await shelf.applyLinkedTitle(linked, before, proposal);
      if (context.mounted) {
        _notice(context, 'Title updated in Mana Server and Mana Reader.');
      }
    } on FileSystemException {
      if (context.mounted) {
        _notice(
          context,
          'Saved in Mana Server. Could not update the linked book in Mana Reader.',
        );
      }
    }
  }
  return true;
}
