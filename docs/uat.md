# Mana Reader and Mana Server • First-use review

Windows host • 17 December 2026 • Preview 1.0.0 (5)

**The automated checks passed. Device acceptance is still open.** The runs used isolated libraries, Flutter widget tests, desktop file operations, local HTTP transfers and independent agent reviews. No user collection was edited. The store configuration ran on the Windows test host. Testing on an Android, Fire or iOS device remains a separate step.

## Peer-review fixes and large-book retest

- **Mana Reader** shows the volume and reading position above the title. Full reading directions replace abbreviations. The first newly opened multi-page book offers a dismissible direction tip.
- **Mana Server** shows which checked titles need a decision. Choose **Keep current** or **Use suggested**. Connections distinguishes saved configuration from live availability. A rescan reports dropped selections and provides **Show list**. Restored files require deliberate reselection.
- **Transfers** check available space when possible. They report progress and distinguish partial results, duplicates, failures and completed transfers. Confirmed deliveries are excluded from retries. Both apps should be updated because older receivers may reject large books.
- **Large-book run** used a generated 2,149,315,416-byte CBZ with 4,661 valid image entries. The test exercised mock RSS and server downloads, a watched ZIP, Windows link and independent local copy, a real loopback HTTP transfer, cover generation, first/middle/last page rendering, saved progress and offline reopen. Both streamed library IDs matched the source SHA-256. This tests large archives of normal pages. Existing safety limits for individual images and text remain.
- **Recovery** also covered an incomplete WebDAV response and mocked Android folder-provider completion, interruption and cancellation. Run the opt-in exercise with `flutter test --no-pub test/large_book_test.dart --dart-define=MANA_LARGE_BOOK_TEST=true` and at least 9 GiB free in temporary storage.

## What changed and how it was checked

| Goal | First-use problem and change | Retest |
| --- | --- | --- |
| 1. Try a comic | A new reader could miss the page controls. The first book shows a dismissible hint and the guide can be reopened. | Open a multi-page book from the test library. Check the guide, turn a page and verify that reopening resumes at the saved page. |
| 2. Add a whole folder | It was easy to confuse copies with links or lose the current search. The folder preview explains storage and includes subfolders. Canceling or importing an existing book keeps context. | Recursive scan, copy, link, duplicate, cancellation and low-space checks passed. Native mobile pickers still need device testing. |
| 3. Browse a large collection | Watching a folder and adding files for reading are separate actions. Files identifies links already in Mana Reader. | Selected 111 filtered matches out of 6,000 in a widget test. Both large read-only collections reloaded and skipped every duplicate on reimport. |
| 4. Find something to read | Reading status and genre discovery were hard to find on small screens. Status choices and Genres & categories are visible. Empty results offer a reset. | Exercised genres, custom categories, combined filters, reset and compact layouts. |
| 5. Read right to left | Readers needed a way to rediscover gestures and move in book order with a keyboard. Added help and Page Up and Page Down. | Tested keyboard navigation in right-to-left mode and saved position in vertical strips. Physical touch gestures remain open. |
| 6. Resume a long series | Similar titles hid which volume would open. The resume card gives the issue a separate line. | Restored volume 2 on page 4 of 5 after reloading the library. |
| 7. Review a suggestion | It was unclear what had been checked or why a change was proposed. Review shows counts, reasons, current and proposed titles. Conflicting Reader titles get a choice on approval or catalog matching. | Checked batches of 12, 12 and 1. Verified pause, restart, cancel, updating both, keeping a separate Reader edit, preserving progress and rejecting changed files. |
| 8. Choose across searches | Filtering could obscure earlier choices. The selection shows total size and hidden count, with a view of the complete selection. | Switched searches, Files, Review and Connections. Verified selection, filters and scroll positions on return. |
| 9. Find outside services | Reader and manager responsibilities were confusing. Windows Mana Server owns Connections. Its rows distinguish session access and saved configuration. | Checked standalone receiving, navigation, mocked services and restricted store catalogs. No live account sign-ins were required. |
| 10. Send ten books | The sender needed a selection summary and clearer receiving steps. It checks the destination before uploading. Approved catalog details can travel with a book. | Sent ten text volumes and separately ten sample CBZ and ZIP books over loopback. Reopened offline. Checked labels, bytes, cover availability, page counts, optional metadata and duplicate handling. |
| 11. Recover a transfer | A wrong port could accept a book and report false success. The sender checks for a Reader interface, rejects redirects, times out stalled connections and retries outstanding items. | Confirmed unrelated pages saw no code or file. Tested wrong codes, lockout, old receivers, insufficient storage, interrupted batches, optimized retry bytes, malformed archives and unrecognized replies. |
| 12. Finish a book | Readers needed an obvious next step. Finishing offers a rating, a safe next volume when clear, or an exit. Removal requires confirmation. | Rated a book and opened the next volume. Checked gaps, ambiguous copies, bonus chapters, whole decimal issues and season markers. |
| 13. Remove a selection | A mixed selection could make it hard to predict what would be removed. Confirmations distinguish copies and links. | Tested mixed selections, stacks, hidden items, canceling, failed-item retry and preservation of originals using temporary files. |
| 14. Reconnect a source | Scanning while a drive or qBittorrent was unavailable could lose pending work. Review keeps missing suggestions separate and explains how to reconnect. | Disconnected, saved, restarted, restored, then replaced the source. A mocked download outside watched folders survived a disconnected startup. Replacements required a fresh check. |

