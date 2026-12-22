## 0.2.0
- Bind the library with `@Native` through the build hook's code asset instead
  of searching for it with `DynamicLibrary.open`. Fixes loading in Flutter apps
  (macOS/iOS frameworks, Linux bundles). `UNRAR_LIBRARY_PATH` and
  `UNRAR_DEBUG` are no longer used.
- Regenerate the bindings from the 7.3.1 headers; they previously had no
  functions and opaque `Ex` structs.
- Fix entry names containing non-ASCII characters (previously threw
  `ArgumentError`), names longer than 259 characters, and sizes above 4 GiB.
- Fix `ArchiveEntry.modificationTime`, which read the MS-DOS timestamp as Unix
  time.
- Fix opening archives with encrypted headers: the password is now supplied
  while opening. `listFiles` accepts a `password` too.
- `extractFile` decompresses into memory instead of through a temp directory.
- Build hook: use the target OS instead of the host, compile as C++ with the
  matching C++ runtime (static libc++ on Android), and export the API on
  Windows.
- Upgrade dependencies: `hooks` 2.2, `code_assets` 2.1, `native_toolchain_c`
  0.19.5 (fixes static libc++ linking on Android), `ffi` 2.2, `ffigen` 23.
- Move the ffigen config from `pubspec.yaml` to `tool/ffigen.dart`
  (`dart run tool/ffigen.dart`); the YAML format is deprecated.

## 0.1.2
- Fixed some linking issues

## 0.1.1
- Updated to unrar 7.2.3
- Some changes to how the dynamic lib is found
- Still quite experimental

## 0.1.0

- Initial release
- Support for listing files in RAR archives
- Support for extracting files from RAR archives
- Support for testing archive integrity
- Uses Dart 3.10 build hooks for automatic compilation
- Cross-platform support (Windows, macOS, Linux)
