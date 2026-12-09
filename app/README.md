# Monterrey mobile

Run `make app-run` from the repository root with an Android device or emulator connected.
Android builds need API 37 and run on Android API 24 or later. For iOS, use Flutter's Swift
Package Manager support and an iOS 15 or later deployment target. See
[the project plan](../plan.md#m2--mobile-reader-mvp) for device verification status.

Complete first-run setup on the server's web page. In the mobile app, enter the server's
address and sign in. The Android emulator uses `10.0.2.2` for a server on the host machine.

- Open a book or choose **Download** in Book Detail to keep a copy on the device. Use
  **Read online** for comic page streaming.
- When the server is unreachable, pull to refresh to switch to the downloaded shelf.
- Add an **Away address** (a Tailscale or tunnel URL) at sign-in or in Settings. The app
  uses whichever of home and away answers first, and Settings marks the one in use.
- Downloads join a queue that carries on in the background and after a restart. Pause,
  resume or cancel them in Book Detail or Settings. Book Detail also offers **Download next
  3 in series**; Settings has a storage limit (only finished books are removed, oldest first)
  and **Remove finished books**.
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
- When another device is more than a page ahead or behind, choose **Jump** to use its
  position or **Stay** to keep reading from your current page.

Run `make app-test app-lint` from the repository root. The gallery tests keep the Paper and
Night design baselines, and the mobile data tests cover the HTTP contract, persisted
Locators, comic archive ordering, and offline sync replay.
