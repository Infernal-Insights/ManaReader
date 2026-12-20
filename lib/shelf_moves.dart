part of 'catalog.dart';

// A separate root keeps every reader feature scoped to the open shelf, even
// for older builds which scan the main library's immediate children on disk.
extension ShelfMoves on Shelf {
  Set<String> otherEntryIds() => isPrivate
      ? _main!.books.map((b) => p.basename(b.dir.path)).toSet()
      : privateEntryIds();

  Directory get otherRoot => _main?.root ?? privateRoot;

  Shelf loadPrivateLibrary() {
    if (isPrivate) throw StateError('Already in the private library.');
    return Shelf._private(this)..load();
  }

  bool _privateEntry(String id) =>
      Directory(p.join(privateRoot.path, id)).existsSync();

  bool _otherCopy(String id) => isPrivate
      ? Directory(p.join(_main!.root.path, id)).existsSync()
      : _privateEntry(id);

  // No titles or metadata are needed for cross-library duplicate checks.
  Set<String> privateEntryIds() {
    final dir = privateRoot;
    if (!dir.existsSync()) return {};
    return {
      for (final entry
          in dir.listSync(followLinks: false).whereType<Directory>())
        if (Shelf._bookId.hasMatch(p.basename(entry.path)))
          p.basename(entry.path),
    };
  }

  Future<void> _prepareDestination(String id) async {
    if (_removedIds.contains(id)) {
      await _finishCleanup(id);
      await _clearRemoved(id);
    }
    if (FileSystemEntity.typeSync(p.join(root.path, id), followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException('A library entry already exists.');
    }
  }

  // Each rename moves only app-owned data on the same volume. A linked
  // original is never opened, copied, moved or deleted by this operation.
  Future<List<Book>> moveBooksTo(Shelf target, Iterable<Book> selection) {
    final main = _main ?? this;
    final hidden = isPrivate ? this : target;
    if (target == this ||
        !identical(hidden._main, main) ||
        target.isPrivate == isPrivate) {
      throw ArgumentError('Choose the other library on this device.');
    }
    final batch = selection.toSet();
    return main._mutate(
      () => hidden._mutate(() async {
        final failures = <Book>[];
        final moved = <Book, Book>{};
        final current = books.toSet();
        final known = target.books.map((b) => p.basename(b.dir.path)).toSet();
        // When restoring a link, publish its index entry before the rename.
        // Until the folder moves, public loading ignores that entry. This
        // leaves a usable record on either side of an interrupted restore.
        if (isPrivate && batch.any((b) => b.linked)) {
          try {
            await main._writeLinks([
              ...main.books,
              for (final b in batch)
                if (current.contains(b) &&
                    b.linked &&
                    !known.contains(_ownedId(b)))
                  b,
            ]);
          } catch (_) {
            return batch.toList();
          }
        }
        for (final b in batch) {
          try {
            final id = _ownedId(b);
            if (!current.contains(b) ||
                b._removed ||
                known.contains(id) ||
                _removalMarker(id).existsSync() ||
                FileSystemEntity.isLinkSync(b.dir.path) ||
                (b.linked && main._brokenIndex)) {
              throw const FormatException('Book unavailable.');
            }
            await target._prepareDestination(id);
            await b.waitForCover();
            // A link can still be unindexed when selected from a large folder.
            if (b.linked) b.save();
            final dest = Directory(p.join(target.root.path, id));
            final next = Book(dest, Map<String, dynamic>.of(b.data));
            await retrySharingViolation(() => b.dir.rename(dest.path));
            b._removed = true;
            moved[b] = next;
            known.add(id);
          } catch (_) {
            failures.add(b);
          }
        }
        final links = moved.keys.where((b) => b.linked).toList();
        if (links.isNotEmpty && !isPrivate) {
          try {
            await main._writeLinks([
              for (final book in main.books)
                if (!moved.containsKey(book)) book,
            ]);
          } catch (_) {
            // Revert the link moves if we cannot publish the new public index.
            for (final b in links) {
              final next = moved[b]!;
              try {
                await retrySharingViolation(() => next.dir.rename(b.dir.path));
                b._removed = false;
                moved.remove(b);
                failures.add(b);
              } on FileSystemException {
                // The only surviving cache stays on the destination shelf.
                failures.add(b);
              }
            }
          }
        }
        books.removeWhere(moved.containsKey);
        target.books.insertAll(0, moved.values);
        if (isPrivate && failures.any((b) => b.linked)) {
          await main._writeLinks(main.books);
        }
        return failures;
      }),
    );
  }
}
