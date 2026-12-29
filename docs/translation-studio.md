# Mana Server • Translation Preview 29

Finish any running transfers or translations and close your older Windows preview. Open **Mana Server** in the Translation Preview 29 folder. Your existing Windows library and tablet pairing carry over. No tablet update is needed.

## Revisit pages that were skipped

Open the book in **Translation studio** and run **Page range** or **Translate this book** again. Mana Server keeps saved translations and retries the unsaved pages. Check **Review pages** when the job finishes. A skipped page can mean OCR found no readable text, saw mostly Latin letters, or could not confirm Japanese dialogue. You can still select a bubble by hand.

The Windows x64 preview includes a local [Manga OCR](https://github.com/kha-white/manga-ocr) model for faint or short dialogue. When the usual scans come up empty, it checks up to 12 candidate speech bubbles on the CPU. It can take several extra seconds. Pages recovered this way are flagged for review. Compare the Japanese with the page before relying on it. Some bubbles may still be missing, out of order or misread.

## Automatic setup

Choose **Translate** on your Windows PC. ManaTranslate uses the local TranslateGemma 4B model. On first launch, Mana Server checks your graphics adapters and tests three built-in Japanese lines. This check uses no library content. It runs in the background and leaves your books and Wi-Fi sync available.

The Windows reader, Mana Server and its built-in Wi-Fi server share the result. Mana Server uses the GPU when possible, supports partial acceleration and works on CPU-only computers. If Ollama is busy or unavailable, setup can try again when you open the studio.

To see the median time per line or repeat the test, open a book in **Translation studio → Advanced settings → Run check again**. The three test lines check a number, a time reference and a negative command. These checks can catch obvious mistakes. They cannot measure how accurate every translation will be.

Turn off **Automatic hardware and context** to adjust the context or use CPU only for the current studio session.

## Try one page

1. Start Ollama on this PC. If TranslateGemma 4B is missing, run `ollama pull translategemma:4b` once in PowerShell.
2. In **Mana Server → Files**, select one comic or PDF and click **Translate**. In a narrow window, use **More book actions → Translate**. **Link and open** adds a reference to a watched file. You can also use **Connections → Translation studio** to open a book already in your main library.
3. Choose a page with dialogue. Leave **Automatic** on. Click **Translate page** to scan and translate, or use **Scan page** to check the Japanese first. Click **Translate to English** after editing the Japanese.
4. Read through the English draft and choose **Save to this page**. Open that page in Mana Reader and tap **English** to read it alongside the art.

## Choose how much dialogue to include

Automatic starts with **16K context**. The context menu sets how much room Ollama reserves for the instructions, series notes, nearby dialogue, current text and response. The app sends only nearby lines that can help with the current translation. A larger context uses extra memory.

| Context | Earlier lines | Following lines |
| --- | ---: | ---: |
| 16K | Up to 6 | Up to 2 |
| 8K | Up to 3 | Up to 2 |
| 4K | Up to 1 | Up to 1 |

Earlier dialogue can include Japanese text saved on the two preceding pages of the same volume. A missing page breaks that history. Following dialogue comes from the current page. A manual bubble uses the dialogue already in your draft and earlier pages. Long references are shortened to keep the nearest lines. Each bubble still gets its own English translation. Approved corrections take priority.

If the PC is low on memory, try **8K context** or **4K context**. The selection applies to new translations in the current studio session. Background jobs keep their selection on retry and resume. A new studio session and the Windows reader's whole-book shortcut use 16K. Existing saved pages are skipped. For a new draft of a saved page, open it and choose **Translate to English**.

## Check the automatic translation

Mana Server looks for speech bubbles and reads them in Japanese manga order, starting at the upper right. Nearby lines can help resolve ambiguous dialogue. If the full-page scan missed text, the studio can recover likely Japanese from separate bubbles. Irregular panels, handwriting, sound effects and text on dark art can still be missed or misread.

Expand **Review pages** to revisit unclear scans or questionable translations. The translator checks for missing preferred names, time references, numbers, leftover Japanese and unusually short output. It tries again once when these checks flag a problem. Review flags for saved pages survive a restart. Correct the text and save, or choose **Mark reviewed** if it already looks right.

ManaTranslate checks for a lost negative command in reported speech. It also checks short replies that unexpectedly switch who the conversation is about. For example, if you save 葵 as Aoi under **Character or nickname**, a reply to “Where’s Aoi?” can use Aoi’s name instead of guessing a pronoun. This works for a limited set of questions and replies about location, activity or return time, including questions about family members. ManaTranslate keeps the original Japanese and approved translations intact. Look under **Review pages** if a retry still looks uncertain.

Only Windows performs translation. File handling and text recognition can use the CPU even when Ollama runs the translator on your GPU.

## Remember a correction across volumes

1. Correct an English line and check **Remember corrected lines for this series** before saving. When translating one bubble manually, you can also check **Remember this line when I save the page**. Keep a blank line between bubbles so the app can match the Japanese and English.
2. For a name, nickname, location or ability, open **Series memory → Add entry**. Enter the original Japanese and your preferred spelling. Use **Relationship** or **Speaking style** to give the model short notes about a character. Choose how to handle honorifics such as *-san* and *-kun*.
3. Choose **Done**, then **Save memory**. A matching corrected line reuses your exact wording. Names, honorifics and notes guide new translations. You can search, edit and remove entries in **Series memory**.

Series memory follows the same grouping as the Windows library. Check that volumes share a series title. Changing a series title can change which memory it uses. Memory stays in the main library on this PC, separate from each book and from portable backups. Removing a volume leaves its shared series entries available. To change an existing saved page, open that page in the studio and generate a fresh draft.

## Fix a tricky speech bubble

Zoom in, choose **Select bubble**, then drag a box around one block of lettering. Choose **Vertical** or **Horizontal** to rescan it. Check the Japanese, click **Translate to English**, edit the result and choose **Add to draft**. When you already have a page translation, **Start fresh** rebuilds the draft in your chosen order and **Append** adds to the end.

Repeat in reading order. Use **Undo bubble** to remove the last selection. Toggle **Preview English on the page** to compare with the original. Save before changing pages. **Reset draft** restores your last save. To remove a saved translation, clear the English field and choose **Remove translation**.

## Let the PC work through a chapter

Choose **Page range** and enter the first and last page, or click **Translate this book**. Saved pages are skipped. Leave the Windows app running and continue reading. The progress bar shows what is happening. **Details** includes startup and page errors. **Stop translation** preserves completed pages. **Resume** and **Retry** revisit interrupted or failed pages in this run. If you close the app, start the range again.

Open **Review pages** in the studio after the job to revisit failures and pages with no clear Japanese. Covers and artwork often appear there. Check names, slang and speaker order before relying on a translation.

Translation runs on the Windows PC for main-library comics and PDFs. Your original files stay intact. The studio keeps Japanese text and bubble placement locally. Paired readers and portable backups receive saved English text. The tablet displays that text with the original page and runs no translation model.
