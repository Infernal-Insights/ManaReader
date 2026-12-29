# Mana Reader and Mana Server release checklist

This updates the [Preview 12 phase table](tablet-preview.md#engineering-handoff) through Sync Preview 20 for tablet and Windows. A feature in a preview may still need a physical device test or a store build. This checklist records local evidence only.

## Earlier phases

| Phase | Available in previews | Remaining work |
| --- | --- | --- |
| 0 · Reliability | Low-memory mode, bounded page decoding, recovery of interrupted imports, main-library backup and restore | Test long sessions on a low-memory tablet, removable storage, low space and interruptions during imports and restores. |
| 1 · Reading | Touch guide, tap zones, scrubbing, zoom, trimming, per-series defaults, volume controls and text settings | Check large text, volume buttons and vertical strips on hardware. Preserve the current controls. |
| 2 · Navigation | Spreads, bookmarks, page previews, chapter navigation, two-pane library and filters | Verify unusual PDF chapter lists, rotation and returning to a large filtered library. Test foldables when available. |
| 3 · Local transfer | Pairing, discovery, PC browsing, queued sends, automatic checks, per-reader limits, followed series, next volume, resumable downloads and reading-state exchange | Test recovery on home Wi-Fi. Check opt-in private delivery, series layout conflicts, transfer history and offline copy management on hardware. |
| 4 · Collection review | Numbering gaps, exact and matching-page duplicate detection, full local title checks with pause and saved progress | Reversible batch corrections, visually similar duplicates and evidence-based series or metadata suggestions. |
| 5 · Sources | Watched folders, qBittorrent, RSS and Atom downloads, public OPDS 1, server connections, metadata lookup and list import | Verify live services. Add easier account sign-in and opt-in rating updates. Keep account writes separate from local ratings. |
| 6 · Translation | Whole-book Windows OCR and Ollama queue, progress, retry, page corrections and saved English on tablets | Review recognition, dialogue order and names on real pages. Bubble placement remains optional. Keep model execution on Windows. |
| 7 · Distribution | Separate Android previews and earlier store artifacts, portable Windows build and an unsigned MSIX packaging check | Build matching release candidates, verify signing and updates, and test installation without losing library data. |

## Recommended acceptance tests before the next release

Use an isolated library, read-only originals from the approved manga folder and a dedicated test device or profile. Keep personal books out of release files. Record the exact versions and observed outcome for each run.

- [ ] **Upgrade safely.** Check main-library backup and restore into an empty test profile, including bookmarks, ratings and positions. A main-library backup excludes private books. Verify private data separately. Never uninstall a working preview as a migration step.
- [ ] **Read offline.** Open a large book, turn pages, rotate, change series, put the tablet to sleep and reopen with Wi-Fi off. Verify the position and layout after restart. Repeat under memory and storage pressure.
- [ ] **Recover from interruption.** Interrupt a folder import and a large paired download on a test device. Reconnect or restart and verify no duplicate, missing or partial book appears. Check removable storage when available.
- [ ] **Complete a round trip.** Queue a volume on Windows while the tablet is unavailable. Restart both apps, reconnect without another code, download, read and bookmark. Verify the position back on Windows and exercise the conflict picker. Check next-volume delivery and the device limit.
- [ ] **Keep private books private.** Confirm one-time private delivery to the locked collection. Check that marking a source private removes it from public browsing and queued sends. With private delivery authorized on both devices, verify an identical tablet copy moves into the private library, retaining its position. With delivery disabled, verify no new transfer.
- [ ] **Verify Windows updates.** Confirm the same watched folders, trusted devices, approved titles and saved work survive an upgrade. Exercise a long title check, a translation failure and retry, and a PC restart. Verify installed OCR and compression helpers.
- [ ] **Check release contents.** Build the actual store configurations with no draft comic assets or personal data. Verify package identity, version, signing, store-specific behavior and installation over the prior release of each channel. Check first launch and offline reading without a PC.

## Release identities

| Channel | Local reference | Android application ID |
| --- | --- | --- |
| Fire | Submitted build 7 | `com.infernalinsights.manareader` |
| Google Play | Prepared bundle 8 | `com.manareader.app` |
| Tablet preview | Preview 20 APK | `com.manareader.formats.preview` |

Treat each as a separate installation. A store build will not take over the preview's local data. The Windows reference is Preview 20. See the [pairing and translation guide](wifi-sync.md) and [backup notes](stability-preview.md#make-a-backup).

## Recommended scope after verification

Confirm the [new sync controls](wifi-sync.md#new-sync-controls) on hardware, then consider undoable collection edits. Defer additional desktop platforms and server work until the Windows and tablet release passes the checks above.
