<img src="assets/manareader.png" width="96" alt="Mana Reader">

# Mana Reader

Mana Reader is a local library and offline reader for manga, comics and books. Mana Server organizes your collection and shares books with paired devices. On Windows and macOS the two share a window. On Linux, Mana Server runs headless with a web console and Ollama.

<img src="assets/manaserver.png" width="64" alt="Mana Server">

See the [Stability Preview 13 guide](docs/stability-preview.md) for Potato Phone mode, backups and large-library tests. See the [tablet guide](docs/tablet-preview.md) for reading controls and wireless transfers. Store releases may have fewer features.

## Shared core, Mac preview and Linux server

The [shared Dart package](packages/mana_core/README.md) handles source discovery, book formats, labels, Wi-Fi identity and reading state. Sync is optional. Existing Windows libraries need no conversion.

The [Mac build and test guide](docs/macos-preview.md) covers the Apple silicon preview, cloud Mac testing and release checks. Check the [desktop download page](https://www.manareader.com/#get-reader) for public availability.

## Mana Server for Docker

Docker Compose pulls [Mana Server](https://github.com/ManaReader/ManaServer/pkgs/container/manaserver) and the required Ollama service on Linux AMD64 and ARM64. The reader stays on your device. See [downloads and setup](https://www.manareader.com/server/) for a copyable command, tablet access and private folders.

For a new installation, run this on the Docker host. [Upgrading an existing library](docs/headless-linux.md#upgrade-an-existing-library) requires keeping its data volume.

```sh
mkdir manaserver && cd manaserver && mkdir books &&
  curl -fsSL https://raw.githubusercontent.com/ManaReader/ManaServer/main/compose.pull.yaml -o compose.yaml &&
  docker compose up -d --pull always --wait manaserver ollama
docker compose exec manaserver /manaserver login
```

Open **https://127.0.0.1:49737** on the host. Compare the certificate fingerprint with the terminal before entering the code. The [Docker guide](docs/headless-linux.md) covers tablet access, private folders, pairing and upgrades.

## Mana Server on Windows

Mana Server is built into Mana Reader for Windows. Use it to organize books and send them to a tablet.

1. Install the [Windows preview](https://www.manareader.com/windows/). Open **Mana Server** from the desktop, the Start menu or Mana Reader. Both shortcuts use one application and one library.
2. Select **Choose a folder**. The manager recursively lists supported books in place. It only reads filenames, sizes and timestamps during discovery. It does not check the pages until you import a book. Sources are separate from the regular reading shelf.
3. Select one or more files. Choose **Add to Mana Reader** to link or copy them into the Windows reading shelf, or **Send to device** to transfer only those books. A pencil lets you edit a title. Approved labels apply to new imports and transfers. If a linked title differs in Reader, you can keep your edit or update both apps.
4. For a one-time transfer on the same trusted network, open **Receive over Wi-Fi → Receive a one-time transfer** on the tablet. In Windows, enter the full HTTPS address and eight-digit session code in **Send to device**. Compare the verification number on both devices before sending. Keep the receiving screen open. Ensure the device has space for each book, including files larger than 1 GiB.
5. To sync positions, ratings and favorites, enable **Sync reading progress** on both devices. This combines bookmarks, categories and genres, and copies saved translations from the PC. Use the same main-library file on both, including a copy or link in the Windows reader. When both copies have been read, choose which progress to keep. Sending an identical book again checks its content ID and skips re-uploading the file.

### Automatic Wi-Fi sync

For repeat transfers, use **Mana Server → Connections → Wi-Fi sync → Pair a reader** on Windows and **Library settings → Wi-Fi sync** on the tablet. Compare the codes once, choose what to share, then follow a series or download individual books. The reader reconnects automatically on the same network while both apps are open. [See the setup guide, storage controls and privacy details](docs/wifi-sync.md).

### Optimize a comic for a tablet

In **Mana Server → Files**, select one ZIP or CBZ and choose **Optimize for tablet**. The default **Same image quality** mode verifies that every converted page has identical decoded pixels at its original dimensions. Switch to **More savings** to use lossy WebP and optionally resize eligible pages. Use linked zoom to compare fine details. The preview estimates savings from the sample page, and the verified export shows the final size.

- **Mana book** adds explicit page order, cover, and reading metadata using the [Mana book format](docs/mana-book-format.md).
- **Standard CBZ** exports image pages and ComicInfo for other compatible readers. Check that the target reader supports WebP before sharing.

Choose a new filename to save or send the verified copy. The optimizer keeps the original page whenever a conversion would take more space and skips conversions that could change an embedded color profile or orientation. Savings vary with the images already in the archive.

### New downloads

On Windows, open **Mana Server → Connections**. Use **Watched folders** for a completed-download folder or choose **qBittorrent** to check the local download list. The optional connector reads a local Web UI on 127.0.0.1, using the HTTP port you enter. Limit it to a category if desired. The connector lists complete files whose sizes match, without starting or changing torrents. Enter credentials each session. Use downloads you have the right to access.

Scans can run manually, every 15 minutes, hourly, every six hours or daily while the app stays open. The refresh button scans immediately. AI requests are off by default. Changing the interval or adding a source pauses automatic AI requests.

### Optional title cleanup

Use **Mana Server → Review → Title settings** to choose a method and adjust the instructions. **Connections → Title settings** opens the same settings. With **On this PC** selected, use **Check all** in Review to work through every unchecked title, or select books in **Files → Suggest titles**. The progress bar follows you across Mana Server tabs. **Pause** stops the current run. Start another check to pick up the remaining titles. Other methods still handle up to 12 filenames at a time with your approval. Compare, edit, approve or dismiss the differences in Review. Approving a title changes the labels Mana Server uses for future imports and sends. It leaves the original filename and existing copies alone.

- **On this PC** uses [Ollama for Windows](https://docs.ollama.com/windows) on 127.0.0.1 with [Qwen 3 0.6B](https://ollama.com/library/qwen3:0.6b). Start Ollama and choose **Download model** if prompted. The model is about 523 MB and the runtime is a separate install. Mana Server uses filename rules for clear titles. For ambiguous credits and lowercase titles it verifies the local model and processes one filename at a time on the CPU. The model unloads after the last request or a short idle period. No subscription is needed.
- To run occasionally, set **Connections → Watched folders → Scan schedule**, then switch on **Suggest titles on each scan** in Title settings. This is off by default. It includes manual scans, startup scans and scheduled scans while the Windows app is open. Each scan checks all remaining public titles, including older unreviewed files. Progress is saved in small batches. Approved titles and pending decisions are skipped. A change to folders, sources or schedule pauses this option. Re-enable it when ready.
- **ChatGPT** is available in the personal Windows preview. Choose **Continue with ChatGPT** in the browser and allow plan usage. Check the selected filenames and choose **Send to ChatGPT**. Eligible requests count against your plan allowance or credits. The connection lasts for the session. Mana Server saves only non-secret registration details and uses the same registration when you sign in again. You can disconnect in Title settings and manage usage in ChatGPT. Direct sign-in requires the personal preview build flag `--dart-define=MANA_CHATGPT_PREVIEW=true` and is disabled for store builds. See [OpenAI’s eligibility and approval process](https://developers.openai.com/siwc/token-sharing-open-source) before enabling it for a paid or hosted app.
- **Claude Desktop** uses the optional [Mana Server extension](claude_extension/README.md). Install it once, then use **Copy Claude request** and paste the request into a new Claude Desktop chat. Only this batch is available to the extension for up to 10 minutes. Leave the dialog open and allow Claude to return suggestions. The extension never approves changes. Build it with `python claude_extension/pack.py` and put `ManaServer.mcpb` beside `mana_reader.exe`.
- **Copy and paste** works with web chats. Copy the prompt, send it in your chosen chat, then paste the complete reply for review. **Provider API (advanced)** is optional for separately billed developer accounts.

Only the local option supports scheduled cleanup in the app. External methods share the filenames and instructions you submit. Book pages and folder paths are excluded. Do not include secrets in instructions. Access tokens, provider keys and qBittorrent credentials stay in memory. Folder paths, schedule, chosen method, prompt, review history and approvals are stored locally.

## Desktop download page for distribution

The [Mana Server download page](https://www.manareader.com/download/) lists Windows, macOS and Docker together. The browser highlights the detected desktop OS locally. Keep installation and pairing instructions in the [Windows setup guide](https://www.manareader.com/support/windows/) and [Docker guide](https://www.manareader.com/server/). Existing builds using the `/windows/` address still reach the download page. These pages deploy from the `site/` directory.

### Opening books in Windows

Open a comic or ebook with **Mana Reader** in Explorer. It opens directly in the reader and remembers your place. New files are linked in place. The installer registers CBZ, CBR, CB7, CBT, EPUB, MOBI, AZW, AZW3, FB2, DjVu, DJV and UMD. To change an existing default, use **Open with → Choose another app → Mana Reader → Always** or **Library settings → Default apps in Windows**. General archives including ZIP stay with their existing apps. You can still import them inside Reader.

To build the x64 installer, start with a clean checkout, Flutter, Visual Studio C++ tools, PowerShell 7.2+ and the .NET 9 SDK or newer. Run `flutter pub get`, `flutter build windows --release --no-pub`, `./tool/package-windows-installer.ps1` and `./tool/test-windows-installer.ps1`. The packaging script installs pinned WiX build tools locally under `build/installer/obj`. Publish only the MSI and SHA-256 file in `build/installer`. Increment the three-part MSI version with `-Version` on each upgrade. The per-user installer keeps books and library data outside the program folder.

## Add a whole folder

On Windows, choose **Add books → Choose a folder**, select a parent folder and click **Add all**. The top folder and its subfolders are scanned once. Empty files, unrelated types and symbolic links are skipped. To pick up new files, choose the folder again. Use Mana Server for scheduled discovery.

- **Read in place** is the default for local Windows folders, individual books and Mana Server imports. Mana Reader stores the original path, book information, cover thumbnails and progress. Keep the drive connected and the original files in their locations. Removing a link leaves the source untouched. Repeating the same path skips it. Different paths are separate links, even when their contents match. The app checks for matching existing copies by size and hash.
- **Copy into library** creates a separate local book. The dialog shows the size before importing. Android and Fire use the system folder picker and copy books for offline reading. Stop an import between books to keep what has already been added.
- **Import image folder** creates a new comic from images directly inside one folder. It is separate from scanning for books. Transfers, remote downloads and comics made from loose images use local storage.

Large linked collections appear before all covers are ready. Mana Reader checks each linked book when you browse to it. A broken cover can indicate an unavailable drive, damaged archive or unsupported content.

## First library

1. Install Mana Reader on a test tablet or use the Windows installer and launch Mana Reader from the desktop. Choose **Add books** for individual files or **Add a folder** to bring in an entire series.
2. Use **Add books → Choose files** for PDF, EPUB, TXT, CBZ/ZIP, CBR/RAR, CB7/7Z and CBT/TAR. Selected loose images form one comic in natural filename order. Use **Add books → Import image folder** to combine images from one folder. If Android denies direct folder access, select the images through **Add books**. Allow extra storage for any copies and temporary files.
3. For wireless import, use the encrypted Mana Server connection described above. To upload regular books from a browser, choose **Use browser or older Mana Server (unencrypted)** in the receiver and enter its new HTTP address and code in the browser. Use that option only on a trusted home network. Leave the receiver open until the last file arrives. A VPN, guest Wi-Fi isolation or firewall may prevent connections.
4. Open a stack to browse issues. Use the library icon to switch between stacks and books. Choose **Select** or hold a cover, select books or stacks, then choose **Group into series**. If filters are active, only displayed books in each stack are selected. Use the three-dot menu on an individual book to edit its series, issue, reading direction, finished state and rating. The original filename remains searchable.
5. Swipe or tap an edge to turn a page. Tap the center to show or hide controls. Pinch to zoom or double-tap the spot you want to enlarge. Double-tap again to reset. When controls are hidden, tap the top ninth to reveal the back button or drag across the bottom ninth to preview and jump. Use the direction button to switch between left-to-right and right-to-left reading. Drag the slider to preview a page number and release to jump there. The photo icon makes the current page the cover. On the last page choose **Finish** to rate the book or remove its library copy. Deletion also clears local progress and rating.

## Import behavior

For large books, leave room for the file, cover and library index. Android and Fire stream a selected folder into the library one book at a time. On Windows you can choose **Read in place** to avoid an extra copy. Wi-Fi sending, server downloads and linked libraries support multi-gigabyte comics. Individual comic pages still have a 64 MiB safety limit. Your device, file system and format can impose additional limits.

When a watched folder goes offline, Mana Server reports how many files left your selection. Choose **Show list** to check the affected books. After reconnecting and scanning, select them again before starting a transfer. **Retry unsent** retries outstanding books from the beginning and skips confirmed deliveries.

To remove one book, use **Delete library copy** or **Remove from library** in **Book details**. To remove a series, use its three-dot menu and review the volumes before confirming. Choose **Select** to pick individual books, then use the counted **Delete books** or **Remove books** button and confirm once for the batch. Removing a link clears the library entry and its reading state. If Windows is holding a copied file open, Mana Reader records the removal and retries file cleanup when the library next opens.

Open **Library settings → Clear library** to remove all books, including books hidden by a search or filter. Clearing the library deletes its stored copies and clears all book links, reading progress, and ratings. Files in your own folders stay in place.

### Private library (Preview 10)

In Mana Reader, open **Library settings → Private library**. On smaller screens, **Library settings** is under **More tools**. Choose a 6–12 digit PIN and confirm it. You can change the PIN in the private library's settings with your current PIN. Keep it safe because there is no PIN recovery.

- **Hide existing books.** Open **Book details → Move to private library**, use the series menu or choose **Select**, pick several books and tap the lock. Enter your PIN to move them. The move keeps your progress, rating, labels and cover.
- **Add directly.** Open the private library first, then use **Add books** or **Receive over Wi-Fi**. An import that skips an existing book leaves it in its current library.
- **Lock or restore.** Tap the lock beside the private library title to return to the main library. Switching away requires re-entry of the PIN. Choose **Move to main library** inside the private library to make selected books visible again.

Each library has its own search, series, labels, Continue reading and **Clear library**. On Windows, close older Reader windows before moving books. Keep backups of your original books.

### Send private books from Mana Server

1. In **Mana Server → Files**, select books and choose **Make private**. In smaller windows, open **More book actions**. For a whole folder, use the lock under **Connections → Watched folders**, or choose **Add private folder**. The folder setting covers subfolders and future additions. Windows Reader and Mana Server share a PIN on this PC.
2. In **Mana Reader → Library settings → Private library** on the tablet, set up a PIN once. It can be different from the PC PIN. Return to the main library and open **Receive over Wi-Fi**.
3. Open **Private library** in Mana Server. Select the books, or choose **Select shown**. Use **Include main books** to send both kinds together. Choose **Send to device** and enter the tablet’s address and temporary transfer code. Each marked book goes to Private library automatically. Both apps must support private transfers. A missing PIN or an older receiver stops delivery of private books.

Sending is manual. To move a book already on the tablet, resend the identical file after marking it private. Mana Reader preserves its progress and rating. Private delivery requires an encrypted Mana Server session. Browser uploads are limited to the main library.

Mana Server tracks source paths. Check privacy settings again after moving or renaming a source outside a protected folder. **Private library → Privacy settings** lets you remove a rule. Books already in a private Reader library stay there until you move them back in Reader. Moving a book inside Reader alone does not change Mana Server’s source rules.

The PIN hides entries inside the apps. It does not encrypt the original files or the local library. The encrypted transfer option protects books in transit. Keep the PC and tablet locked when unattended.

### Find something to read

Choose **Genres & categories** in the library to explore **Genres**, **Subgenres**, and **Categories**. Combine a genre, subgenre and category to narrow the library. Genres cover broad styles such as Fantasy or Romance. Subgenres narrow the topic, such as Isekai or Mecha. Categories are collections you name, such as Weekend reads.

In **Book details**, choose **Edit genres**, **Edit subgenres**, or **Edit categories**. Pick common choices, reuse labels in the library, or create one. Use **Select → Add labels** to apply the same labels to several books. Labels are saved in this device's library.

### ZIP and CBZ comics

Open an image ZIP directly. Keep its original name and extension. Mana Reader and Mana Server show the CBZ badge for both formats. Searching for `cbz` finds both, and searching for `.zip` finds ZIP filenames. The reader uses the declared page order in [Mana and Divina manifests](docs/mana-book-format.md). Ordinary archives sort pages and nested folders in natural order and skip hidden thumbnails. Put images directly in the archive or in its subfolders. ZIP bundles containing only other books need to be unpacked first.

In CBZ and ZIP files, ComicInfo.xml Series and Number take precedence over filename guesses. For linked files, this happens as the cover loads. Manually edited or approved labels take priority. For example, [Team] Moon_River_v02_c003.5 (Digital).cbz becomes Moon River, Vol. 2 · Ch. 3.5. Filenames containing meaningful bracketed text or numbers can need corrections. Covers default to the first page. Image formats include JPG, PNG, WebP, BMP and GIF. Each archive page must be at most 64 MiB uncompressed. Use unencrypted, single-volume files.

The EPUB reader follows the spine and displays text and supported inline images in sequence. It uses simplified formatting and does not reproduce complex layouts, scripts, video or publisher fonts. Scroll vertically on text pages. Text is split into reading sections, so page numbers may differ from other apps. Use UTF-8 TXT files up to 16 MiB. EPUB markup is limited to 32 MiB.

Format Preview 9 adds DRM-free MOBI, AZW, AZW3, PRC, FB2, DjVu, DOCX, ODT, RTF, Markdown, HTML, MHT, MHTML, CHM and text UMD in both Mana Reader and Mana Server. Look for **Supported files** in **Add books** or **Watch folders**. See [file sizes, supported variants and test coverage](docs/format-roadmap.md) before trying the preview.

## Mana Server connections

See the [Mana Server library guide](docs/manaserver-library.md) for collection checks, bulk review, automatic imports and reading accounts.

Open **Mana Server → Connections** on Windows. In a narrow window, the **Connections** tab is next to **Files** and **Review**. Mana Reader works on its own for local books and Wi-Fi receiving. All external library services, webcomic feeds, metadata matching and outgoing transfers are managed in Mana Server.

- **Download folder** sets the destination for comics from feeds and servers. Choose an existing watched folder or create a dedicated Mana Server Downloads folder. You’ll be asked on the first download if you haven’t chosen a folder yet.
- Under **Files**, select the books you want. Choose **Add to Mana Reader** to read on the PC or **Send to device** to transfer to a tablet. On the receiving device open **Add books → Receive over Wi-Fi** and leave the address and code on screen.
- Open **Watched folders** to manage local folders and schedule scans. The **qBittorrent** row connects or disconnects the local client. Scans check watched folders and completed downloads. Feed checks are manual.
- Choose a service under **Servers** to browse files and download books, or use **Manga catalogs** to explore titles and reading lists.

By default, leaving the server browser ends the session. After connecting, select **Keep connected until I quit** to reuse that connection in Mana Server until you quit the Windows app. **Disconnect** ends it early. Credentials stay in memory on this PC. Server files and server reading progress are read-only. Tracker accounts have separate, manually confirmed updates.

### Webcomic feeds

1. Copy a public HTTPS RSS or Atom feed address from a comic’s website. In **Mana Server → Connections → RSS feeds**, paste it and choose **Preview feed**.
2. Choose **Save feed** to store the public URL and title on this PC. Select the saved feed or **Refresh** to check for updates. Removing a feed leaves your downloads in place. Keep private or token-bearing feeds out of the saved list.
3. For posts with images, **Download** packages the images supplied in that post, in order, as one CBZ. The file includes series and episode information, a source link and the first image’s caption when supplied. Some feeds include preview panels only. Open the original to check.
4. Book attachments in supported formats are saved in their original format. For posts with only a link, **Read online** opens the creator’s website. Mana Server does not scrape linked pages or retrieve chapters behind a login.
5. Return to **Files** to read or send a download. Previewing a feed is read-only. Enable **Download new posts on each scan** to download newly published items during Mana Server scans. Feed previews are limited to 2 MiB and 200 posts. A post assembled from inline images can include up to 100 images totaling 256 MiB. Attached books are streamed separately, including files over 1 GiB.

Try [xkcd’s RSS feed](https://xkcd.com/rss.xml) or its [Atom feed](https://xkcd.com/atom.xml) for individual strips. [Irregular Webcomic’s feed options](https://www.irregularwebcomic.net/special/rss.html) include an [illustrated feed](https://www.irregularwebcomic.net/rss3.xml) and a [links-only feed](https://www.irregularwebcomic.net/rss.xml). [WEBTOON’s Tower of God feed](https://www.webtoons.com/en/fantasy/tower-of-god/rss?title_no=95) illustrates episode updates that can contain only a few images. Use the original episode link to read the whole chapter.

### Servers and catalogs

- **Komga** accepts an HTTPS server base address, including any base path. Choose **Account** for a username and password or **API key** for a Komga key. The server account needs book download permission.
- **WebDAV** accepts an HTTPS collection URL and Basic authentication. Select a folder to browse it. The server must support PROPFIND.
- **SMB** accepts an address such as `smb://computer/share/Comics` and a username or `DOMAIN\user`. Use a trusted network. Signing is requested, transport encryption is not required.
- **SFTP** accepts `sftp://server:22/books` and a username and password. Compare the displayed SHA-256 host key fingerprint with a known value before connecting.
- **AniList** searches public manga titles and can display a reading list by username. **MangaDex** searches safe-rated title metadata. Selecting a search result from Connections opens its official page.
- **MyAnimeList** opens on **Local export** for XML or XML.GZ manga lists. Choose **Find a title** or **Reading list** for online access. Online API queries need a client ID or OAuth access token. The website search option works without either. For private lists on either tracker, supply a valid access token and leave the username blank. The account rows also support browser sign-in with a registered desktop client ID. Compare a matched series and approve individual rating and progress changes.

To organize a book before reading it, open **Mana Server → Connections → Match a title**. Choose a book from Files or your local Reader library, choose the catalog, then search and confirm a match. Mana Server saves the title, source link and selected genres. **Import here** carries those details into Reader on this PC. Linked books appear once and update in both views. Wi-Fi sends the approved series and issue, without catalog links or genres. Review the genres supplied by the service and keep the ones you want. When a match has no genres, choose them from the manual picker. The issue number and original file stay unchanged. Searches send the entered query to the chosen service. Opening a result or saved link launches your browser.

The library uses local JSON and cover files in application support storage. Linked books keep their source files in the original location. Local reading needs no account. Paired devices can sync over local Wi-Fi. Removing the app can erase local data. The app never changes files in your downloads folder.

## Build and test

Use Flutter 3.44 with Dart 3.12, JDK 17 and Android SDK 36. Run `flutter pub get`, `dart analyze lib test`, and `flutter test`. For Windows run `flutter build windows --release`.

Android release builds require a production upload key. On Windows, `tool/build-android-release.ps1` builds the signed Play bundle and Fire APK. Run it with `-CreateUploadKey` once if you have no key. It stores the PKCS#12 and a Windows-user-encrypted password under `%LOCALAPPDATA%\Mana Reader\Signing`. Keep a recoverable backup of the key and password off this PC in storage you control. The encrypted password file can only be opened with the original Windows user profile. Supply `-DesktopUrl` with the live Windows download page.

For local debug testing, use `flutter run`. Set `MANA_ANDROID_PREVIEW=1` only for explicit debug-signed release-mode previews. On other platforms you can set `MANA_ANDROID_KEYSTORE`, `MANA_ANDROID_KEY_ALIAS`, `MANA_ANDROID_STORE_PASSWORD` and `MANA_ANDROID_KEY_PASSWORD` from your credential manager and use `flutter build appbundle --release --dart-define=MANA_STORE_BUILD=true`. Android targets API 36 with minimum API 24.

See the [store submission notes](docs/store-submission.md) for listing copy, the device test matrix, and production handoff.

## Next milestones

- Test on physical Fire tablets with large libraries, SD card imports, offline restarts, quick page turns and limited free space. Measure import and opening times. Test visually similar editions and metadata conflicts against larger collections.
- Expand the encrypted session transfers with persistent trusted pairing and byte-range resume. Test export with a filename preview and conflict resolution.
- Add registered OAuth clients, separate series ratings from book ratings, and handle sync conflicts. Review provider terms and attribution before distribution.
- Before publishing, finalize the package ID and signing, test upgrades and accessibility, review licenses and privacy disclosures, and complete Amazon device testing. iOS signing, a verified Microsoft Store identity and Windows signing are separate release tasks. Use `tool/package-windows-preview.ps1` for an unsigned local packaging check.

## Testing a local collection

To exercise large books, run `flutter test --no-pub test/large_book_test.dart --dart-define=MANA_LARGE_BOOK_TEST=true` on a system with at least 9 GiB free in the temporary directory. The test generates a CBZ over 2 GiB, exercises streamed downloads, links, copies and loopback delivery, checks page decoding and offline resume, and removes its temporary files. The normal test suite uses a small fixture.

Run the opt-in tests from PowerShell with a collection path. For example, use `flutter test test/collection_test.dart --dart-define=COLLECTION=D:\Books --dart-define=STRIDE=40 -r expanded`. The test walks subfolders, lists ZIP and CBZ pages and decodes every fortieth cover. Omit STRIDE to decode all covers. Archive errors are recorded and fail the scan assertion. A separate sample test copies selected books into temporary storage, checks reading and progress, and removes its test copies. The search test uses the filenames as a simulated library. Use a folder with a range of archive sizes and multipage books for the swipe test.

The test writes filenames and metadata to a local JSON Lines file under build named after the source folder. Keep this output private. The tests do not rename, move or remove source files. Duplicate detection for copied books compares the SHA-256 of the complete archive, so repacked copies may still appear separately.
