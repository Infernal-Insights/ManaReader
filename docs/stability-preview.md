# Mana Reader • Stability Preview 13

## Try Potato Phone mode

Open **Library settings → Potato Phone mode**. On phones, open **More tools** first. Use **Auto** for normal day-to-day use. Pick **On** to save resources or **Off** if small lettering looks soft. The choice is saved on this device only. It applies to the main and private libraries.

Auto checks the mobile device at launch and when applying a choice. Any of these signals can activate it.

- Android reports a low-RAM device.
- The device reports at most 3 GiB of RAM or two processor cores.
- The app has less than 1 GiB of free storage.

On Windows the manual **On** option is available. Auto leaves the normal profile in place. Missing hardware readings do not count as low resources.

| Setting | Normal mobile reading | Potato Phone mode |
| --- | --- | --- |
| Flutter image cache | Up to 24 MiB | Up to 6 MiB and 40 entries |
| Single page | Up to 1,800 pixels wide | Up to 960 pixels wide, 2,560 high and about 1.5 megapixels |
| Continuous reading | Up to 1,600 pixels wide | Up to 960 pixels wide |
| New automatic covers | Up to 420 pixels wide | Up to 216 pixels wide, decoded at up to 144 × 216 for the grid |
| Wide automatic layout | Pairs eligible portrait pages | Single page. Explicit two-page mode still works. |
| Page turns and seeking | Animated page turn, image preview | Instant page turn, page number preview |
| Copied books | Uses available space | Reserves 128 MiB when the provider reports capacity |

These are limits on individual resources. They are not a cap on total app memory. Existing covers remain available. Switching modes never rewrites a book or changes a saved series preference. The mode cannot increase the free space on the device. It leaves extra room for new imports and reduces future thumbnail storage.

## Make a backup

1. In the main library choose **Library settings → Back up & restore → Prepare backup**. Keep linked drives connected.
2. Check the estimated size. A backup includes the content of linked files, so it can be much larger than the app itself.
3. Choose **Save backup** and use a trusted local folder or removable drive. Wait for the success message. Android uses its document picker. A canceled or failed export can leave a partial file in the chosen destination.
4. To bring books back, select **Restore from file** and choose the `.manabackup` file. Restored books are independent local copies. The original folders do not need to be connected during restore.

This is an **unencrypted main-library backup**. It carries book files, series and issue labels, ratings, reading positions, favorites, categories, genres, bookmarks and saved translations. A custom cover chosen with this build can be regenerated from the selected page. Some older custom thumbnails will regenerate from the book's default cover. It excludes the private shelf, private source links identified by Mana Server, PINs, credentials, connections, device settings and folder paths. A backup made before a book was marked private can still contain it. Protect existing backup files separately.

Restore adds missing books and keeps existing records. Each incoming record must pass its integrity check before it can be published. If a backup is damaged, earlier successfully restored books remain available. Retrying skips identical copies. Integrity checks cannot establish who made the backup. Use only backups you trust.

## What changed for large libraries

- The main library index loads on a worker isolate. A damaged record no longer prevents later records in the same index from loading.
- Large-library searches wait 160 ms after typing. Fast scrolling delays opening linked files that may be about to leave the screen.
- CBZ and ZIP image reads check declared sizes, lengths and checksums. Bad optional metadata can be skipped.
- Folder import can stop during a copy. New incomplete imports leave a marker until publication. On reopening that shelf, only recognized, unlocked staging files older than a day qualify for cleanup.
- Incomplete transfers can be retried. A retry of an interrupted book restarts that book. Already published copies are preserved.

## Testing notes

The standard and store configurations each passed 309 tests. Static analysis reported no issues. The APK passed signature and 16 KiB alignment checks. The builds are local previews, with the discontinued sample series left out. These measurements are engineering checks on one Windows PC and one virtual Android device. Performance on a physical tablet may differ.

- A 2,100 × 3,150 PNG decoded to 1,800 × 2,700 in normal mode and 960 × 1,440 in Potato Phone mode. The corresponding four-byte pixel buffers were 19,440,000 and 5,529,600 bytes. The original CBZ was unchanged.
- Stress tests loaded, grouped and searched 10,000 and 50,000 synthetic linked records. These runs exercise the index and visible UI. They do not open 50,000 archives. The final 50,000-record development run took 637 ms to load the index, 274 ms for the first grouped build and 97 ms to process the test search with simulated debounce time.
- An Android API 36 emulator with 16 KiB system pages, two cores and 2,019,280 KiB reported RAM selected Potato Phone mode automatically. The Android test used a 120-page 55,336,702-byte CBZ transferred through an encrypted emulator relay. Starting on page 2, 100 right-edge taps reached page 102. Five samples of process proportional memory were approximately 75–78 MiB. These samples are not peak measurements. A forced stop and restart restored page 102.
- Android saved a 55,337,105-byte backup through the system document picker. A fresh test library restored the book, its four-star rating and page 102.
- A virtual removable SD card contained a valid TXT file, a nested comic ZIP and a damaged ZIP. Both valid files imported. The damaged one produced a missing-directory message. After the virtual card was removed, the copied comic opened and turned to page 2.
- The large comic test uses generated, valid PNG pages and exercises library linking, copying, local transfer, file identity, first/middle/last page rendering and offline restart. The 1, 2 and 5 GiB runs passed with 2,332, 4,661 and 11,648 pages respectively. These checks ran on Windows with loopback and simulated feed/server responses. The 5 GiB test ran before the final recovery and UI changes. The 1 and 2 GiB tests ran against the final source.
- Remaining device checks include actual SD card removal and reinsertion during import, Fire OS file permissions, a long mixed-format reading session on a physical 2 GB tablet, and iOS compilation and hardware testing.

### Reproduce locally

After Flutter dependency setup, run `flutter analyze --no-pub` and `flutter test test/stability_test.dart --dart-define=MANA_STRESS=true`. To opt into the large-file test, run `flutter test test/large_book_test.dart --dart-define=MANA_LARGE_BOOK_TEST=true --dart-define=MANA_LARGE_GIB=5`. Allow at least 25 GiB of temporary disk space for that run. The Windows package and Android APK are for local preview testing only.
