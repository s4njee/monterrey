# unrar

Source snapshot of [unrar 0.2.0](https://pub.dev/packages/unrar/versions/0.2.0) from pub.dev, under the
MIT licence, without its tests and example. It builds RARLAB's UnRAR source, which has
[its own licence](third_party/unrar/license.txt). [UPSTREAM.md](UPSTREAM.md) is the package's README.

One local change, in `third_party/unrar/os.hpp`: `lutimes` isn't used before Android API 26, where
it's missing. Without it the app can't be built for the Android versions it supports.
