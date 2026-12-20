part of 'wifi_sync.dart';

extension WifiStorage on ReaderLink {
  List<Book> get downloadedCopies =>
      shelf.books
          .where((b) => pc != null && b.data['wifiOwner'] == pc && !b.linked)
          .toList()
        ..sort((a, b) => bytesFor(b).compareTo(bytesFor(a)));

  int bytesFor(Book b) => b.data['wifiBytes'] as int? ?? 0;

  // Only offer to free space if the book is still shared, its last synced
  // reading state is intact and no decision or delivery is outstanding.
  Set<Book> get removableCopies {
    final safe = <Book>{};
    final blocked = <Book>{};
    for (final item in catalog) {
      final book = local(item);
      if (book == null ||
          book.reading ||
          book.linked ||
          book.data['wifiOwner'] != pc ||
          pc == null) {
        continue;
      }
      final rev = _history[item.id]?['rev'];
      if (conflicts.containsKey(item.id) ||
          item.ticket != null ||
          _queue.contains(item.id) ||
          rev == null ||
          rev != revisionOf(readingState(book))) {
        blocked.add(book);
      } else {
        safe.add(book);
      }
    }
    return safe.difference(blocked);
  }

  Future<int> freeCopies(Iterable<Book> selected) async {
    if (busy || closed || pc == null) return 0;
    busy = true;
    final generation = _generation;
    final allowed = removableCopies;
    final batch = selected.toSet();
    var count = 0;
    changed('Removing offline copies…');
    try {
      for (final book in batch) {
        if (closed || generation != _generation) break;
        if (!allowed.contains(book) ||
            !shelf.books.contains(book) ||
            book.reading ||
            book.linked ||
            book.data['wifiOwner'] != pc) {
          continue;
        }
        try {
          await shelf.remove(book);
          _copies.remove(p.basename(book.dir.path));
          count++;
        } on FileSystemException {
          continue;
        }
      }
    } finally {
      busy = false;
      catalogVersion++;
      if (!closed) {
        refreshLibrary?.call();
        record(
          count == batch.length
              ? 'Removed $count offline ${count == 1 ? "copy" : "copies"}.'
              : 'Removed $count of ${batch.length}. Sync again before removing the rest.',
          warning: count != batch.length,
        );
      }
    }
    return count;
  }
}
