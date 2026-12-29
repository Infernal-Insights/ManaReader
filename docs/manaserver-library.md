# Mana Server • Duplicate Check Preview 22

Finish any transfers or translations and close older Windows previews. Open **Mana Server** in the Duplicate Check Preview 22 folder. The Windows preview uses the existing library on this PC. To get the new import checks and cleanup on a tablet running Preview 20, install the Preview 22 APK as an update. Keep the old app installed. If Android offers to uninstall it, stop and check the app identity.

## Clean up your current library

1. Open **Mana Reader → Library settings → Find duplicates**. In a narrow window, tap **More tools** first. This option appears when the library has at least two books. Open a private library separately to check its contents.
2. Under **Verified**, compare file locations, reading positions, bookmarks and ratings. Check only the extras you want to remove. The screen always leaves at least one copy. **Select unused extra links** appears when there are unedited extra links without saved book data.
3. Tap **Review removal**. Removing a link leaves the book in your folder. Deleting a library copy removes that copy from this device. Progress and notes on discarded entries are lost. They do not merge. Choose **Keep** to cancel.
4. **Same issue** lists possible alternate editions. Different pages, page order and translations deserve a closer look. These suggestions cannot be selected for bulk removal.

When importing, Mana Reader skips byte-identical files and ordinary CBZ or ZIP comics with the same verified pages in order, even across subfolders. A change of filename, extension or ZIP packaging alone won't add a second book. Files have to be available for verification. Backup restoration and books with a Mana manifest retain their separate edition identities.

**Mana Server → Files** groups verified copies by default. Use **Show duplicates** to see the other paths. If more than one version is available, the display favors an existing Reader link, a previously approved title, CBZ and then a shallower path. All originals remain accessible.

When a tablet receives a differently packaged version of the same pages, it can keep the book already on the device. Verifying a new archive may require downloading it once. Reading positions and translations sync only for the same file identity.

## Start with a collection check

Open **Files → Collection review**. Use the filters to see gaps, repeated numbers and duplicate groups. A gap means two numbered books have a gap between them. Special editions, chapters, volumes and text editions are checked separately. Bundled ranges count toward the run.

Select **Find duplicates** to compare whole files and the ordered pages in CBZ and ZIP archives. Enable **Also look for recompressed artwork** for a slower pass. It samples three pages from books with the same page count. A visual match can still be a different translation. Only identical file contents count toward extra space. Nothing is deleted. Expand **Files to check** for incomplete or unreadable archives. Check your source before replacing any file.

## Organize a series

1. Open **Connections → Series matches**. Use **Similar names** to find possible spelling variations.
2. To combine names manually, tick the name to keep first, then the variants. Choose **Group series** and review the books. Untick any exceptions before applying.
3. To look up details, click the series, choose a catalog and search. AniList and MangaDex public title searches are available without an account. MyAnimeList series matching needs a connected account. A search sends the title to that catalog. Small cover previews come from its image host.
4. **Ask Ollama to compare** uses the existing local Qwen model on the PC to rank up to six results. It cannot invent a title or approve a choice. Selecting a catalog result includes books whose series names match alternate titles. Check the edition and volumes.
5. Apply the batch to save Mana Server labels, genres, and a catalog link. Available thumbnails appear in Files at wider window sizes. These changes apply to future imports. They leave the source files and previously imported Reader books alone. Use **Connections → Match a title** to update an existing Reader entry individually.

In the **Review** tab, filter pending titles and choose **Review in bulk**. **Undo batch** restores the latest batch even after reopening the app. It skips changed, unavailable, and private books. A new batch replaces the previous undo point.

## Set up new downloads

In **Connections → Automatic imports**, both options start off. Choose either or both.

- **Add new downloads to Mana Reader** links new scheduled RSS downloads and newly completed local qBittorrent files into the main Windows library. The first qBittorrent scan establishes a baseline. Keep the original files available. A changed file can be seen as a new download.
- **Suggest metadata from AniList** sends public download series titles for lookup, up to three series per scan. Only a unique title or alias match is suggested. Review the suggestions in **Series matches**. No new title is applied without your approval.

Use **Watched folders** to choose a scan schedule, enable downloads for each relevant RSS feed, and connect qBittorrent when needed. Mana Server must be open. Remote connections and credentials last for the session.

## Compare a reading list

Open **Connections → AniList account** or **MyAnimeList account**. Browser sign-in needs a registered client ID for that provider. This preview has no built-in IDs. Alternatively, use an existing access token for the session. Do not enter an account password here.

Choose **Compare** for a series linked to that provider in the main PC Reader library. Select a direction and check only the fields you want. Then confirm. A provider update may be public. A stale comparison must be refreshed. Reading list writes are always manual.

- Ratings convert between five stars and the provider scale. Select the book to rate or use as the series score.
- Incoming counts mark eligible books as finished and keep page positions. Outgoing progress advances only across consecutive finished issues. Enable **Count # numbers as chapters** only when that matches this series.

### Desktop registration for the publisher

| Provider | Public client ID build setting | Loopback return address |
| --- | --- | --- |
| AniList | `ANILIST_CLIENT_ID` | `http://127.0.0.1:49738/anilist` |
| MyAnimeList | `MAL_CLIENT_ID` | `http://127.0.0.1:49738/mal` |

Use public desktop clients. Supply the ID with a Flutter `--dart-define` or in the session field. Never bundle a secret or token. Test a real sign-in and one controlled round trip for each provider before distributing a connected release. See [AniList authorization](https://docs.anilist.co/guide/auth/implicit) and [MyAnimeList authorization](https://myanimelist.net/apiconfig/references/authorization).

For tablet delivery and reading progress, see the Wi-Fi guide. Translation and Ollama tools run on the PC.
