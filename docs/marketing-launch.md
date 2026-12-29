# Mana Reader marketing and launch plan

## Who to reach first

Start with people who already have manga or comics scattered across folders on a Windows PC or NAS and want to read selected volumes on a tablet. Fire owners with CBZ and ZIP archives are the first audience. Android tablet readers are the next audience. Use the iPad release to reach the same kind of collector.

The Fire tablet launch tests a **$1.00 USD one-time purchase** of the full reader. The Google Play test stays free. Both versions are ad-free. The main demonstration starts with a nested folder, ends with a page open on a tablet, and makes it clear where the original books live. Mana Server is the library manager built into Mana Reader for Windows.

For the first 30 days after public release, record U.S. paid app sales and returns each week in [My Reports → Sales Units](https://developer.amazon.com/docs/reports-promo/sales-reports). Record the displayed price and any promotions alongside sales. Check listing traffic where available before interpreting a quiet week as evidence about the price.

## Website

### Homepage copy

> **Your manga folders, ready to read.**
>
> Turn the manga and comics you already own into a library you can browse. Send the volumes you want from Windows to your tablet over Wi-Fi and read them offline.

Put a 25–35 second screen recording beside the headline. Show a nested sample collection on Windows, Mana Server finding books in subfolders, two volumes selected for transfer, and one opening right to left on a real tablet. End on the tablet library grouped by series. Use fictional titles and original or licensed artwork throughout.

- **Before public release** link **Download Windows preview** to the existing Windows page. Add **Join the Android beta** when the testing invitation is ready. For unreleased platforms, offer **Email me when it’s ready** only once a monitored, opt-in signup exists. Ask for email and platform.
- **After each release** show that platform’s official store link and keep **Get Mana Server for Windows** visible. Link directly to the relevant store from each device guide. Keep the website usable for visitors on any platform.
- **Below the demo** show three steps with actual screenshots. Use **Add a book or folder**, **Browse by series and genre**, and **Read offline**. Give the Windows companion its own short section with a download link and a direct link to setup. Show the same information in text alongside the video.
- **Open your first book.** Show how to pick an existing book with **Add books** or import a whole series with **Add a folder**.
- **Answer before download** explain what files open, where books are stored, whether a Windows PC is needed, and how transfer works. Windows can read from folders in place. Files imported on Android and Fire and books received over Wi-Fi use storage on the receiving device. Reading progress is saved on the reading device. A user can also send a file from a desktop browser on the same trusted network.

The [current homepage](https://infernal-insights.github.io/ManaReader/) and [Windows setup page](https://infernal-insights.github.io/ManaReader/windows/) are live. Use them for links until the custom domain resolves to the Mana Reader site over HTTPS. At planning time, manareader.com still shows a Porkbun landing page. Add descriptive page titles and a sitemap when the guides are published. [Google Search Essentials](https://developers.google.com/search/docs/essentials)

## App store copy

| Store | Display name | Short listing copy |
|---|---|---|
| Amazon Appstore | Mana Reader: Manga & Comics | Read your own manga and comics offline on your tablet. Import CBZ, ZIP and PDF files, browse by series or genre, and send books from Windows over Wi-Fi. |
| Google Play | Mana Reader: Manga & Comics | Import whole folders and read your own manga, comics and books offline |
| Apple App Store | Mana Reader | Offline Manga & Comic Reader |

The Google Play title and short description fit its 30- and 80-character fields. The Apple subtitle fits its 30-character field. Reserve the final titles in the developer consoles. [Google Play listing requirements](https://support.google.com/googleplay/android-developer/answer/9859152?hl=en) · [Apple product page guide](https://developer.apple.com/app-store/product-page/) · [Amazon listing guide](https://developer.amazon.com/docs/app-submission/asset-guidelines)

### Opening description

> Turn your manga and comic folders into a library you can browse. Open DRM-free CBZ, image ZIP, CBR, PDF and EPUB files. Group books by series, find something by genre, and pick up where you left off on your device. Read manga right to left or switch directions for comics. Use the optional Mana Server companion built into Mana Reader for Windows to send selected volumes over your home Wi-Fi.

Follow with the supported format list and one sentence on optional connections that have passed testing in the submitted build. The local reader, organized library, and PC-to-tablet transfer are the launch features. Use the [submission draft](store-submission.md) for platform-specific reviewer notes and verified capabilities.

### Screenshot sequence

| Position | Caption | Screen to capture |
|---|---|---|
| 1 | Browse by series and genre | A populated tablet library with fictional covers and clean series names |
| 2 | Read manga right to left | An original comic page open in the reader with the direction control visible |
| 3 | Import a whole folder | The import result showing books found in subfolders, on devices where this passes testing |
| 4 | Send books from Windows | The actual mobile transfer UI, with an example address and code |
| 5 | Pick up where you left off | The library or reader showing saved progress on that device |

Capture stock Fire OS screenshots for Amazon, phone and tablet layouts for Google Play, and iPhone and iPad sizes for Apple. Use the localized UI of each submitted build. If a platform’s folder picker needs a different workflow, use a supported import screen and adjust the caption. Prepare the website video and a captioned short clip from the same recording session. [Google Play preview assets](https://support.google.com/googleplay/android-developer/answer/9866151?hl=en) · [Apple screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications) · [Amazon screenshot specifications](https://developer.amazon.com/docs/app-submission/asset-guidelines)

## Where to find the first readers

| Priority | Channel | What to publish or ask for |
|---|---|---|
| 1 | Closed beta | Use the paid Android cohort for the Play test. Also recruit 10–15 readers who already manage their own files, including a Fire owner and someone who uses a NAS. Ask them to open one of their books, add a folder they already use, and tell us where they got stuck. [Google Play closed testing](https://support.google.com/googleplay/android-developer/answer/14151465?hl=en) · [Android beta tester community](https://www.reddit.com/r/droidapptesters/) |
| 2 | Search and YouTube | Publish three guides. Use **How to read CBZ and ZIP comics on a Fire tablet**, **How to send comics from Windows to a tablet over Wi-Fi**, and **How to organize a manga library without moving files on Windows**. Each guide should solve the task with screenshots, link to the appropriate store or preview, and show the import steps. Publish the Wi-Fi demo with steps in the description. |
| 3 | Collector and self-hosted communities | Post the Android launch demo in r/droidappshowcase after checking its current posting rules. Ask about posting the tutorial in MobileRead’s Fire or Android forum. After testing Komga on real hardware, publish a separate import-for-offline guide and request consideration for the Komga third-party directory. [Android showcase rules](https://www.reddit.com/r/droidappshowcase/comments/1w4svre/please_read_before_posting/) · [MobileRead Fire forum](https://www.mobileread.com/forums/forumdisplay.php?f=243) · [MobileRead Android forum](https://www.mobileread.com/forums/forumdisplay.php?f=225) · [Komga directory](https://komga.org/docs/community/) |
| 4 | Small creators and reviewers | Pitch five to ten people who have already covered Fire tablets, DRM-free comics, or self-hosted libraries. Offer a real device demo and a verified store link. A first candidate is Diverse Tech Geek, which has covered Komga for comics. If there is a fit, offer an indie comics creator an authorized sample readers can open with the app. [Diverse Tech Geek’s Komga review](https://www.diversetechgeek.com/media-server-review-komga/) |

A useful launch post can open with this.

> I kept my manga in nested folders on a Windows drive and wanted an easier way to find the next volume and read it on a tablet. I built Mana Reader to make that workflow simple. Here’s a short demo of a folder becoming a browsable library, then two volumes going from Windows to a tablet over Wi-Fi. On Fire tablets, one purchase gets you the full reader with no ads or subscriptions. I’d love to hear how it handles a collection you already use.

Add the link for the actual release and disclose that you make the app. Tailor the post to the venue. Include a short workflow-specific pitch in creator outreach and a press page with logos, three screenshots, a video, the current store links, and a monitored contact.

## Schedule and proof of adoption

| When | Work |
|---|---|
| December 15–28 | Build the demo collection, capture the core workflow, prepare the website copy and store assets, and get at least 12 Google Play testers opted in. Run the Fire hardware pass and use the iPad for TestFlight when a signed build is available. |
| December 29–January 11 | Keep Play testers continuously opted in, gather their findings, and fix the import and transfer problems they encounter. Publish the first two how-to guides when the steps are verified. |
| January 12–31 | Apply for Play production access once Play Console shows eligibility. Submit Fire and Apple as their own reviews and testing allow. Update the site only when store links are live. Announce each platform once people can install it. If Apple’s timing is firm enough, nominate the launch at least three weeks ahead. [Apple featuring nominations](https://developer.apple.com/help/app-store-connect/manage-featuring-nominations/nominate-your-app-for-featuring/) |
| First month after release | Review store data and beta feedback weekly. Fix the first common blocker. Repeat the guide or demo that brought in readers who tried their own books. |

For the first 20 reachable beta users, aim for 12 to open one of their own books, six to read again the following week, and five to complete a PC-to-tablet transfer. Use those targets to decide what to improve in the next build. Use a short opt-in check-in for those outcomes and aggregate store reporting for listing traffic and downloads where available. Track guide and creator campaigns using source tags or store campaign links. Highlight **Add books** and **Add a folder** on first use, and surface the Windows guide when someone chooses Wi-Fi transfer. [Google Play reporting](https://support.google.com/googleplay/android-developer/answer/9859173) · [Apple campaign links](https://developer.apple.com/help/app-store-connect-analytics/acquisition/campaign-links)

Start with a **$0 advertising budget**. Spend the first dollars on the closed beta and Fire device testing. Put money behind a guide or demo once there is evidence it brings in people who import their own books and return to read.
