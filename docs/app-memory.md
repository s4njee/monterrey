# Memory in the phone and tablet app

The budget for B16.6 in the [backlog](../backlog.md). The reference tablet is an iPad mini 6, with
4 GB of memory and a screen of 1488 × 2266 pixels. The sizes are worked out from the code. They
haven't been measured on a device yet.

| Format | What stays in memory | Budget on the mini | On a memory warning |
|---|---|---|---|
| **Comics** (CBZ, CBR and so on) | Decoded: the page or spread shown, two pages ahead and one page or spread behind, at the width they take on screen. Files: one page more ahead, or two when streaming. | 60 MB of decoded pages, and 60 MB more for a page you zoom into | Everything but the pages shown, and the page pictures in the grid |
| **PDF** | The pages PDFKit or the Android viewer draws. They manage their own memory. The last 200 page pictures from the grid, 160 pixels wide, as files. | 5 MB for the page pictures | The page pictures |
| **EPUB** | The chapter shown and its neighbours, in Readium's web views | None of our own beyond the text's contents and search results | Nothing: the system reloads a web view it closed |
| **Covers** | Flutter's image cache, each cover at the size shown | 100 MB, Flutter's own limit | The whole cache |

How the comic numbers come about: a decoded page takes 4 bytes a pixel. One page across the mini
is 1488 × 2266, about 13 MB, and four are kept: 54 MB. In two pages side by side each is
1133 wide, about 7 MB, and at most six are kept: 42 MB. A zoomed page is decoded at twice the width,
3200 pixels at most, which is about 54 MB.

The number of pages in the book doesn't come into it. `app/test/comic_memory_test.dart` turns
through a 600-page comic and checks that no more than the window is kept, that no page is blank,
and that a memory warning keeps only the pages shown.

If the system closes the app while a book is open, the next start opens the same book at the same
page.

To check the numbers on a device, use the log of frame times in
[deploy.md](../deploy.md#measuring-speed-on-a-device). It has a column for the app's memory.
