# Mana Reader and Mana Server • Tablet Preview 12

This is a local test build for Windows and Android. The Android preview uses a separate package from the store app. It can update a previous format or private-library preview. Windows uses your existing Mana Reader library. For a clean test, use a separate Windows user account or a test library you have backed up. The reader works without a PC, a sign-in or a hosted library.

## Try it in ten minutes

1. Open **Windows → mana_reader.exe**. If you downloaded the ZIP, extract the entire folder first. On the tablet, open **Mana Reader Preview**. Choose **Add books** to open one of your books.
2. Dismiss the touch guide. Tap the center to hide the controls. Tap near the very top to reveal Back, then tap the center for the full controls. A tap along the bottom does nothing. Drag horizontally along the bottom to preview a page. Release to jump. The return button lasts six seconds.
3. Double-tap a detail to zoom in and again to reset. Open **View settings** to change direction and try one page, two pages, automatic pairing or vertical scrolling. Choose **Use for this series** to carry the layout into the next volume. On Android, try volume-button turns and the reading brightness adjustment. On ebooks, use **Text settings** for text size, spacing and paper color.
4. Tap the page counter for thumbnails, chapters, bookmarks and a page jump. Chapter choices depend on the book. Automatic pairing requires a landscape window at least 960 logical pixels wide. The first page and wide pages stay single. Use the manual pairing adjustment when an edition has an extra title page.
5. In the library, choose **Sort books** for cover size and collections. Try **Favorites**, **Bookmarked**, **Recently added**, **Four stars & up**, **Unread series**, **Completed series** and **New volumes to read**. The recent filter covers 30 days. Open a series on a wide window to see its volumes beside the series list.

## Send a book and bring your progress back

1. In Windows, go to **Mana Server → Connections → Watched folders** and choose a test folder. In **Files**, choose a book and **Add to Mana Reader** on the PC. That last step gives the PC a reading record for progress sync. You can send files without keeping a PC reading record.
2. On the same trusted network, open **Receive over Wi-Fi** on the tablet. Use **Send to device** on the PC. Enter the tablet's HTTPS address and temporary code. Verify that the two screens show the same three groups of four characters. If they differ, cancel the session.
3. For a matching main-library book, turn on **Sync reading progress** at both ends before sending. Read a few pages on the tablet. Send the same book again with sync enabled. A matching file reuses the existing copy. If both sides have reading progress and disagree, choose which position, completion, favorite and rating to keep. Cancel to leave that conflict unresolved.
4. Sync combines bookmarks, genres, subgenres and custom categories. Removing a label or bookmark from only one device can bring it back on the next merge. Over-limit merges fail without dropping entries. Saved page translations flow from the PC to the tablet. The tablet keeps its own display preferences.

The encrypted connection lasts one receiving session. Each new session uses a fresh certificate and verification number. Sending again skips completed identical files but restarts an interrupted file. Browser compatibility mode uses unencrypted HTTP and is limited to ordinary book uploads. Never use it for private books.

### Private books

Set up a private library PIN on both devices. In Mana Server, mark a book or its containing folder private, then send it from the unlocked private collection. Private routing uses an encrypted connection and requires the receiving library to be configured. Re-sending an identical public copy as private moves that copy into the private collection. Private books do not participate in progress exchange, public collection review or the translation picker. PIN protection hides entries in the apps. It does not encrypt the original files.

## Mana Server tools

- **Collection review** shows possible numbering gaps and multiple editions with the same number. Choose **Find duplicates** for a deeper scan. It checks file content and can also identify CBZ/ZIP editions with the same encoded images despite different archive metadata or page order. Nothing is deleted or renamed. Recompressed images may look identical and still have different hashes.
- **RSS feeds** can download future posts during a scan. Preview and save a feed, select the destination, then enable **Download new posts on each scan**. Existing entries are marked seen. The manager checks up to ten eligible unseen posts per feed per scan and retains up to 4,096 seen identifiers. Scheduled scans require the desktop app to be running.
- **OPDS catalogs** opens public HTTPS OPDS 1 catalogs. Browse sections and follow supported open-access acquisition links. Private login catalogs and OPDS 2 are outside this preview.
- **Translation studio** opens a Japanese-to-English editor for main-library comics and PDFs in Mana Server on Windows. Choose a book, page range or speech bubble. Check the Japanese, translate with local Ollama, edit the result and save. Choose **English** on the tablet to read the saved text alongside the artwork.

