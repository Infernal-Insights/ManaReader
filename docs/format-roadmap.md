# File support in Mana Reader and Mana Server

Format Preview 9 adds the DRM-free formats from the [Moon+ Reader comparison](https://www.moondownload.com/). Use the preview on both devices for transfers. The existing store builds are unchanged.

In **Mana Reader → Add books** or **Mana Server → Watch folders**, choose **Supported files** to see the list and size limits. Mana Server recognizes the same extensions in subfolders, completed qBittorrent downloads, shared folders, supported feed attachments and transfers. Listing a file by its name does not guarantee that its contents are readable. Open it in Reader to check it.

## New formats

| Files | What to expect | Maximum file size |
| --- | --- | --- |
| MOBI, AZW, AZW3, PRC | Mobipocket, Kindle Format 8 and PalmDOC books. Encrypted books and KFX are unsupported. | 64 MiB |
| FB2 | FictionBook text and supported embedded images. | 64 MiB |
| DJVU, DJV | Single or bundled scans, up to 20 megapixels per page. Some codecs and documents with separate page files are unsupported. | 64 MiB |
| DOCX, ODT, RTF | Simplified reading layout. RTF is text only. Expect different pagination and table layouts. | 64 MiB |
| CHM | Offline help topics in reading order, without interactive features. | 64 MiB |
| MHT, MHTML | Multipart web archives with embedded content. | 32 MiB |
| UMD | Text books with up to 16 MiB of decompressed UTF-16 text. | 32 MiB |
| MD, MARKDOWN, HTML, HTM | Readable text and supported embedded images. External files, scripts and remote content stay inactive. | 16 MiB |

These limits apply to the new in-memory readers. Existing large comic and PDF handling is unchanged. Decoded text and embedded illustrations also have memory limits. The reader uses [Unseal](https://pub.dev/packages/unseal) for the main document parsers and local readers for [web archives](../lib/saved_web.dart) and [text UMD](../lib/umd.dart).

## What was tested

- The Android preview APK installed and launched on an Android 16 emulator with 16 KiB memory pages. A separate Android test build used the preview's receiver and reader with a Windows Mana Server sender over an emulator port forward. For each of the 23 files, the test verified the original SHA-256 digest, saved the last page, reloaded the library and rendered the first, middle and last pages. The test used local networking on one PC.
- On Windows, 23 files covering 18 extensions passed the [format checks](../test/document_formats_test.dart). Mana Server scanned the folder, Reader linked and opened each book, and the sender delivered the original bytes to a local receiver. After reloading the library, the last saved position and page were checked. The run included pages from the beginning, middle and end of bundled DjVu scans.
- The corpus combined 15 [Unseal test files](https://github.com/KaiqueFarias09/unseal/tree/4cdca298b44ed20b08985497cdd7d64f2a707e47/test/resources) with eight generated examples. AZW used a DRM-free Mobipocket sample with the AZW extension. DJV used a DjVu file with the short extension. Other tests covered damaged inputs, nested folders, saved web images and simulated RSS and Komga responses.
- To repeat the corpus check, put just the following Unseal samples into one folder. Run `flutter test "--dart-define=MANA_FORMAT_FIXTURES=<folder>" test/document_formats_test.dart` with the folder path. The tests add the eight generated examples in a temporary directory.

```text
alice-joint.mobi       alice-kf8-pg.azw3  alice-kf8.azw3
alice-old-pg.mobi      alice-old.mobi     alice.fb2
boy-iw44.djvu          cyrillic.djvu      spec-bundled.djvu
calibre-license.rtf    garden.rtf         putty.chm
synthetic.docx         synthetic.odt      synthetic-multilingual.fb2
```

## Before store release

- [ ] On physical Android and Fire tablets, import files directly and from subfolders. Send from Windows over home Wi-Fi. Reopen offline after a restart and check progress, page order and illustrations.
- [ ] Check memory usage on a low-RAM tablet with larger documents. Try more third-party AZW, PRC and UMD files, including unsupported variants.
- [ ] Verify each live download source with a permitted sample. Confirm error messages for damaged or protected files before updating the listings.

## Related Mana Server idea

- [ ] Explore [OPDS](https://opds.io/) catalog browsing and downloads under **Mana Server → Connections**. Track this separately from local file support.
