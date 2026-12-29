# Mana book format version 1

A Mana book is a single ZIP archive with a .cbz extension. It carries a [Readium
Divina](https://readium.org/webpub-manifest/profiles/divina) manifest and
independent bitmap pages. The same format is used on Windows, iOS, Android, and
Fire tablets.

## Archive contents

| Entry | Purpose |
| --- | --- |
| mana-format | Root entry. ASCII text containing version 1 followed by a newline. |
| manifest.json | Root UTF-8 JSON document. The manifest defines reading order and book metadata. |
| ComicInfo.xml | Optional metadata for CBZ readers. Mana Server retains existing ComicInfo bytes and can generate basic metadata when the source lacks it. |
| pages/00001.png | Example image entry. Mana Server uses zero-padded names in reading order so conventional CBZ readers can sort the same pages. |

JPEG (.jpg or .jpeg), PNG, WebP, GIF, and BMP are valid page types. WebP is
recommended for optimized copies. A separate cover may be declared as a local
image resource, or a page may have the cover role. An ordinary CBZ export
contains the reading pages and ComicInfo.

ZIP entries use Store or Deflate and have valid CRC-32 and sizes. Page and
cover paths are unique, case-sensitive UTF-8 names. Receivers reject
case-insensitive name collisions, path traversal, links out of the package,
duplicate paths in the reading order, encrypted entries, and invalid references.
A page or cover has a 64 MiB uncompressed-byte limit and a 64 Mi-pixel decode
limit with a maximum source dimension of 65,535 pixels. A manifest can contain
up to 20,000 pages and occupy up to 2 MiB before ZIP compression.

## Manifest

Include both conformance URLs shown below. Metadata includes a nonempty title
and stable edition identifier. Every reading-order entry has a nonempty ID
unique within that edition. Exporters preserve edition and page IDs when making
another rendition. Mana Server derives the edition ID from the source archive
SHA-256 when it imports a book with no edition identifier, and assigns page IDs
from the source reading order.

Use relative URI paths with percent encoding for individual path segments. The
filename extension and declared image media type must agree. Positive pixel
dimensions are recommended. Version 1 carries reading direction, the optional
scrolled layout, and page-placement hints. Mana Reader uses a vertical strip for
scrolled books and paginated navigation otherwise. Placement hints can be used by
readers that support facing pages.

The optional URI-named issue property carries a display label such as
“Vol. 2” or “Ch. 7”. A Divina series position can express a numeric issue.
Readers can ignore optional metadata they do not use. Personal reading progress,
ratings, and bookmarks belong in the reading app's library. Readers can use the
edition and page IDs when matching progress between renditions.

Example manifest for a right-to-left book.

```json
{
  "@context": "https://readium.org/webpub-manifest/context.jsonld",
  "metadata": {
    "title": "Example Volume",
    "identifier": "urn:uuid:935daa24-4fc6-49e2-8e97-19a0a7fd36bf",
    "conformsTo": [
      "https://readium.org/webpub-manifest/profiles/divina",
      "https://github.com/Infernal-Insights/ManaReader/blob/main/docs/mana-book-format.md"
    ],
    "readingProgression": "rtl",
    "belongsTo": {"series": {"name": "Example Series", "position": 2}}
  },
  "readingOrder": [
    {
      "id": "page-1",
      "href": "pages/00001.png",
      "type": "image/png",
      "width": 1600,
      "height": 2400,
      "rel": "cover"
    },
    {
      "id": "page-2",
      "href": "pages/00002.webp",
      "type": "image/webp",
      "width": 1600,
      "height": 2400
    }
  ]
}
```

## Detecting the format

A reader treats the root marker as a version declaration. Upon recognizing it,
the reader validates the manifest and reports unsupported versions, missing
pages, or damaged entries. Mana Reader also reads unmarked Divina manifests in
ZIP and CBZ books. Ordinary archives use natural filename order when no
recognized manifest is present. Resources resolve locally inside the archive.