## Evidence and limits

- Initial preview passed 174 of 174. The initial store configuration failed three tests that expected unrestricted catalog access. Store tests now assert the restrictions and avoid prohibited requests. The restrictions remain in place.
- Final default, Windows preview and store runs each passed **247 of 247**. These are repeated configurations of the same suite. Dart analysis, formatting and whitespace checks passed. The Windows portable ZIP was read back and compared with the local build. The Android preview APK passed signature and application ID checks. It uses the debug signing key.
- Independent reviewers examined Reader, collection management and transfers, repeated targeted checks after the first fixes and added regression coverage where they found new failures. They were software agents. Human acceptance is pending.
- A local Qwen 3 0.6B run used a sample of 24 filenames. Eleven proposals persisted for review. No unexpected shortening or issue loss occurred in that sample. Nothing was approved. The larger filename scan found 305 possible rule changes. Their correctness has not been established individually.
- Two isolated indexes held 8,433 links for roughly 733 GB in 2,151,092 bytes. These checks cover discovery, persistence and duplicates. They do not establish that every page of every source file decodes.
- Flutter captures used the bundled fonts, synthetic titles and widths from 320 to 1,920 logical pixels. Large-type screens reached 200% text scaling. The gallery includes both standalone Reader layouts and narrow Windows layouts.
- Transfers use unencrypted local HTTP. Use a trusted network. The preliminary check catches accidental misdirection. A malicious device could imitate a receiver. File replacement checks use path, size and modification time. A replacement preserving all three can evade that check.

## Repeat before release

1. Start with a clean device profile. Try a nested folder through the native picker. Reopen after a cold start, deny access once, then restore access. Check a large comic and limited storage.
2. Send the test library between a Windows PC and a physical Fire or Android tablet. Disable Wi-Fi during a batch. Reconnect, retry and check for exactly ten books offline. Test rotation, backgrounding, screen readers and increased text size.
3. Repeat with an iPad after building on macOS. Check the Files picker, local network permission and offline resume. Exercise each live integration using a test account where appropriate.
4. Ask a first-time reader to complete the tasks without coaching. Record their first action, any hesitation and what they expected to happen. Keep observed device outcomes separate from automated results.

To repeat the automated checks, use the Windows job in `.github/workflows/ci.yml`. For a full preview run, add `--dart-define=MANA_CHATGPT_PREVIEW=true` to the full test command. For an optional read-only folder run, use `flutter test --no-pub test/folder_import_test.dart --dart-define=LINK_SCAN="D:\TestBooks"` with a folder you control.
