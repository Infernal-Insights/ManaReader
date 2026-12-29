# Mana Reader and Mana Server • Sync Preview 20

## Update your devices

When your current tasks finish, close older Windows copies and open **Mana Server** in the Sync Preview 20 folder. On your tablet, install the Preview 20 APK over Mana Reader Preview. Choose **Update** and keep your existing library. If Android offers a separate install or asks to uninstall the app, stop and check which version you have. Fire store, Play store and preview builds use separate app identities. Keep your originals. A main-library backup excludes private books.

## Open pairing on a trusted home network

By default you approve each reader. To let readers join immediately, update both apps, then choose **Mana Server → Connections → Wi-Fi sync → Open pairing** on Windows or Mac. For Docker, use **Devices → Open pairing** in the [web console](headless-linux.md#pair-mana-reader).

In Mana Reader, tap **Mana Server** or **Library settings → Wi-Fi sync** and select your server. If it does not appear, use **Enter server address manually** with the reader address shown on the server. No QR code, comparison code or approval is needed. Each reader remembers the server it selected.

Anyone who can reach this server on your local network can join, download public books and sync reading progress. Desktop readers start with the public library and the current public watched folders. Manage each reader’s access separately. Private delivery still requires explicit permission and a Reader PIN.

The setting persists across restarts and network changes. Turn it off before joining a shared network. Existing readers remain paired. To remove a device, turn Open pairing off and choose **Forget reader**. Copies already downloaded stay on the device.

## New sync controls

Open **Connections → Wi-Fi sync** in Mana Server and expand the paired reader. On the tablet, use **Mana Server → ⚙** or **Library settings → Wi-Fi sync**. Both apps must be open and connected. New options start off.

### Private delivery

1. In Mana Server, turn on **Private delivery** for the specific reader you trust. Confirm the scope and enter or create the PC private library PIN.
2. On that reader, turn on **Private delivery** and enter or create the tablet PIN. Tap **Sync now**. Each device uses its own PIN.
3. Open the tablet’s private library to read. Keep **Sync automatically** enabled to receive future additions while the apps are available.

This grants that reader access to **all current and future books and folders marked private in Mana Server**, including those outside its public folder selection. Use a one-time transfer instead to choose individual titles. Books kept only in the Windows Reader private collection are outside this source list.

An identical main-library copy on the tablet moves into the private library with its reading state. Private books stay out of public browsing, reading progress exchange, layout sync, translation, backups and automatic removal of finished downloads. Private delivery is one-way. Turning it off on either device stops future delivery and leaves existing copies private. Moving a delivered copy back or removing it locally does not trigger a new automatic download of the same edition. A changed source file may count as a new edition. PINs control access in the app and do not encrypt original files on disk.

### Series layouts

On the tablet, enable **Sync series layouts**. In a comic, choose **View settings → Use for this series**. On the next sync, matching downloaded series in the shared library exchange reading direction, page layout, fit width and trimming. If both devices changed, pick **Reader** or **PC** in Wi-Fi sync settings. Individual book overrides, brightness, volume buttons and text appearance stay local.

### History and space

- Open **Sync history** on either device for the last 20 outcomes. Repeated identical messages share an entry. Only the device’s own activity is shown. Use **Clear history** to reset the list.
- On the tablet, **Download settings → Manage downloads** lists main-library downloads largest first. Select copies, review the amount of space to free and confirm. Sync first if a copy is unavailable. Pending changes, private books, independent imports and PC originals are protected. Removing a copy leaves its history so following a series will not immediately download it again.
- Private downloads use the same download allowance. The limit is separate from actual free device space. Older readers can continue public transfers. If a second reader from an older preview cannot connect, update it before pairing it again.

## Send a book from Mana Reader on Windows

1. Right-click a book or click **•••** and choose **Send to device**. To send several books, click **Select**, choose the books and click **Send to device**. A series also has **Send to device** in its **•••** menu.
2. Pick the paired reader. The PC queues the chosen books even if the tablet is asleep. This works for imported copies and linked files. The rest of the folder stays unshared unless you previously chose to share it.
3. Leave Mana Reader or Mana Server open on the PC. On the tablet, open Mana Reader on the same network. Wait for the next automatic check or tap **Mana Server → Sync now**. Sharing must be on in Mana Server. The PC keeps the queue across restarts until the tablet confirms receipt.

## Translate a book on the PC

In Mana Server on Windows, select one main-library comic or PDF in **Files** and choose **Translate**. In a narrow window, use **More book actions → Translate**. If the original is in a watched folder, choose **Link and open** to add a reference to Mana Reader. You can also open **Connections → Translation studio** and pick a book already in Mana Reader.

Choose **Page range** to try a chapter, or **Translate this book** for every page. The range includes both page numbers. You can also start a whole book from **••• → Translate this book** in Mana Reader on Windows. Keep the app open and continue reading while it works. Additional books wait their turn. Tick **Use CPU only** before starting if you want to leave your GPU free.

The bar along the bottom shows the current step, page count and percentage. Choose **Details** to see how many pages were translated, already saved or had no recognizable Japanese. Click **Page errors** for page numbers and explanations. You can hide the details and keep working. **Stop translation** keeps completed pages. Choose **Resume** or **Retry** to revisit interrupted and failed pages in the selected range. All runs skip saved pages. If you close the app, start the book again to continue.

ManaTranslate uses TranslateGemma 4B on your PC. Mana Server checks for GPU acceleration automatically and can also run on the CPU. The studio checks detected bubbles in manga reading order. Use **Series memory** to keep corrected lines, preferred names, terms and character notes across volumes on this PC. Only the saved English page text travels with paired sync.

Recognition runs on Windows with an offline fallback. Mana Reader checks that Ollama and the local model are available, then asks Ollama to start TranslateGemma when a page has Japanese dialogue. If OCR finds no Japanese, the model stays idle. If the app cannot reach Ollama, open Ollama on this PC and click **Retry**. If TranslateGemma 4B is missing, run `ollama pull translategemma:4b` once on the PC. If startup fails, check **Details** for the reported error before retrying.

## Improve a page

1. In **Translation studio**, choose the page number or expand **Review pages** after a run. Pages without recognizable text may be illustrations or covers.
2. Click **Translate page** to read the Japanese and draft English in one step. To correct the Japanese first, choose **Scan page** or paste dialogue, then **Translate to English**. Read through names, slang and speaker order before saving.
3. For crowded panels, zoom in, choose **Select bubble** and drag a box around the lettering. Switch between **Vertical** and **Horizontal** to rescan. Correct the Japanese and click **Translate to English**. Adjust the result, then **Add to draft**. If there is already page text, choose **Start fresh** to rebuild in reading order or **Append** to keep that text.
4. Repeat for each bubble. Check **Preview English on the page** and use **Undo bubble** if needed. Choose **Save to this page** when ready. To remove a saved translation, clear the English field and choose **Remove translation**.

The studio keeps the Japanese source and bubble positions on this PC. Paired readers and portable backups receive the saved English text. Editing a whole page can remove the bubble layout. Keep the original comic for reference.

Open a translated page and tap **English** to read the saved text alongside the original page. Artwork and source files stay intact. Version 17 tablets receive saved notes over paired Wi-Fi even if they already have a copy of a shared book. For a book sent individually outside the shared library, send it again to pick up later translations. Only Windows runs OCR and Ollama. Private books do not participate.

## Already paired?

Update both devices for private delivery and layout sync. Keep both apps open on the same local network. Existing pairings should reconnect without another code.

**Choose books on the tablet**

1. In Mana Server on Windows, open **Connections → Wi-Fi sync**. Turn on **Share on this network**. Expand the reader and check **Mana Reader library on this PC**, specific watched folders, or both. You decide which folders each reader can browse.
2. In Mana Reader on the tablet, tap **Mana Server** next to its logo. This button also appears when your library is empty. Tap **Sync now** after changing the shared folders.
3. Search by series, title or filename. **On server only** shows books available to download. Tap **Download** for one, or **Select books**, tick several and tap the download button at the bottom. **Follow series** offers to fetch available and future volumes when you sync.
4. Tap **Read** or open the book from your main library. Downloaded books are available offline.

**Send from Mana Server on Windows**

In **Mana Server → Files**, select books, click **Send to device** and choose the paired reader. On the tablet, open **Mana Server → Sync now** for immediate pickup, or leave automatic sync enabled. Sending a specific book also works outside shared folders. Only that book is made available for pickup. View pending transfers or cancel them under **Connections → Wi-Fi sync** on the PC.

**One-time transfer**

Use this to choose individual private books or send to older devices. On the tablet open **Library settings → Wi-Fi sync → Receive a one-time transfer**. In Mana Server choose **Send to device** and the one-time option if prompted. Type the tablet IP and code, then compare the verification number. The HTTPS prefix and port are automatic. Older versions may show a different port. Paste the full address in that case.

## Pair once

1. Open **Mana Reader** on Windows, then **Mana Server → Connections → Wi-Fi sync → Pair a reader**. If Windows asks, allow network access on your trusted private network.
2. Connect your phone or tablet to the same home network. Open **Library settings → Wi-Fi sync**. On a smaller screen, look under **More tools**. The **Receive over Wi-Fi** shortcut opens this screen too.
3. Choose your PC. Check the code on **both** screens. If the codes differ, reject the request. You have two minutes to pair.
4. On Windows, select the main library, individual watched folders, or both. Selecting a folder includes its subfolders and future additions. Click **Allow reader**. Confirm **Codes match · connect** on the reader.
5. Open **Mana Server** on the tablet. Pairing alone downloads no books. You can browse first and choose what to keep offline.

The Windows app may stay open on either the Reader or Mana Server screen. The tablet checks for changes after launch, when it returns to the foreground, after leaving a book, and every minute while the main library or Wi-Fi sync screen is open. Use **Sync now** to check immediately. There is no cloud service or account. You can read downloaded books offline. A sleeping PC or closed app waits until both devices are available again.

## Choose what fits

- **Download settings** starts with a 4 GiB limit per reader. Raise it for a larger collection. You can download every shared book, follow selected series, or download individually. The limit tracks downloaded book files. Covers, indexes and other imports take additional space. Lowering the limit leaves existing copies alone.
- **Get the next volume** looks for a single consecutive volume after you finish a synced book. It skips ambiguous numbering, gaps and duplicate editions.
- **Remove finished downloads** is off by default. If enabled, it removes finished copies downloaded by this connection after syncing progress, including previously finished books. It leaves PC files and separately imported copies alone.
- **Interrupted transfer** resumes from saved bytes on the next check when the same edition is available. Mana Reader verifies the complete file before adding it. If a file changes or verification fails, a fresh download may be required.
- **Reading progress** includes page position, bookmarks, ratings, favorites and labels. If both copies changed independently, open **Mana Server** and choose which copy to keep. A watched book can retain its position in Mana Server before it is linked in the Windows reader. Existing copies imported on both devices can match by content. For a previously transferred watched file, tap download once to check for a match.
- **Private library** stays separate. See **Private delivery** above for the opt-in automatic transfer rules. Without that option, marking a source private stops public sharing but leaves existing tablet copies untouched.

## Manage access

One reader remembers one PC at a time. A PC can pair with multiple readers. On Windows, expand a paired reader to change its shared folders or **Forget reader** to revoke access. **Share on this network** pauses sharing for everyone. On the tablet, **Sync automatically** pauses automatic checks. **Download settings → Forget server** clears the pairing preferences and partial download, keeping complete books.

If the PC is missing, check that both devices are on the same trusted network. A PC on Ethernet can work with a tablet on Wi-Fi. Guest networks, VPNs and firewalls can block local discovery. In **Wi-Fi sync → Enter server address manually**, type just the local IP shown by Mana Server, such as `192.168.1.10`. Both forms supply `https://` and use fixed ports. Mana Server listens on 49736 for paired sync. The tablet listens on 49737 during a one-time HTTPS transfer. If the port is busy, close older instances and retry. The reader still checks the paired PC’s identity. If either device was reset, forget it on both sides and pair again.

Discovery uses mDNS and a local IPv4 broadcast fallback on Android and Windows. Discovery announces a short device label and port. Book lists, progress and downloads require an approved device connection using mutual TLS. Private device keys use platform secure storage. No pairing code is retained.
