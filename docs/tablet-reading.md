# Mana Reader on tablets

Product research for the next iteration after Android build 8 • 18 December 2026

**Make a series feel set up after its first volume.** A reader chooses right-to-left once, zooms into small lettering with a double tap, and opens the next volume with the same preferences. Rotating a large tablet reveals a properly ordered pair of pages. Closing the app always saves a place in the original book.

The original research below covers build 8. The [tablet preview guide](tablet-preview.md) tracks implementation, verification and remaining work separately from store releases.

## What to borrow

| Task | Evidence | How Mana Reader should handle it |
| --- | --- | --- |
| Use a tablet sideways | [Moon+ Reader Pro](https://play.google.com/store/apps/details?gl=US&hl=en_US&id=com.flyersoft.moonreaderp) offers landscape dual pages, including for PDF. [CDisplayEx](https://www.cdisplayex.com/mobile/reader/) documents pairing portrait pages, keeping covers separate and leaving wide art alone. | Use available space and page shape to choose the layout. Give readers a single-page override and a way to fix misaligned pairs. |
| Enlarge small lettering | [Moon+ Reader Pro](https://play.google.com/store/apps/details?gl=US&hl=en_US&id=com.flyersoft.moonreaderp) lists double-tap zoom for comics and PDF. [Mihon](https://mihon.app/docs/guides/reader-settings) offers fit width, border cropping and wide-page controls. | Double-tap a speech bubble to magnify that spot. Double-tap again to return. Keep the art intact by default. |
| Avoid repeated setup | [Mihon](https://mihon.app/docs/guides/reader-settings) lets users change readers per series. [Moon+](https://www.moondownload.com/) offers extensive controls for gestures, hardware buttons, brightness and typography. | Save direction and layout per series. Put only relevant options on one sheet. Leave volume buttons alone unless the reader enables page turns. |
| Find a chapter | [CDisplayEx](https://www.cdisplayex.com/mobile/reader/) exposes thumbnails and uses PDF outlines and archive folders for navigation. | Preview the target page while dragging. Offer chapters when the source supplies useful structure. Preserve the reader's place until they commit. |
| Continue on another device | [Moon+ documents progress sync](https://www.moondownload.com/faq.html) through external storage. | Later, let Mana Server exchange progress over the local network when devices reconnect. Show a choice for conflicting positions. Keep the tablet fully usable offline. |

## Start with the reader already in build 8

The [reader](../lib/reader.dart) already supports direction-aware edge taps and swipes, pinch zoom, a page slider, saved positions, and a guarded suggestion for the next volume. The [library](../lib/main.dart) already has Continue reading, series groups, genres, ratings and a responsive grid. Reuse these paths.

| Gap in build 8 | First change |
| --- | --- |
| Double-tap resets the zoom. At normal scale it appears to do nothing. | Toggle between the current fit and a magnified view centered on the tap. While zoomed, dragging pans. It must never change pages. |
| [Reading direction](../lib/catalog.dart) belongs to each volume. Normal image archives use a paged viewer. A supported manifest can request vertical scrolling. | Offer **Use for this series** when changing direction or layout on a grouped book. Apply to future imports too. Let individual volumes override the series. |
| Both toolbars take space from the page. The slider previews a number. | Keep one center tap for controls. Let the page fill the window when hidden. Add a small thumbnail on a deliberate drag and a jump field on the page number. |
| EPUB and TXT use system scaling and a saved text anchor, with a fixed base size and line height. | Add **Aa** with font size, line spacing and Paper, Warm and Dark themes. Preserve the first visible passage when settings change. |

## One tap to reach the controls

### Agreed touch zones for a later update

- The top ninth reveals the header with the title and a way back to the library. A tap there never turns a page or immediately exits.
- In the middle seven ninths, tap left for the previous page, right for the next, or the center to toggle both the title and Back header and the bottom page slider. Reverse the page turns for right-to-left manga.
- A horizontal drag in the bottom ninth seeks through the book even with controls hidden. Ignore a tap there. Preserve the system navigation area and avoid accidental turns during a pinch or a vertical scroll.
- On the first book open only, show a dismissible transparent overlay labeling all five zones. Use the actual reading direction and remember dismissal across app launches.

- **While reading** show only the book. Keep the existing dismissible first-use hint. A center tap shows or hides controls. Provide an obvious way back and restore system bars on exit. Respect [Android system gestures](https://developer.android.com/develop/ui/views/touch-and-input/gestures/gesturenav) and [immersive mode guidance](https://developer.android.com/develop/ui/views/layout/immersive).
- **Top bar** shows Back, the book title with volume, and **View** for comics or **Aa** for text. Put the existing cover action and help under More. Keep a visible direction control for paged comics.
- **Bottom bar** keeps page controls, the slider and a tappable page count. While seeking, load only the most recent small preview. Release to jump and offer **Back to page 42**. Keep Finish explicit and preserve the current Read next safeguards.
- **View** offers Auto, One page, Two pages and Scroll for image comics, plus Fit page or Fit width when relevant. Show **Shift pairing** only when two pages are visible. Keep brightness in the sheet and limit it to the reading window. Avoid any change to system brightness. Hide irrelevant options, such as direction in vertical mode.

## How automatic spreads should work

1. Start with CBZ and image ZIP files. Add CBR and other image archives, then fixed-page PDFs once page identity and memory use are verified. Keep reflowable text separate.
2. Use the actual window, page dimensions and accessible content area. Prefer a single page on narrow windows. As a starting hypothesis, try pairs only when each fitted portrait page can be at least 480 logical pixels wide. Recheck this threshold on real devices. Manual selection wins. Freeze the choice while opening and closing toolbars.
3. Show the cover alone. Pair the following portrait pages in source order. In right-to-left mode put the earlier page on the right. Never mirror the artwork. Show an existing wide scan by itself. Start a fresh pair after it. Keep any unpaired final page visible.
4. Save the source page, independent of layout. For example, opening page 3 and rotating should show pages 2 and 3, then return to page 3 on rotating back. A wide scan at page 4 is one turn away. Preserve the position within a long vertical page as well.
5. Fall back to a single page for unknown dimensions. Resolve dimensions lazily and keep the visible spread stable. The current [continuous reader](../lib/reader.dart) relies on manifest dimensions and a fallback ratio. Normal CBZ books need measured page heights and anchoring to prevent jumps.

### Why size matters

These estimated page widths use a 7∶10 portrait page and the full screen dimensions from [Amazon Fire specifications](https://developer.amazon.com/docs/device-specs/ft-device-specifications). The table uses physical pixels and excludes toolbars and insets. The app should base layout decisions on the usable window in logical pixels.

| Example | Screen in landscape | One page in portrait | Each of two pages in landscape |
| --- | --- | ---: | ---: |
| [Fire 7 (2022)](https://www.developer.amazon.com/docs/fire-tablets/ft-device-specifications-fire-models) | 1024 × 600 | 600 | 420 |
| [Fire HD 8 (2024)](https://developer.amazon.com/docs/device-specs/ft-device-specifications-firehd-models) | 1280 × 800 | 800 | 560 |
| [Fire HD 10 (2023)](https://developer.amazon.com/docs/device-specs/ft-device-specifications-firehd-models?v=firehd10_2023) | 1920 × 1200 | 1200 | 840 |

A 30% reduction in letter height can make small dialogue hard to read. On the HD 10, one fitted portrait page in landscape is also 840 pixels wide. A second page can use the empty space without shrinking the first one further. Fit width and quick zoom remain important for readers who rotate specifically to enlarge a page.

## Release order and tests

**Before production — verify stability.** The local build 8 launch check recorded low-memory process kills on the 1.5 GB emulator and two successful cold starts on the 4 GB emulator. This does not establish the cause. Test a physical low-memory tablet before adding extra page buffers. Record launch memory separately from browsing and reading. [Android's bitmap guidance](https://developer.android.com/topic/performance/graphics/load-bitmap) supports decoding near the displayed size. Bound concurrent decodes, discard obsolete requests, and evict previews before the visible page. No whole-book thumbnail pass.

**First reading update — daily actions.** Ship double-tap zoom, fit width, per-series defaults, user-selectable vertical scrolling for ordinary comics and a compact View sheet. Give EPUB and TXT their three text controls. Keep the first version of the page jump usable without thumbnails.

**Next tablet update — spreads and navigation.** Add automatic pairs, pairing correction, page previews and a chapter list. On wide library windows try a series list beside the selected series' volume grid. Collapse back to one pane without losing search, filters or selection. Use [Android's adaptive layouts](https://developer.android.com/develop/adaptive-apps/guides/canonical-layouts) and [Apple's layout guidance](https://developer.apple.com/design/human-interface-guidelines/layout). Keep navigation out of the reading canvas.

**Later, based on feedback.** Offer volume-key paging, optional border trimming with a quick reset, and local progress transfer through Mana Server. File support has a [separate checklist](format-roadmap.md). Keep dictionaries, annotations and text-to-speech out of this plan.

### Tasks for closed testers

Use build 8 as the baseline. Repeat the same tasks on a candidate with the new controls. Record device, orientation, what the reader tried first, time, missed turns, lost positions and any reloads. Ask for private feedback without supplying directions to the controls.

| Task | Pass condition for the update |
| --- | --- |
| Open a manga, switch direction, then continue into volume two. | The next volume opens with the chosen series defaults. An unrelated Western comic still opens left to right. |
| Read tiny dialogue near an edge, then return to the whole page. | Both gestures keep the same page. Panning never turns a page or exits the book. |
| Open page 3, rotate, read through a wide scan, turn back, then narrow the window. | Correct source page, no mirrored art, no missing or repeated pages. Cover, odd last page and right-to-left ordering all work. |
| Switch an ordinary ZIP to Scroll. Close the app halfway down a tall page and reopen offline. | The same panel remains visible. No unexpected blank space or jump when nearby images load. |
| Find a chapter in a large comic, return to the starting page, and then change text size in an EPUB. | Only the chosen destination changes progress. The original page is recoverable. The same passage stays visible after reflow. |
| Cold start, open a 1 GB or larger archive, turn 100 pages, rotate repeatedly, then background and return. | No foreground process kill or lost position. Capture memory and turn delays on a lower-memory tablet and a larger one. |
