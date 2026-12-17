# Report for flutter_readium: `PDFFit.page` fits the width on Android

A draft for an issue on <https://github.com/notalib/flutter_readium> (backlog-v1.md L7.6).
Not filed yet.

## What happens

On Android, a PDF opened with `PDFPreferences(fit: PDFFit.page)` in the paginated layout is
fitted to the screen's width, not to the whole page. In portrait the two look alike for an
ordinary portrait page. In landscape the page is drawn at the full width of the screen, so most
of it is below the bottom edge: the reader sees the top third of the page and has to drag it to
read the rest. iOS (PDFKit) shows the whole page.

Seen with flutter_readium 0.10.1 (Readium Kotlin toolkit 3.4.0, `readium-adapter-pdfium`) on
an Android 16 emulator (Pixel, 1600 × 720 in landscape), with `field-guide.pdf` from our sample
library: twelve 432 × 648 pt pages (`tools/sample-library/make_fixtures.py`, `pdf_field_guide`).

## Why

`FlutterPdfPreferences` maps `PDFFit.page` to Pdfium `Fit.CONTAIN`, as documented. But
`PdfiumDocumentFragment` in `readium-adapter-pdfium-navigator` 3.4.0 only acts on `Fit.WIDTH`
(it calls `PDFView.fitToWidth`). For `Fit.CONTAIN` it never sets the viewer's
`pageFitPolicy`, and the viewer's default policy is `FitPolicy.WIDTH`. So `CONTAIN` behaves as
`WIDTH`.

## A possible fix

The fragment offers `PdfiumDocumentFragment.Listener.onConfigurePdfView(configurator)`, called
before `load()`. The plugin could set the fit policy there:

```kotlin
override fun onConfigurePdfView(configurator: PDFView.Configurator) {
    if (preferences.fit == Fit.CONTAIN) {
        configurator.pageFitPolicy(FitPolicy.BOTH).fitEachPage(true)
    }
}
```

`fitEachPage(true)` keeps a landscape page in a portrait document fitted too. The same mapping
in Readium's own adapter would fix it for every app; it may be worth a note there as well.

## To reproduce

1. Open `field-guide.pdf` with `PDFPreferences(fit: PDFFit.page, spread: PDFSpread.auto)` and
   the paginated layout.
2. Turn the device to landscape.
3. The page fills the width; its lower two thirds are off screen.
