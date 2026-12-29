# Mana Server for Docker

Mana Server runs a library service and a web console on Linux AMD64 or ARM64. Manage it from a PC or tablet. Docker Compose starts exactly two containers, **Mana Server** and **Ollama**. Mana Reader runs on your devices.

## Start a new server

For an empty library with imports through **Connections**, run this on a Linux host with a recent [Docker Compose that supports OCI packages](https://docs.docker.com/compose/how-tos/oci-artifact/). No account, checkout or setup files are required.

```sh
docker compose -f oci://ghcr.io/manareader/manaserver:compose up --wait
```

If prompted, review the package and its two services. Docker downloads Mana Server and the required Ollama image, starts them in the background and waits for both services to be healthy. The default binds both ports to the Docker host. The versioned package for this release is `ghcr.io/manareader/manaserver:compose-0.5.0`.

**For a PC or tablet on the same trusted network**, use the command below on the Docker host. Replace `192.168.1.20` with its LAN IPv4 address. Keep the same settings each time you start or update. Do not forward either port through the router.

```sh
MANA_BIND_IP=192.168.1.20 docker compose -f oci://ghcr.io/manareader/manaserver:compose up --wait
```

Get a one-time administrator code on the Docker host.

```sh
docker exec manaserver /manaserver login
```

Open **https://127.0.0.1:49737** on that host, or [sign in from your LAN](#sign-in-from-the-lan) using its configured address. Compare the browser certificate’s SHA-256 fingerprint with the terminal before entering the code. Import books through **Connections** and [pair your readers](#pair-mana-reader). For private books, choose **Private downloads**.

The quick install uses the `manaserver-quick` project with volumes `manaserver-quick_shelf-state` and `manaserver-quick_ollama-data`. To stop it and keep your data, run the following.

```sh
docker compose -f oci://ghcr.io/manareader/manaserver:compose down
```

For the other examples in this guide, replace `docker compose exec manaserver` with `docker exec manaserver` and use `docker compose -f oci://ghcr.io/manareader/manaserver:compose` for other Compose commands. Host mounts and custom TLS files require the file-based setup below.

## Install with a books folder

Choose this setup for folders already on disk or a Compose v2 installation without OCI support. It uses its own data volume and the same default ports. Choose one setup per host. If you have the **Mana Server source kit**, [build from the included files](#build-from-source). Already have a library? [Keep its data volume when upgrading](#upgrade-an-existing-library).

For a published release, run the following on the Docker host. This creates an empty library available only on that computer, checks the [Compose file](https://raw.githubusercontent.com/ManaReader/ManaServer/main/compose.pull.yaml) for both services, then pulls the images and waits until both are healthy.

```sh
mkdir manaserver && cd manaserver && mkdir books &&
  curl -fsSL https://raw.githubusercontent.com/ManaReader/ManaServer/main/compose.pull.yaml -o compose.yaml &&
  docker compose up -d --pull always --wait manaserver ollama
```

To download both images without launching them, run `docker compose pull` in that directory. A single `docker pull` only retrieves one image. Mana Server requires the Ollama API at startup.

```sh
docker compose exec manaserver /manaserver login
```

Open **https://127.0.0.1:49737** on the host. Verify the certificate fingerprint against the terminal before entering the one-time code. For a server without a desktop, configure LAN access below.

## Use a PC or tablet on the LAN

For a [one-command install](#start-a-new-server), use the command with `MANA_BIND_IP` above.

For a file-based install, create a file named `.env` beside `compose.yaml`. Replace the example values with the server’s LAN IPv4 address and an existing public book folder on the host. Omit `MANA_BOOKS` to use the empty `books` directory next to the Compose file.

```dotenv
MANA_BIND_IP=192.168.1.20
MANA_BOOKS=/srv/books/public
```

**Every active paired reader can see the public mount by default.** For a dedicated private folder, download the [private mount file](https://raw.githubusercontent.com/ManaReader/ManaServer/main/compose.private.yaml) beside `compose.yaml` and append both lines to `.env`.

```dotenv
COMPOSE_FILE=compose.yaml:compose.private.yaml
MANA_PRIVATE_BOOKS=/srv/books/private
```

Choose separate folders outside one another. Both library mounts are read-only. Give UID and GID 10001 read and directory traversal access. The scanner skips symbolic links, dotfiles and hidden directories starting with a dot. Keep backups and credentials outside these folders.

```sh
docker compose up -d --wait manaserver ollama
docker compose exec manaserver /manaserver login
```

## Ollama

Compose pulls the official [Ollama image](https://docs.ollama.com/docker) pinned to version 0.40.26 and its multi-architecture digest. Mana Server waits for a healthy Ollama service, checks the model list before opening its ports and reports an unhealthy container if the API becomes unavailable. On the **Connections** tab, choose **Check** next to Ollama to refresh the local model count.

Ollama has a separate `ollama-data` volume, no library mounts and no port published on the host. Cloud features are disabled. The health check sends no book information. A new install can have zero models. Downloading the container image does not install a model or enable automatic library analysis.

```sh
docker compose ps
docker compose exec ollama ollama list
```

If Ollama is offline, run `docker compose up -d --wait` to bring both services back. Leave port 11434 unpublished.

## Upgrade an existing library

Back up your existing data volume and configuration first. Keep the same book paths, private mount, reader port, TLS files and Compose project name. Never run `docker compose down -v` during an upgrade.

**One-command install** — Repeat the [original start command](#start-a-new-server) with the same LAN settings and the rolling `:compose` tag. Check your existing library and readers. If you used a local Compose file, stay with that setup to reuse its volumes and mounts.

### File-based and legacy installations

- **Existing Compose installation** — From the original directory, run `docker compose down` with the old files in place. Keep your `.env` and replace the Compose files, including the private overlay if used. When upgrading from ManaShelf 0.3.0, set `COMPOSE_PROJECT_NAME=manashelf` in `.env` unless you already chose another project name. The existing `shelf-state` volume contains the server identities, access rules, pairings, imports and reading state. Change the service key in custom overlays from `shelf` to `manaserver`. If you keep the filename `compose.pull.yaml`, keep that filename in `COMPOSE_FILE` too.
- **Previous standalone container** — Stop the old container first. The standalone command used a volume called `manashelf-data`. Confirm its name with `docker volume inspect manashelf-data`. In the new Compose file replace the final top-level `volumes` section with the following to reuse that volume. Do not change the service mounts.

```yaml
volumes:
  shelf-state:
    external: true
    name: manashelf-data
  ollama-data:
```

Run `docker compose config` to check your volume name, port bindings and private mount. Run `docker compose up -d --pull always --wait` with the published Compose file. Verify the existing library and paired devices before retiring old files. For later releases update the pinned image versions and repeat the checks.

## Build from source

For the current development version, clone the [Mana Server repository](https://github.com/ManaReader/ManaServer) and run the following in a new folder. Configure the [LAN address](#use-a-pc-or-tablet-on-the-lan) in `.env` before starting the server for other devices.

```sh
git clone https://github.com/ManaReader/ManaServer.git
cd ManaServer
mkdir books
docker compose up -d --build --wait
docker compose exec manaserver /manaserver login
```

The source kit builds Mana Server and pulls the same required Ollama image. Place the checksum beside the archive, then run these commands.

```sh
sha256sum -c ManaServer-Docker-0.5.0.tar.gz.sha256
tar -xzf ManaServer-Docker-0.5.0.tar.gz
cd ManaServer-Docker-0.5.0
mkdir books
docker compose up -d --build --wait
docker compose exec manaserver /manaserver login
```

The first build downloads the Dart SDK image and locked packages. Open **https://127.0.0.1:49737** on the host and compare the certificate fingerprint before entering the code. To use the console from another device, follow the LAN steps above. The kit already includes the matching private folder overlay.

## Sign in from the LAN

1. On your PC or tablet, open **https://192.168.1.20:49737** using the actual IP you configured. Keep both ports on your trusted LAN. Do not forward them through your router.
2. The server creates its own certificate by default. Before entering a code, compare the certificate’s full SHA-256 fingerprint in your browser with the terminal output. If they differ, stop. If your browser cannot display or accept the verified certificate, use a trusted certificate as described below.
3. Enter the one-time sign-in code. It expires after five minutes or five failed attempts. Generating a new code replaces the previous one. Use **Link browser** in a signed-in browser to add another PC or tablet without using the terminal. Keep the dialog open until you enter the code on the other device. Closing it cancels an unused code.

Every web session has **full administrator access**, including private titles, covers and reader permissions. Share a sign-in code only with another administrator. Use **Devices** to connect a reader. The code for a browser and the invitation for a reader grant different permissions.

## Manage Mana Server

- **Library** opens on public books. Choose Public, Private or Paused to filter the shelf. Tablets start in **Series** view. Tap a cover for its volumes and choose **Back to series** to return to your search and scroll position. **Books** shows individual files. Tap a book to see its folder, size and access controls. CBZ and ZIP files can show cover previews. Use **Scan library** to pick up host changes immediately.
- **Folders** shows mounted folders and server downloads. Open a parent to browse subfolders. Select **Access** to change visibility. Public allows every active paired reader. Private limits delivery to readers approved for private books. Paused stops delivery. A restrictive parent takes precedence and a dedicated private mount stays private. Making a private or paused folder public requires confirmation. A book already copied to a device stays on that device.
- **New folder** creates a destination for imports in Downloads or Private downloads on the server. Choose Private downloads to keep the destination permanently private. Create folders for mounted originals on the Linux host. Rules follow paths, so check access after moving or renaming a folder. Set access before adding sensitive files or use the dedicated private mount.
- **Connections** keeps each service available while you browse other tabs. Filter a listing, check up to 50 books on that page and choose **Import selected**. For a single file use **Import**. Choose the destination and leave the browser signed in. You can switch tabs and return to Connections to see progress or use **Stop import**. The server keeps completed files and discards unfinished ones. One batch runs per browser session. Files are limited to 2 GiB each. Duplicate filenames are skipped. Imports live in the state volume, separate from originals.
- **Devices** lets you pair, rename, pause or forget a reader. Pausing blocks transfers and progress sync. Forgetting requires pairing again. Both leave existing copies on the device. Under **Browser sessions**, you can also sign out another administrator browser without affecting its paired reader.

| Connection | What you can do |
| --- | --- |
| Ollama | Check the required local service and see the number of installed models. |
| Komga | Browse pages and import books over HTTPS. Use an account or leave the username blank for an API key. |
| WebDAV | Browse folders and import books from the configured HTTPS server. |
| SFTP | Enter an `sftp://` address, account, password and the server’s verified SHA256 host fingerprint. |
| OPDS, RSS & Atom | Browse public HTTPS OPDS 1 catalogs or feeds and import supported direct book attachments. |
| qBittorrent | Inspect completed downloads over HTTPS. Mount a completed-books folder on Linux to include it in the library. |

For SMB, mount the share read-only on Linux and use it as a library folder. The container must be able to reach each service and verify its certificate. Supply credentials in the form fields. Keep them out of URLs and Compose files.

## Pair Mana Reader

### Open pairing for a trusted home network

Open pairing is optional and starts off. Use Mana Server 0.5.0 or later with a version of Mana Reader that supports Open pairing. For older readers, leave approval on and follow the steps below.

1. Set the [LAN address](#use-a-pc-or-tablet-on-the-lan) for your server. In the signed-in console, select **Devices → Open pairing → Turn on**.
2. On each phone or tablet, tap **Mana Server** or **Library settings → Wi-Fi sync**. Choose the server, or enter the **Reader address** shown under Devices, such as `192.168.1.20:49736`. Docker networking can prevent automatic discovery.
3. The library opens without a QR code, comparison code or server approval. Refresh **Devices** to see the new reader.

Anyone who can reach the reader service on your local network can join and sync public books and reading progress. Keep the service on a trusted LAN. Private delivery and administrator login remain separate. Do not forward the reader port to the internet.

This setting survives restarts. **Require approval** stops new instant pairings and keeps existing readers paired. To stop an individual device while Open pairing is enabled, choose **Manage → Pause access**. A forgotten device can join again for public access.

### Pair with approval (default)

1. In the browser choose **Devices → Pair reader**. The invitation lasts two minutes.
2. In Mana Reader choose **Library settings → Wi-Fi sync → Scan Mana Server QR code**. Scan the browser’s QR code. Verify the displayed reader ID, set a recognizable name and choose **Allow reader** in the browser.
3. If you are using the same tablet or have no camera, choose **Enter server address manually**. Enter the Linux host address, for example `192.168.1.20:49736`. Choose **Connect to server**. Compare the entire code on both screens. Only when they match, allow the reader in the browser and tap **Codes match · connect** in the app.
4. Use **Mana Server** in Mana Reader to browse series and download books. A reader remembers one host at a time.

### Private delivery

New readers get public access only. To grant private access, go to **Devices → Manage → Allow private delivery** and choose one of these options.

- **Choose folders** limits the reader to the selected private folders, including current and future subfolders. A paused folder stays unavailable. Permissions follow folder paths. Review a permission before reusing a path for different books.
- **All private** grants access to every active private book, including future additions. Readers already approved for private delivery in 0.2.0 retain this setting. You can narrow it per reader.

Save the setting. Set a private folder PIN and enable private delivery in Mana Reader too. Folder controls govern sharing. Protect your files on disk and your backups separately.

## Sessions, network and upgrades

Passwords, service tokens, browser tokens and pairing codes stay in memory. Signing out closes connections, stops unfinished imports and cancels outstanding invitations from that browser. Reloading the page requires a new code. Sessions expire after 30 minutes idle or eight hours total. To revoke all browser access and outstanding login codes immediately, run `docker compose exec manaserver /manaserver lock`.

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
  manaserver:
    volumes:
      - /srv/manaserver/tls:/run/manashelf:ro
```

| Task | Command |
| --- | --- |
| See Ollama status, public counts and reader IDs | `docker compose exec manaserver /manaserver status` |
| Rescan all libraries | `docker compose exec manaserver /manaserver scan` |
| Pair manually in the terminal | `docker compose exec manaserver /manaserver pair` |
| Allow Open pairing on a trusted LAN | `docker compose exec manaserver /manaserver pairing open` |
| Require approval for new readers | `docker compose exec manaserver /manaserver pairing approval` |
| Forget a reader by full ID | `docker compose exec manaserver /manaserver forget READER_ID` |
| Stop and retain data | `docker compose down` |
| Rebuild from source | `docker compose up -d --build --wait` |

Keep the same Compose project name, mount paths and `shelf-state` volume when upgrading. Copy your `.env` and any TLS override to the new kit. Stop the service before backing up the volume. It contains the reader and web server identities, paired reader certificates, access rules, downloaded books and reading state. Removing the volume loses these and requires pairing again. Anyone with Docker access can administer the service.

Readers syncing the same public book share reading progress, bookmarks, ratings, favorites, categories and genres. Concurrent updates are checked for conflicts. Use separate instances and volumes for independent histories.
