# ManaShelf for Docker on Linux

Manage your shelf in a browser on your PC or tablet. Use the Mana Reader app to read, download and sync. The server starts with an empty library and needs no desktop session.

## Pull and run the published image

Use Linux Docker on AMD64 or ARM64. Docker selects the architecture for your machine.

```sh
docker pull ghcr.io/infernal-insights/manashelf:latest
```

For a first run on the Docker host, this command automatically pulls the image, starts an empty shelf and saves state and imports in the `manashelf-data` volume. The console is accessible only on that host.

```sh
docker run -d --name manashelf --restart unless-stopped \
  --read-only --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=16m,mode=0700,uid=10001,gid=10001 \
  -p 127.0.0.1:49737:49737 -v manashelf-data:/data \
  ghcr.io/infernal-insights/manashelf:latest
```

Once the container is healthy, run `docker exec manashelf /shelf login`. Compare the terminal fingerprint with the certificate at **https://127.0.0.1:49737** before entering your one-time code. Use `docker start manashelf` to restart a stopped container. Pulling a newer image alone does not replace a running container.

## Use the published image on your LAN

For PC or tablet access, use Compose in a dedicated directory. Choose this option from the start to use the same `shelf-state` volume for all Compose updates. The standalone command above uses its own volume. Skip the standalone command if you already have a Compose library.

```sh
curl -fSLO https://raw.githubusercontent.com/Infernal-Insights/ManaReader/main/compose.pull.yaml
```

Create a `.env` file next to `compose.pull.yaml` with the existing book directory and LAN IPv4 address of your Linux server.

```dotenv
COMPOSE_FILE=compose.pull.yaml
MANA_BOOKS=/srv/books/public
MANA_BIND_IP=192.168.1.20
```

