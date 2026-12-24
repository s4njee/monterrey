# M0 spikes: how to re-run them

Decisions and results: [ADR 0001](../adr/0001-readium-flutter.md) (Readium in Flutter) and
[ADR 0002](../adr/0002-web-reader.md) (web reader). Raw output from the last run is in `out/`.
Voices and sound in each client: [read-aloud.md](read-aloud.md).
Two books at once in the app: [two-windows.md](two-windows.md).

## Prerequisites

```bash
make sample-library        # fetches 9 Standard Ebooks EPUBs + generates EPUB/CBZ fixtures
make web-build             # builds web/dist
cd server && ../tools/go build -o bin/monterrey ./cmd/monterrey
```

## S0.3.2: server → browser (web reader)

```bash
MONTERREY_LISTEN=:18080 MONTERREY_WEB_DIR=$PWD/web/dist \
MONTERREY_SPIKE_LIBRARY=$PWD/tools/sample-library/books server/bin/monterrey
```

- Interactive: open <http://localhost:18080/spike/reader> and pick a book.
- Automated (headless Chrome): `cd web && node e2e/spike-reader.mjs http://localhost:18080 ../docs/spikes/out`
  writes `locators-web.json` and screenshots.

## S0.3.1 / S0.3.3: Readium in Flutter (Android) and Locator portability

`spikes/readium_spike` is a throwaway Flutter app using `flutter_readium`. It bundles
Middlemarch and the web run's `locators-web.json` (copy it into `spikes/readium_spike/assets/`
after re-running the web spike).

```bash
cd spikes/readium_spike
flutter run -d <device> --dart-define=SPIKE_AUTO=true   # prints SPIKE_ROW {json} lines
```

The emulator used was a dedicated AVD, `monterrey-tablet` (Pixel Tablet, Android 36, Google APIs x86_64).

iOS can't be built on Linux: the iOS half of S0.3.1/S0.3.3 needs a Mac (see ADR 0001).
