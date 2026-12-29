# Mana Server core

This package runs on the Dart VM without Flutter. Both desktop clients use it
through the existing Mana Reader imports. A headless program can import
`package:mana_core/mana_core.dart` directly.

- `discover` returns metadata for nonempty, supported files and skipped folder
  paths. It skips links found while walking the tree and can exclude the local
  library directory. It does no page decoding. Run it in an isolate for large
  collections.
- `identify` combines a filename, optional ComicInfo XML and an optional Mana
  manifest. The existing path, size and modification time stamp remains the
  local key for title approvals. It is not a cross-device book ID.
- `scanComic` and `extract` handle local ZIP and CBZ books. Preserve the
  manifest when present and use bounded extraction for its entries. The
  formats library also handles alternate comic archives, EPUB and text.

A host application owns file permissions, trusted source selection, scheduling,
PDF rendering, image decoding and persistence. This package does not start a
network service.

Run `dart pub get`, `dart analyze lib test` and `dart test` from this directory.