For a dedicated private mount, download [compose.private.yaml](https://raw.githubusercontent.com/Infernal-Insights/ManaReader/main/compose.private.yaml) to the same directory, change `COMPOSE_FILE` to `compose.pull.yaml:compose.private.yaml` and set `MANA_PRIVATE_BOOKS` to a separate folder outside the public library. The container needs read access and directory traversal for UID and GID 10001. **Every active paired reader can see the public mount by default.**

```sh
docker compose up -d --pull always --wait
docker compose exec shelf /shelf login
```

Open **https://192.168.1.20:49737** using your server IP, verify the certificate and follow the sign-in steps below. Keep both ports on your trusted LAN. The pull-only file pins a release for predictable upgrades. To upgrade, update the image tag in that file and rerun the Compose up command. Keep the project name, volumes, folder paths and private mount configuration unchanged.

## Build from source

Use Docker Engine with Compose v2 on Linux. The first build downloads the Dart SDK image and locked packages. If you received the source kit, put its checksum beside the archive and run these commands.

```sh
sha256sum -c ManaShelf-Docker-0.3.0.tar.gz.sha256
tar -xzf ManaShelf-Docker-0.3.0.tar.gz
cd ManaShelf-Docker-0.3.0
```

From the extracted directory or project root, create a file named `.env` next to `compose.yaml`. Replace these values with an existing folder and your Linux host’s private IPv4 address.

```dotenv
MANA_BOOKS=/srv/books/public
MANA_BIND_IP=192.168.1.20
```

**Every paired reader can see books in the public folder by default.** Start with an empty folder if you want to set up access first. Desktop folder rules are separate. For a dedicated private library, add both lines below before starting. Use a separate directory outside the public folder.

```dotenv
COMPOSE_FILE=compose.yaml:compose.private.yaml
MANA_PRIVATE_BOOKS=/srv/books/private
```

The container runs as UID and GID 10001. Give that user read and directory traversal permissions. Both library mounts are read-only. The scanner skips symbolic links, dotfiles and hidden directories starting with a dot. Keep backups and credentials outside the mounts.

```sh
docker compose up -d --build --wait
docker compose exec shelf /shelf login
```

1. On your PC or tablet, open **https://192.168.1.20:49737** using the actual IP you configured. Keep both ports on your trusted LAN. Do not forward them through your router.
2. The server creates its own certificate by default. Before entering a code, compare the certificate’s full SHA-256 fingerprint in your browser with the terminal output. If they differ, stop. If your browser cannot display or accept the verified certificate, use a trusted certificate as described below.
3. Enter the one-time sign-in code. It expires after five minutes or five failed attempts. Generating a new code replaces the previous one. Use **Link browser** in a signed-in browser to add another PC or tablet without using the terminal. Keep the dialog open until you enter the code on the other device. Closing it cancels an unused code.

Every web session has **full administrator access**, including private titles, covers and reader permissions. Share a sign-in code only with another administrator. Use **Devices** to connect a reader. The code for a browser and the invitation for a reader grant different permissions.

## Manage the shelf

- **Library** opens on public books. Choose Public, Private or Paused to filter the shelf. Tablets start in **Series** view. Tap a cover for its volumes and choose **Back to series** to return to your search and scroll position. **Books** shows individual files. Tap a book to see its folder, size and access controls. CBZ and ZIP files can show cover previews. Use **Scan library** to pick up host changes immediately.
- **Folders** shows mounted folders and server downloads. Open a parent to browse subfolders. Select **Access** to change visibility. Public allows every active paired reader. Private limits delivery to readers approved for private books. Paused stops delivery. A restrictive parent takes precedence and a dedicated private mount stays private. Making a private or paused folder public requires confirmation. A book already copied to a device stays on that device.
- **New folder** creates a destination for imports in Downloads or Private downloads on the server. Choose Private downloads to keep the destination permanently private. Create folders for mounted originals on the Linux host. Rules follow paths, so check access after moving or renaming a folder. Set access before adding sensitive files or use the dedicated private mount.
- **Connections** keeps each service available while you browse other tabs. Filter a listing, check up to 50 books on that page and choose **Import selected**. For a single file use **Import**. Choose the destination and leave the browser signed in. You can switch tabs and return to Connections to see progress or use **Stop import**. The server keeps completed files and discards unfinished ones. One batch runs per browser session. Files are limited to 2 GiB each. Duplicate filenames are skipped. Imports live in the state volume, separate from originals.
- **Devices** lets you pair, rename, pause or forget a reader. Pausing blocks transfers and progress sync. Forgetting requires pairing again. Both leave existing copies on the device. Under **Browser sessions**, you can also sign out another administrator browser without affecting its paired reader.

| Connection | What you can do |
| --- | --- |
| Komga | Browse pages and import books over HTTPS. Use an account or leave the username blank for an API key. |
| WebDAV | Browse folders and import books from the configured HTTPS server. |
| SFTP | Enter an `sftp://` address, account, password and the server’s verified SHA256 host fingerprint. |
| OPDS, RSS & Atom | Browse public HTTPS OPDS 1 catalogs or feeds and import supported direct book attachments. |
| qBittorrent | Inspect completed downloads over HTTPS. Mount a completed-books folder on Linux to include it in the library. |

For SMB, mount the share read-only on Linux and use it as a library folder. The container must be able to reach each service and verify its certificate. Supply credentials in the form fields. Keep them out of URLs and Compose files.

## Pair Mana Reader

1. In the browser choose **Devices → Pair reader**. The invitation lasts two minutes.
2. In Mana Reader choose **Library settings → Wi-Fi sync → Scan ManaShelf QR code**. Scan the browser’s QR code. Verify the displayed reader ID, set a recognizable name and choose **Allow reader** in the browser.
3. If you are using the same tablet or have no camera, choose **Enter PC address manually**. Enter the Linux host address, for example `192.168.1.20:49736`. Choose **Connect to PC**. Compare the entire code on both screens. Only when they match, allow the reader in the browser and tap **Codes match · connect** in the app.
4. Use **PC library** in Mana Reader to browse series and download books. A reader remembers one host at a time.

New readers get public access only. To grant private access, go to **Devices → Manage → Allow private delivery** and choose one of these options.

- **Choose folders** limits the reader to the selected private folders, including current and future subfolders. A paused folder stays unavailable. Permissions follow folder paths. Review a permission before reusing a path for different books.
- **All private** grants access to every active private book, including future additions. Readers already approved for private delivery in 0.2.0 retain this setting. You can narrow it per reader.

Save the setting. Set a private folder PIN and enable private delivery in Mana Reader too. Folder controls govern sharing. Protect your files on disk and your backups separately.

## Sessions, network and upgrades

Passwords, service tokens, browser tokens and pairing codes stay in memory. Signing out closes connections, stops unfinished imports and cancels outstanding invitations from that browser. Reloading the page requires a new code. Sessions expire after 30 minutes idle or eight hours total. To revoke all browser access and outstanding login codes immediately, run `docker compose exec shelf /shelf lock`.

| Setting | Default |
| --- | --- |
| `MANA_BIND_IP` | `127.0.0.1` for host-only testing. Use a private LAN IPv4 address for tablets. |
| `MANA_PORT` | `49736` for Mana Reader |
| `MANA_WEB_BIND_IP` | Same as `MANA_BIND_IP`. Set to `127.0.0.1` to restrict management to the host. |
| `MANA_WEB_PORT` | `49737` for the HTTPS console |
| `MANA_READER_IP` | Same as `MANA_BIND_IP`. The QR code needs a reachable LAN IPv4 address. |
| `MANA_SCAN_SECONDS` | `900` seconds. Set to 30 through 86400, or 0 for startup and manual scans only. |

For a trusted browser certificate, place a PEM certificate chain named `tls.crt` and its PEM key `tls.key` in a protected directory readable by UID 10001. Choose a certificate matching the name or IP you open. Add a `compose.tls.yaml` file like this and append `:compose.tls.yaml` to `COMPOSE_FILE` in `.env` (or set `COMPOSE_FILE=compose.yaml:compose.tls.yaml` if only using the public mount). Run the Compose up command again. This affects the web server only. The login command confirms you are using a custom certificate. The reader pairing identity stays unchanged.

```yaml
services:
  shelf:
    volumes:
      - /srv/manashelf/tls:/run/manashelf:ro
```

| Task | Command |
| --- | --- |
| See public counts and reader IDs | `docker compose exec shelf /shelf status` |
| Rescan all libraries | `docker compose exec shelf /shelf scan` |
| Pair manually in the terminal | `docker compose exec shelf /shelf pair` |
| Forget a reader by full ID | `docker compose exec shelf /shelf forget READER_ID` |
| Stop and retain data | `docker compose down` |
| Build and apply an update | `docker compose up -d --build --wait` |

Keep the same Compose project name, mount paths and `shelf-state` volume when upgrading. Copy your `.env` and any TLS override to the new kit. Stop the service before backing up the volume. It contains the reader and web server identities, paired reader certificates, access rules, downloaded books and reading state. Removing the volume loses these and requires pairing again. Anyone with Docker access can administer the service.

Readers syncing the same public book share reading progress, bookmarks, ratings, favorites, categories and genres. Concurrent updates are checked for conflicts. Use separate instances and volumes for independent histories.
