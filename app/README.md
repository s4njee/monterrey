# Monterrey mobile

Run `make app-run` from the repository root with an Android device or emulator connected.
Android builds need API 37 and run on Android API 24 or later. For iOS, use Flutter's Swift
Package Manager support and an iOS 15 or later deployment target. See
[the project plan](../plan.md#m2--mobile-reader-mvp) for device verification status.

Complete first-run setup on the server's web page. In the mobile app, enter the server's
address and sign in, or choose **I have an invite link** and paste the link you were sent. The Android emulator uses `10.0.2.2` for a server on the host machine.

- **Open a book** on the first screen reads an EPUB, PDF, CBZ or CBR with no server. So does opening
  one with Cafe from Files, email or a browser. These books have their own shelf, and their place,
  highlights and notes stay on the device. After someone who may add books signs in, the shelf offers to add
  them to the server with their notes. A CBR is kept, and later uploaded, as a CBZ.
- When someone who may add books is signed in, sharing or dropping books on Cafe asks whether to **Add to
  library**, and download them too, or **Only open here**. Other readers' books open on the device.
- Drag a quote from the Quotes or Notes list into another app to take its title and author along.
- The library opens on the shelf it last showed and brings in changes as they arrive. If the system
  closes the app while you read, it opens again on the same page.
- While a book is open, the app checks for changes less often, and less still in Low Power Mode or
  Battery Saver. Your place is sent when you pause.
- To measure the app's speed, hold **About Cafe** in Settings. See
  [deploy.md](../deploy.md#measuring-speed-on-a-device).
- Open a book or choose **Download** in Book Detail to keep a copy on the device. Use
  **Read online** for comic page streaming. An account that can't download books reads only comics here.
- When the server is unreachable, pull to refresh to switch to the downloaded shelf.
- Add an **Away address** (a Tailscale or tunnel URL) at sign-in or in Settings. The app
  uses whichever of home and away answers first, and Settings marks the one in use.
- Downloads join a queue that carries on in the background and after a restart. Pause,
  resume or cancel them in Book Detail or Settings. Book Detail also offers **Download next
  3 in series**; Settings has a storage limit (only finished books are removed, oldest first)
  and **Remove finished books**.
- **Keep the next few ready** on a series, reading list, collection or opened shelf keeps its
  next three unread books on the device. They wait for Wi-Fi and stop at the storage limit. A
  book you remove yourself doesn't come back. Settings lists what's kept ready.
- Tap the middle of a page to show the reader controls. Use the scrubber or Contents
  to jump, and **Aa** for appearance and text size. The comic settings also include
  page layout and reading direction.
- Tap the bookmark icon to save or remove the current place. Open **Contents and reading
  marks** (or **Reading marks** in Book Detail) to revisit **Bookmarks**, **Notes**, or
  **Quotes**. In Notes, use **Add note to this page** while reading an EPUB, PDF, or comic.
- Select text in an EPUB and choose **Quote** to save and highlight it, or **Note** to
  add a comment to the passage. Saved quotes can be copied, recolored, or deleted.
  Notes and quotes can be exported together as Markdown.
- Bookmarks and page notes stay on this device, scoped to your server and account.
  EPUB quotes and selected-text notes use the existing highlight sync and can also
  be saved offline. Reading progress, shelf status, and collection membership sync
  across signed-in devices. Settings shows the last sync and any pending changes.
- **E-ink screen** in Settings makes everything black on white with nothing moving, and redraws
  the whole screen every few page turns to clear what's left of the last ones.
- The **Continue reading** widget shows the book you're reading and how far you are; a tap opens
  it there. Add it from the home screen, like any widget. On iOS it's an extension that shares the
  app group `group.dev.monterrey.monterrey` with the app. `tools/deploy.sh ios` changes both to your
  `IOS_BUNDLE`; signing it another way under another identifier, change them yourself as it does.
- **Read aloud** in a book's reader reads an EPUB or a PDF with text in one of the device's own voices, marks
  each sentence and turns the pages. It goes on with the screen locked, with controls there and on
  headphones. An EPUB with recorded narration plays that instead.
- **Send to AniList…** on a series' page has the server send the volumes you finish there. Connect AniList
  under Account on the web first.
- **Send to Kindle** in a book's menu has the server email an EPUB or PDF to your Kindle. It's there
  once an admin has set up a mail server.
- When another device is more than a page ahead or behind, choose **Jump** to use its
  position or **Stay** to keep reading from your current page.

Run `make app-test app-lint` from the repository root. The gallery tests keep the Paper and
Night design baselines, and the mobile data tests cover the HTTP contract, persisted
Locators, comic archive ordering, and offline sync replay.
