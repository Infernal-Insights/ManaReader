<img src="assets/manareader.png" width="96" alt="Mana Reader">

# Mana Reader

Mana Reader is a local library and offline reader for manga, comics and books. ManaShelf manages your desktop collection and sends selected books to your tablet. The 1.0 release candidate is prepared for Android and Windows. Fire and Apple publication follow testing on physical devices and the stores’ review processes.

<img src="assets/manashelf.png" width="64" alt="ManaShelf">

## Shared core and Mac preview

The [shared Dart package](packages/mana_core/README.md) handles source discovery, labels, formats, and archive processing. Local library and reading progress stay in the app. Existing Windows libraries need no conversion.

The [Mac build and test guide](docs/macos-preview.md) covers the Apple silicon preview, cloud Mac testing and release checks. Check the [desktop download page](https://infernal-insights.github.io/ManaReader/#get-reader) for public availability.

## ManaShelf on Windows

ManaShelf is built into Mana Reader for Windows. Use it to organize books and send them to a tablet.

1. Extract the complete Windows ZIP and open **mana_reader.exe**. Choose **Open ManaShelf** on an empty shelf or **ManaShelf** above an existing library. In a narrow window, use **More tools → ManaShelf**.
2. Select **Choose a folder**. The manager recursively lists supported books in place. It only reads filenames, sizes and timestamps during discovery. It does not check the pages until you import a book. Sources are separate from the regular reading shelf.
3. Select one or more files. Choose **Import here** to link or copy them into the Windows reading shelf, or **Send** to transfer only those books. A pencil lets you edit a title. Approvals apply to future imports and sends. Previously imported duplicates retain their existing labels.
4. On your tablet, open **Wi-Fi transfer** on the same home network. In the Windows **Send** dialog, enter the full address and eight-digit code from the tablet. Keep the receiver open. Transfers are unencrypted and limited to 1 GiB per file. Use a trusted network. Reading progress stays on each device.

### Optimize a comic for a tablet

In **ManaShelf → Files**, select one ZIP or CBZ and choose **Optimize for tablet**. The default **Same image quality** mode verifies that every converted page has identical decoded pixels at its original dimensions. Switch to **More savings** to use lossy WebP and optionally resize eligible pages. Use linked zoom to compare fine details. The preview estimates savings from the sample page, and the verified export shows the final size.

- **Mana book** adds explicit page order, cover, and reading metadata using the [Mana book format](docs/mana-book-format.md).
- **Standard CBZ** exports image pages and ComicInfo for other compatible readers. Check that the target reader supports WebP before sharing.

Choose a new filename to save or send the verified copy. The optimizer keeps the original page whenever a conversion would take more space and skips conversions that could change an embedded color profile or orientation. Savings vary with the images already in the archive.

### New downloads

Open **Sources & schedule** in ManaShelf, or choose **Connections → ManaShelf** from the Windows library. Add a completed-download folder with unfinished downloads kept elsewhere, or choose **Connect qBittorrent**. The optional connector reads a local Web UI on 127.0.0.1, using the HTTP port you enter. Limit it to a category if desired. The connector lists complete files whose sizes match, without starting or changing torrents. Enter credentials each session. Use downloads you have the right to access.

Scans can run manually, every 15 minutes, hourly, every six hours or daily while the app stays open. The refresh button scans immediately. AI requests are off by default. Changing the interval or adding a source pauses automatic AI requests.

### Optional title cleanup

Select up to 12 files and choose **Suggest titles**. Read the prompt, copy it into your preferred chat app and paste the JSON reply into ManaShelf. Open **Review** to approve, edit or dismiss each suggestion. To customize the prompt, open **AI cleanup** in the ManaShelf sidebar or **AI** in its compact header.

For automatic suggestions, turn on **Use a provider API** and enter an API key and a model available to your provider account. This can incur separate charges. Enabling requests on each scan sends one batch of up to 12 unreviewed filenames, including older items, and your instructions to the chosen provider. Filenames can disclose sensitive information. Check all selected sources and exclude private folders before enabling it. The app does not send book pages, file contents or folder paths to AI. Requests do not change the originals. Only approved suggestions affect future transfers.

Keys and qBittorrent credentials stay in memory until disconnected or the app exits. Folder paths, schedule, custom prompt, review history and approved names are stored in local app storage. Never put passwords or keys in the prompt.

## Desktop download page for distribution

The [public download and support pages](https://infernal-insights.github.io/ManaReader/) deploy from `site/`. The [Windows page](https://infernal-insights.github.io/ManaReader/windows/) explains how to install the published Windows ZIP and send books from ManaShelf. In store builds, set `DESKTOP_URL` to that verified HTTPS Windows page. Readers can open it from the companion guide.

## Add a whole folder

On Windows, choose **Add books → Choose a folder**, select a parent folder and click **Add all**. The top folder and its subfolders are scanned once. Empty files, unrelated types and symbolic links are skipped. To pick up new files, choose the folder again. Use ManaShelf for scheduled discovery.

- **Read in place** is the default for local Windows folders, individual books and ManaShelf imports. Mana Reader stores the original path, book information, cover thumbnails and progress. Keep the drive connected and the original files in their locations. Removing a link leaves the source untouched. Repeating the same path skips it. Different paths are separate links, even when their contents match. The app checks for matching existing copies by size and hash.
- **Copy into library** creates a separate local book. The dialog shows the size before importing. Android and Fire use the system folder picker and copy books for offline reading. Stop an import between books to keep what has already been added.
- **Import image folder** creates a new comic from images directly inside one folder. It is separate from scanning for books. Transfers, remote downloads and comics made from loose images use local storage.

Large linked collections appear before all covers are ready. Mana Reader checks each linked book when you browse to it. A broken cover can indicate an unavailable drive, damaged archive or unsupported content.

## First library

1. Install Mana Reader on a test tablet or extract the complete Windows ZIP and run mana_reader.exe alongside its data folder and DLLs. Choose **Try sample comic** to test the reader with an original three-page CBZ before importing your own files.
2. Use **Add books → Choose files** for PDF, EPUB, TXT, CBZ/ZIP, CBR/RAR, CB7/7Z and CBT/TAR. Selected loose images form one comic in natural filename order. Use **Add books → Import image folder** to combine images from one folder. If Android denies direct folder access, select the images through **Add books**. Allow extra storage for any copies and temporary files.
3. For wireless import, open **Wi-Fi transfer** on the receiving device. On the same trusted network, open the displayed address in a desktop browser, enter the code and send files. Keep the dialog open until the browser reports completion. Close it to stop listening. The 1 GB limit applies per wireless upload. Transfers use unencrypted HTTP. Use only trusted files and networks. VPNs, guest Wi-Fi isolation or a firewall may prevent connections.
4. Open a stack to browse issues. Use the library icon to switch between stacks and books. Choose **Select** or hold a cover, select books or stacks, then choose **Group into series**. If filters are active, only displayed books in each stack are selected. Use the three-dot menu on an individual book to edit its series, issue, reading direction, finished state and rating. The original filename remains searchable.
5. Swipe or tap an edge to turn a page. Tap the center to show or hide controls. Pinch to zoom and double-tap to reset. Use the direction button to switch between left-to-right and right-to-left reading. Drag the slider to preview a page number and release to jump there. The photo icon makes the current page the cover. On the last page choose **Finish** to rate the book or remove its library copy. Deletion also clears local progress and rating.

## Import behavior

To remove one book, use **Delete library copy** or **Remove from library** in **Book details**. To remove a series, use its three-dot menu and review the volumes before confirming. Choose **Select** to pick individual books, then use the counted **Delete books** or **Remove books** button and confirm once for the batch. Removing a link clears the library entry and its reading state. If Windows is holding a copied file open, Mana Reader records the removal and retries file cleanup when the library next opens.

Open **Library settings → Clear library** to remove all books, including books hidden by a search or filter. Clearing the library deletes its stored copies and clears all book links, reading progress, and ratings. Files in your own folders stay in place.

### Find something to read

Choose **Browse** in the library to explore **Genres**, **Subgenres**, and **Categories**. Combine a genre, subgenre and category to narrow the library. Genres cover broad styles such as Fantasy or Romance. Subgenres narrow the topic, such as Isekai or Mecha. Categories are collections you name, such as Weekend reads.

In **Book details**, choose **Edit genres**, **Edit subgenres**, or **Edit categories**. Pick common choices, reuse labels in the library, or create one. Use **Select → Add labels** to apply the same labels to several books. Labels are saved in this device's library.

### ZIP and CBZ comics

Open an image ZIP directly. Keep its original name and extension. Mana Reader and ManaShelf show the CBZ badge for both formats. Searching for `cbz` finds both, and searching for `.zip` finds ZIP filenames. The reader uses the declared page order in [Mana and Divina manifests](docs/mana-book-format.md). Ordinary archives sort pages and nested folders in natural order and skip hidden thumbnails. Put images directly in the archive or in its subfolders. ZIP bundles containing only other books need to be unpacked first.

In CBZ and ZIP files, ComicInfo.xml Series and Number take precedence over filename guesses. For linked files, this happens as the cover loads. Manually edited or approved labels take priority. For example, [Team] Moon_River_v02_c003.5 (Digital).cbz becomes Moon River, Vol. 2 · Ch. 3.5. Filenames containing meaningful bracketed text or numbers can need corrections. Covers default to the first page. Image formats include JPG, PNG, WebP, BMP and GIF. Each archive page must be at most 64 MiB uncompressed. Use unencrypted, single-volume files.

The EPUB reader follows the spine and displays text and supported inline images in sequence. It uses simplified formatting and does not reproduce complex layouts, scripts, video or publisher fonts. Scroll vertically on text pages. Text is split into reading sections, so page numbers may differ from other apps. Use UTF-8 TXT files up to 16 MiB. EPUB markup is limited to 32 MiB.

## Connections

Open **Connections** from the toolbar, **More tools** or **Add books → Wi-Fi or server**. Choose **Wi-Fi transfer** for a computer on your network. In a narrow window, switch between **Servers** and **Catalogs**. Servers let you browse your own files. Tap **Import** to save a book on this device. Catalogs let you look up titles and view reading lists. They do not download books.

Use **Disconnect** or go back to end the server session. The app does not change files or progress on the server. Enter credentials only for a server you trust. Passwords and tokens are not saved by Mana Reader.

- **Komga** accepts an HTTPS server base address, including any base path. Choose **Account** for a username and password or **API key** for a Komga key. The server account needs book download permission.
- **WebDAV** accepts an HTTPS collection URL and Basic authentication. Select a folder to browse it. The server must support PROPFIND.
- **SMB** accepts an address such as `smb://computer/share/Comics` and a username or `DOMAIN\user`. Use a trusted network. Signing is requested, transport encryption is not required.
- **SFTP** accepts `sftp://server:22/books` and a username and password. Compare the displayed SHA-256 host key fingerprint with a known value before connecting.
- **AniList** searches public manga titles and can display a reading list by username. **MangaDex** searches safe-rated title metadata. Selecting a search result from Connections opens its official page.
- **MyAnimeList** opens on **Local export** for XML or XML.GZ manga lists. Choose **Find a title** or **Reading list** for online access. Online API queries need a client ID or OAuth access token. The website search option works without either. For private lists on either tracker, supply a valid access token and leave the username blank. There is no built-in OAuth sign-in or automatic status update.

To match an individual book, open its three-dot menu, choose **Match a title**, select a service, search and confirm the result. This changes the local series name and saves a catalog link. Review the genres supplied by the service and keep the ones you want. When a match has no genres, choose them from the manual picker. The issue number and original file stay unchanged. Searches send the entered query to the chosen service. Opening a result or saved link launches your browser.

The library uses local JSON and cover files in application support storage. Linked books keep their source files in the original location. There is no account, sync or export yet. Removing the app can erase local data. The app never changes files in your downloads folder.

## Build and test

Use Flutter 3.44 with Dart 3.12, JDK 17 and Android SDK 36. Run `flutter pub get`, `dart analyze lib test`, and `flutter test`. For Windows run `flutter build windows --release`.

Android release builds require a production upload key. On Windows, `tool/build-android-release.ps1` builds the signed Play bundle and Fire APK. Run it with `-CreateUploadKey` once if you have no key. It stores the PKCS#12 and a Windows-user-encrypted password under `%LOCALAPPDATA%\Mana Reader\Signing`. Keep a recoverable backup of the key and password off this PC in storage you control. The encrypted password file can only be opened with the original Windows user profile. Supply `-DesktopUrl` with the live Windows download page.

For local debug testing, use `flutter run`. Set `MANA_ANDROID_PREVIEW=1` only for explicit debug-signed release-mode previews. On other platforms you can set `MANA_ANDROID_KEYSTORE`, `MANA_ANDROID_KEY_ALIAS`, `MANA_ANDROID_STORE_PASSWORD` and `MANA_ANDROID_KEY_PASSWORD` from your credential manager and use `flutter build appbundle --release --dart-define=MANA_STORE_BUILD=true`. Android targets API 36 with minimum API 24.

See the [store submission notes](docs/store-submission.md) for listing copy, the device test matrix, and production handoff.

## Next milestones

- Test on physical Fire tablets with large libraries, SD card imports, offline restarts, quick page turns and limited free space. Measure import and opening times. Add a review queue for conflicting metadata, missing issues and near-duplicates.
- Harden archive and upload limits, add encrypted pairing and cross-device reading progress sync. Add export with a filename preview and conflict resolution.
- Add registered OAuth clients, separate series ratings from book ratings, and handle sync conflicts. Review provider terms and attribution before distribution.
- Before publishing, finalize the package ID and signing, test upgrades and accessibility, review licenses and privacy disclosures, and complete Amazon device testing. iOS signing and Windows Store packaging are separate release tasks.

## Testing a local collection

Run the opt-in tests from PowerShell with a collection path. For example, use `flutter test test/collection_test.dart --dart-define=COLLECTION=D:\Books --dart-define=STRIDE=40 -r expanded`. The test walks subfolders, lists ZIP and CBZ pages and decodes every fortieth cover. Omit STRIDE to decode all covers. Archive errors are recorded and fail the scan assertion. A separate sample test copies selected books into temporary storage, checks reading and progress, and removes its test copies. The search test uses the filenames as a simulated library. Use a folder with a range of archive sizes and multipage books for the swipe test.

The test writes filenames and metadata to a local JSON Lines file under build named after the source folder. Keep this output private. The tests do not rename, move or remove source files. Duplicate detection for copied books compares the SHA-256 of the complete archive, so repacked copies may still appear separately.
