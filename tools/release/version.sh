#!/usr/bin/env bash
# The one version of Cafe. Every part has the same number: the app's pubspec.yaml and the
# desktop's Cargo.toml hold it (Tauri reads Cargo's), the Linux AppStream metainfo lists it as
# its newest release (app stores and `flatpak list` show that), and the server takes it from
# the tag.
#
#   tools/release/version.sh                 # print the version the files hold
#   tools/release/version.sh set 1.2.3       # set it everywhere
#   tools/release/version.sh check v1.2.3-rc.1
#
# check fails unless the tag is vX.Y.Z or vX.Y.Z-rc.N (N from 1 to 98) and X.Y.Z is the version
# the files hold, and docs/releases/X.Y.Z.md has its notes, breaking changes first. It then
# prints, for $GITHUB_OUTPUT:
#   version=1.2.3-rc.1   the full version, as file names and About boxes show it
#   base=1.2.3           without the candidate suffix (iOS and Windows allow only digits)
#   code=1020301         Android's version code: X·1000000 + Y·10000 + Z·100 + N, with 99
#                        for a final release, so every release, and a release after its
#                        candidates, has a higher code than the one before
#   prerelease=true
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
pubspec=$root/app/pubspec.yaml
cargo=$root/desktop/Cargo.toml
metainfo=$root/desktop/packaging/linux/dev.monterrey.Monterrey.metainfo.xml

held() {
    local app desktop
    app=$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$pubspec")
    desktop=$(awk '/^\[workspace.package\]/ { on = 1; next } /^\[/ { on = 0 }
        on && /^version *=/ { gsub(/[" ]/, "", $0); sub(/^version=/, "", $0); print; exit }' "$cargo")
    linux=$(sed -n 's/.*<release version="\([^"]*\)".*/\1/p' "$metainfo" | head -1)
    if [[ -z $app || $app != "$desktop" || $app != "$linux" ]]; then
        echo "The versions disagree: app/pubspec.yaml has '$app', desktop/Cargo.toml has '$desktop'," >&2
        echo "and the newest release in ${metainfo#"$root"/} is '$linux'." >&2
        echo "Set one with: tools/release/version.sh set X.Y.Z" >&2
        return 1
    fi
    echo "$app"
}

case ${1:-} in
'')
    held
    ;;
set)
    v=${2:?usage: version.sh set X.Y.Z}
    [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected X.Y.Z, got '$v'." >&2; exit 2; }
    # The build number after + is set by the release build; 1 here is only a placeholder.
    sed -i -E "s/^version: *[^ ]+/version: $v+1/" "$pubspec"
    awk -v v="$v" '/^\[workspace.package\]/ { on = 1 } /^\[/ && !/^\[workspace.package\]/ { on = 0 }
        on && /^version *=/ { print "version = \"" v "\""; next } { print }' "$cargo" >"$cargo.tmp"
    mv "$cargo.tmp" "$cargo"
    # A new version is a new release at the top of the list; the same version keeps its date.
    if ! grep -q "<release version=\"$v\"" "$metainfo"; then
        sed -i "s|^\( *\)<releases>|&\n\1  <release version=\"$v\" date=\"$(date -u +%F)\"/>|" "$metainfo"
    fi
    (cd "$root/desktop" && { cargo update -q --workspace --offline 2>/dev/null || cargo update -q --workspace; })
    echo "Set every part to $(held)."
    ;;
check)
    tag=${2:?usage: version.sh check vX.Y.Z[-rc.N]}
    if [[ ! $tag =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)(-rc\.([0-9]+))?$ ]]; then
        echo "A release tag is vX.Y.Z or vX.Y.Z-rc.N, not '$tag'." >&2
        exit 1
    fi
    major=${BASH_REMATCH[1]} minor=${BASH_REMATCH[2]} patch=${BASH_REMATCH[3]} rc=${BASH_REMATCH[5]}
    base=$major.$minor.$patch
    out_of_range=false
    ((10#$minor > 99 || 10#$patch > 99)) && out_of_range=true
    [[ -n $rc ]] && ((10#$rc < 1 || 10#$rc > 98)) && out_of_range=true
    if $out_of_range; then
        echo "Minor and patch go up to 99 and candidates from rc.1 to rc.98, for the Android version code." >&2
        exit 1
    fi
    files=$(held)
    if [[ $files != "$base" ]]; then
        echo "The tag $tag is version $base, but the files hold $files." >&2
        echo "Run tools/release/version.sh set $base, commit, and tag that commit." >&2
        exit 1
    fi
    notes=$root/docs/releases/$base.md
    if [[ ! -f $notes ]]; then
        echo "There are no release notes: write docs/releases/$base.md (see the README there)." >&2
        exit 1
    fi
    if [[ $(grep -m1 '[^[:space:]]' "$notes") != "## Breaking changes" ]]; then
        echo "docs/releases/$base.md must start with '## Breaking changes', even if there are none." >&2
        exit 1
    fi
    echo "version=${tag#v}"
    echo "base=$base"
    echo "code=$((10#$major * 1000000 + 10#$minor * 10000 + 10#$patch * 100 + ${rc:-99}))"
    echo "prerelease=$([[ -n $rc ]] && echo true || echo false)"
    ;;
*)
    echo "usage: version.sh [set X.Y.Z | check vX.Y.Z[-rc.N]]" >&2
    exit 2
    ;;
esac