Translation uses a separate local model, TranslateGemma 4B. It is not included with the app. Run `ollama pull translategemma:4b` if you want to install it. Mana Server checks the installed model identity before sending text to the loopback Ollama service. It requests model unloading after generation. This tool translates text you review. It does not cover speech bubbles or modify the source book.

## Engineering handoff

For the updated status through Windows Preview 19 and tablet Preview 17, see the [tablet and Windows release checklist](tablet-windows-finish.md). The table below records Preview 12.

| Phase | Implemented in this preview | Still to validate or build |
| --- | --- | --- |
| 0. Reliability | Deferred PDF startup, bounded PDF rendering, smaller mobile image cache, serialized image loads, large-file checks | Long sessions on real Fire and low-memory Android devices, SD card access and process death during import |
| 1. Reading | Touch guide, tap zones, series defaults, zoom, page sizing, optional trimming, text settings, scroll resume | More vertical feeds, accessibility sizes and physical volume controls |
| 2. Navigation | Spreads, bookmarks, navigation previews, library filters and two-pane browsing | More unusual PDF outlines, foldable transitions and very large mixed libraries |
| 3. Local transfer | Session encryption, duplicate skip, manual progress exchange, bookmark and category merging, private routing | Persistent trusted pairing, discovery, unattended sync, per-device limits, byte-range resume and preference sync |
| 4. Collection review | Numbering review, whole-file and archive page comparison | Perceptual matching, reversible bulk corrections and tested local model assistance beyond title cleanup |
| 5. Sources | RSS/Atom opt-in downloads, public OPDS 1 browsing, existing server connections | New account sign-ins, provider rating sync, expanded server automation and portable backups |
| 6. Translation | Windows OCR, editable Japanese, CPU option, page ranges, bubble preview and saved English on tablet | Full-volume Japanese OCR and dialogue review on real books |
| 7. Platforms | Android preview, Windows ZIP, unsigned MSIX packaging check and existing unsigned iOS CI configuration | Store identity, signing, physical platform testing, iOS build and distribution |

### Verification record

- Static analysis reported no issues. The development and store configurations each passed 296 automated tests with the format fixtures and the packaged WebP encoder enabled. The release previews exclude the discontinued sample series. The main development checkout still contains those draft assets.

- A synthetic 2,149,315,416-byte CBZ with 4,661 image pages passed the streaming test including first, middle and last pages, file identity and offline resume. The transfer ran on loopback. This does not measure Fire tablet memory or home Wi-Fi throughput.
- Read-only scans of two local collections covered 872 and 7,561 files. File stamps were unchanged. The 45 and 497 numbering findings are review suggestions. They are neither a duplicate count nor proof of missing issues. Full content comparison tests used isolated fixtures.
- The Android API 36 emulator used 16 KB system pages. The test covered the guide, tapping and scrubbing, encrypted upload, repeat skip, transferred state, English display, volume paging, landscape layout and cold restart. The TLS test ran through a local emulator relay. The final APK returned two bookmarks, two categories, the genre and subgenre, position, favorite and rating. Re-sending skipped the duplicate, and the saved English dialogue opened on the tablet.
- On the test PC, English OCR passed and the missing Japanese pack returned the expected unavailable status. Direct image translation failed a simple sentence in three trials and was removed. A CPU-only test of the corrected text path translated 明日、駅で会いましょう。 as “Let's meet at the station tomorrow.” in about 6.7 seconds. This is one line, with no claim about full-page accuracy.
- The Android APK is preview-signed. The Windows MSIX check uses a placeholder identity and produces an unsigned package. Neither is a store upload. Use the extracted Windows executable and Android preview for local testing.

Run `flutter analyze --no-pub` and `flutter test --no-pub` after dependency setup. For the opt-in large-file test, use `flutter test test/large_book_test.dart --dart-define=MANA_LARGE_BOOK_TEST=true` on a machine with ample temporary storage. To test the optional local model use `flutter test test/translation_test.dart --dart-define=MANA_TRANSLATE_CPU=true`. To check desktop packaging after a release build, run `tool\package-windows-preview.ps1` from PowerShell with the Windows SDK installed.
