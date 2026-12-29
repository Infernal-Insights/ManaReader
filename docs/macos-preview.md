# Mana Reader and Mana Server for Mac

The Mac preview shares the Flutter app, Mana Server manager, and Dart library with Windows. It targets Apple silicon and macOS 13 or later. The Xcode product is `Mana Reader.app`. Open Mana Server from the library to use the Connections tab. No server is required.

## Test on a Mac

Use a fresh user account with a graphical desktop, Xcode, CocoaPods, CMake and Flutter 3.44.1 on PATH. Use a local test collection. No provider account or signing keys are needed for these checks.

```bash
bash tool/check-macos.sh
bash tool/package-macos.sh --test
open "build/macos/Build/Products/Release/Mana Reader.app"
```

The first command generates icons from the reader artwork, builds and smoke-tests a pinned WebP encoder, builds the release app, verifies the local signature and runs the Flutter and native bookmark tests. The test script re-signs only ad-hoc previews with the library validation exception needed to load bundled frameworks without a Team ID. CI launches the release app and checks it stays open. The second command produces a test-only DMG and a checksum in `build/dmg`. The **macos** job on the pull request runs these checks on an arm64 GitHub-hosted runner. Its temporary artifact is for build verification. Do not redistribute the test DMG or disable Gatekeeper.

## Interactive checks

The same steps work on a rented Apple silicon desktop or in a Grok Build macOS Cloud Agent. Start from the pull request branch. In Grok Build select the repository, **Run on → Cloud → macOS**, then choose Xcode 26.6 if available. Use this task for a disposable VM. Keep real libraries and credentials off the VM.

> Work in the current checkout. Do not push, publish, or change signing settings. Use Flutter 3.44.1, Xcode, CocoaPods and CMake. Run the three commands in the Test on a Mac section of docs/macos-preview.md, then run the interactive checks below with a disposable two-page CBZ made from copies of assets/manareader.png and assets/manaserver.png. Return the commit SHA, macOS version, screenshots, pass/fail for each check and the first error for any failure. Identify any tests you could not run.

1. Open the sample comic, navigate to page two and return to the library. Resize the window and open Mana Server from the compact toolbar.
2. Copy the sample to a folder outside the app container. Include a subfolder with a Unicode name. Watch the parent in Mana Server. Choose **Add to Mana Reader → Read in place**. Verify the original bytes and modification dates are unchanged.
3. Quit and relaunch the same build. Confirm the watched folder and linked comic reopen without a second picker. Stop watching the folder and relaunch again. A linked comic should still open. Remove the link and confirm the original survives.
4. Choose individual files through **Add books**, check **Copy into library**, and confirm the copy opens with the source offline. For a disconnected linked source, reconnect and reselect the same path. Check that saved reading progress survives.
5. Export a tablet copy into a chosen folder. Verify the output opens and keeps page order. Repeat with an existing name and verify that the original file remains unchanged.
6. Link a book in the private library. Quit, relaunch, unlock that library and check that the book still opens. Choose a separate folder in Connections for downloads. Verify a new download works after relaunch and that changing the destination leaves previous books readable.
7. On a trusted network transfer a sample to a test tablet. Confirm receiving and sending on release builds. If the VM cannot reach the tablet, record the check as untested. Never expose the transfer port to the internet.

## Windows regression check

Run the **test** job on the same commit. It builds Windows and tests the bundled Windows encoder. On a clean Windows account, open a copy of an existing library, verify its links, saved titles, ratings and reading positions, then import and export a test book. Never run these checks on the only copy of a collection.

## Publish a Developer ID build

Use a trusted release Mac with an Apple Developer ID Application certificate and a notarytool Keychain profile. Keep credentials out of pull requests and logs.

1. Validate the same revision on Windows and macOS. Set `MANA_MAC_SIGN_IDENTITY` to the Developer ID Application identity and `MANA_NOTARY_PROFILE` to the Keychain profile name. Rebuild with `bash tool/bundle-macos-webp.sh` so the nested helper uses that identity.
2. In Xcode open `macos/Runner.xcworkspace`, select the Runner scheme and the distribution team. Archive with hardened runtime and library validation enabled. Export a signed, notarized Developer ID app. Staple the ticket and check the app on a second Mac. Use `MANA_MAC_APP` to point to this exported .app.
3. Run `bash tool/package-macos.sh --release`. It checks the app, creates the DMG, signs it, submits it to Apple, staples the ticket, verifies the result and computes the final SHA-256. Do not rename the test-only image for release.
4. Publish only the verified release DMG and checksum to a versioned GitHub release. Keep the existing Windows asset and tag available. Verify the public download and install on a fresh Mac.
5. Run `python3 tool/promote_macos.py URL SHA256` with the GitHub DMG asset URL and the final digest. It checks the URL, image trailer and downloaded bytes. It does not validate Apple's signature. Run `python3 -B -m unittest discover -s tool -p 'test_*.py'` and review the site diff. Merge the site changes only when ready for the public download.
