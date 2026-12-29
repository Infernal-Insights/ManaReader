# Mana Reader store submission

The Google Play test release is free. The Amazon Fire tablet launch uses a one-time U.S. list price of **$1.00** for the full reader. Both versions are ad-free and work without a Mana Reader account or computer. Import books directly on the device or receive them over Wi-Fi for offline reading. Reading progress, ratings, and categories are saved on the reading device. The Windows app includes Mana Server.

## Listing information

- **Name** Mana Reader
- **Apple subtitle** Offline Manga & Comic Reader
- **Google Play short description** Read and organize your own manga, comics and books offline.
- **First screenshot** Import a whole folder. Show the real folder picker or import review.
- **Second screenshot** Browse by series and genre. Show the real library with a sample collection.
- **Third screenshot** Read offline. Show a page cleared for promotional use in the reader.
- **Fourth screenshot** Send books from a PC. Show the transfer dialog on the device.
- **Support URL** https://www.manareader.com/support/
- **Privacy URL** https://www.manareader.com/privacy/
- **Windows download** https://www.manareader.com/windows/

### Description

Turn your manga and comic folders into a library you can browse. Import the files you already own, organize them by series, genre, or category, and read offline. Mana Reader works with DRM-free CBZ and image ZIP archives, CBR, PDF, EPUB, and other supported file types.

- Import files, folders, and subfolders. Select a folder on your device and review how much space the offline copies will use.
- Browse series and combine genre, subgenre, and category filters.
- Read right to left or left to right, zoom, and resume on the same device.
- Use Mana Server on Windows to manage your library and send selected volumes over your home Wi-Fi.

### Reviewer notes

Choose **Add books** to open a local DRM-free book in a supported format. No account or server is needed to use the core reader. The first book includes a dismissible guide to reading controls. Use **Add books → Receive over Wi-Fi** with a computer on the same trusted network to verify a transfer. Reading state is local. Optional server connections, RSS and Atom feeds, downloads and catalog matching are managed separately in Mana Server on Windows.

## Build and handoff

Use package and bundle identifier `com.infernalinsights.manareader` after confirming the app records in the developer consoles. Upload build numbers must increase. The Android tester build is 1.0.0 (7). Run `tool/build-android-release.ps1` with the existing upload key to build the signed AAB and APK. No signing files belong in the repository.

- **Google Play** Upload the production-signed AAB to a closed track first. Use Play App Signing and retain the local upload key. Confirm the generated splits on an API 36 16 KB test device or emulator. Maintain the required tester cohort before applying for production access if the account requires it.
- **Amazon Appstore** Set **App Setup → Pricing and Availability → Paid** with a base list price of **USD 1.00**. Complete the payment, banking and tax details in the developer profile. The store handles payment at download. Build 7 has no in-app purchases, subscriptions or ads. Verify the U.S. list price before submission. [Amazon pricing instructions](https://developer.amazon.com/docs/app-submission/add-pricing-and-availability-details)
- **Fire tablet testing** Upload the APK to the Fire OS track and use Live App Testing. Verify the store-delivered build on a stock Fire tablet, including storage access, interrupted transfers, and offline opening. Capture device screenshots before production submission.
- **Apple App Store** Build a signed archive on macOS with an accepted Xcode and SDK and pass `--dart-define=MANA_STORE_BUILD=true` plus the verified `DESKTOP_URL`. Test iPhone and iPad through TestFlight. Check Files-provider folder access and the Local Network prompt on real devices. Generate the archive privacy report and assess export compliance for bundled SMB and SSH encryption. Complete Apple’s questionnaire from the tested build.
- **Windows** Build the per-user x64 MSI in a clean checkout and verify its shortcuts and shell commands with `tool/test-windows-installer.ps1`. Test installation, opening a comic and an EPUB from Explorer, Wi-Fi sending and uninstallation. Publish the unsigned MSI and its SHA-256 file. Keep the Store MSIX separate.
- **Publisher** Supply a monitored contact email for each store listing and configure account verification, listing territories, and review submissions. Answer privacy and content forms using the final binaries and disclosures. Initial public releases target the U.S. Update the website with each verified live store URL.

## Release QA

- Import files and nested folders with CBZ, ZIP, CBR, EPUB, and PDF fixtures. Include repeated files, one corrupt archive, removed access, and too little storage. Check the result counts and verify that removing an entry preserves linked originals.
- Open the sample and imported books, change reading direction, rotate, close the app, and reopen offline. Verify resume, filters, and a signed upgrade that preserves categories and progress.
- On a trusted local network, send and import from Windows over Wi-Fi and use Mana Server on Windows to connect to a read-only SMB share and a test SFTP server. Verify wrong details, cancellations, disconnected servers, and refused local-network permission recover through the normal UI.
- Devices that installed the earlier debug APK use a different certificate. Keep the original archives and confirm any app-private copy or reading data you need has been saved before uninstalling the preview. Updates within a store must keep the same identity and the store’s signing chain.
- Record each console's actual status. Beta distribution, a successful archive upload, production submission, and public availability are separate steps.
