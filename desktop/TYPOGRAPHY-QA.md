# Epic 4 verification on macOS and Windows

Use the installed **Monterrey Typography Probe** to replay the same EPUB, PDF, and
comic scenarios tested on Linux. The probe has a separate application identity,
does not register book file associations, uses a disposable reader and webview
profile, and does not access the system keychain. Opening it with the runner
does not require changing the daily-use Monterrey app or its library.

## Windows

Build the test MSI on Windows with the [Windows build prerequisites](README.md#windows-preview).
The test MSI is under `desktop/target/typography-probe/x86_64-pc-windows-msvc/release/bundle/msi/`.
Install **Monterrey Typography Probe**, then pass the absolute path to the installed
`monterrey.exe` to the runner. For example, in PowerShell from this checkout, run:

```powershell
.\desktop\tools\windows-package.ps1 -TypographyProbe
node .\desktop\tools\typography-platform-smoke.mjs "$env:ProgramFiles\Monterrey Typography Probe\monterrey.exe"
```

## macOS

Build the test disk image using the [macOS build prerequisites](README.md#macos-package).
Copy **Monterrey Typography Probe.app** from the image and pass its path to the runner:

```bash
CARGO_TARGET_DIR="$PWD/desktop/target/typography-probe" bash desktop/tools/macos-package.sh --features pdf-spike \
  --config "$PWD/desktop/app/tauri.typography-probe.conf.json"
node desktop/tools/typography-platform-smoke.mjs "/Applications/Monterrey Typography Probe.app"
```

## Verify the result

When the runner prompts, select the bundled `Newsreader.ttf` in the native file
picker. It adjusts the real window from narrow to wide, checks the saved passage
and annotation, then quits and reopens the reader in the same scratch profile. It
writes `results.json` only after both phases pass. Keep that file and the probe log
with the installed package version and the OS version. The run checks EPUB size,
spacing, local-font import and fallback, notes and presets, PDF Page text, and
fixed-artwork controls. It does not substitute for listening to a screen reader.

For the installed keyboard check, rerun the same command with `--keyboard` after
the app path to start a clean manual session. Use Narrator on Windows or
VoiceOver on macOS. Check `Ctrl+,` or
`Cmd+,` for Settings, Aa, the announced size and its higher/lower/reset buttons,
and the page colour labels and selected state. In the PDF, verify that Tab reaches
Page text before its size adjustments, closes back to the initiating control, and
that the original page zoom is independent. Repeat at minimum window size and with
the OS increased-contrast or high-contrast preference. Record the controls the
screen reader actually spoke and any focus loss.

## Physical iPad round trip

Use two devices and a separate test account on a Monterrey server reachable from
both. Import `desktop/core/tests/fixtures/typography.epub`. On the iPad, use a
different EPUB text size, advance to a numbered passage, and wait for sync. On
Desktop, open the same book and use **Jump** if prompted. Record the numbered
passage both devices show. Then advance to a different passage on Desktop and
verify the matching excerpt on the iPad after sync. Repeat once after resizing
Desktop. Do not count the automated second-device server test as physical iPad
evidence.
