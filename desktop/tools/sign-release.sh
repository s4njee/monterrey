#!/usr/bin/env bash
# Sign copies of desktop packages. The input artifacts are never changed.
set -euo pipefail
export LC_ALL=C
umask 077

out=${1:?usage: sign-release.sh <new-output-directory> <package>...}
shift
(( $# > 0 )) || { echo 'Pass at least one desktop package.' >&2; exit 2; }
fingerprint=${DESKTOP_RELEASE_GPG_FINGERPRINT:?Set the full fingerprint of the release signing key.}
[[ $fingerprint =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]] || { echo 'Expected a full OpenPGP fingerprint.' >&2; exit 2; }
fingerprint=${fingerprint^^}
gpg --batch --list-secret-keys "$fingerprint" >/dev/null
budget=$(( ${SIZE_BUDGET_MB:-20} * 1000000 ))

declare -A inputs=()
for package in "$@"; do
    name=$(basename -- "$package")
    [[ -f $package && -s $package && $name =~ ^[[:alnum:]][[:alnum:].+_-]*$ ]] || { echo "Invalid package: $package" >&2; exit 2; }
    case $name in *.deb|*.rpm|*.pkg.tar.zst|*.flatpak|*.dmg|*.msi) ;; *) echo "Unexpected package type: $name" >&2; exit 2 ;; esac
    [[ ! ${inputs[$name]+present} ]] || { echo "Duplicate package name: $name" >&2; exit 2; }
    inputs[$name]=$(realpath -- "$package")
done
mapfile -t packages < <(printf '%s\n' "${!inputs[@]}" | sort)
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT

# The passphrase goes through a file descriptor, never command-line arguments.
# RPM calls this same wrapper for its embedded signature.
cat >"$tmp/gpg-sign" <<'GPG'
#!/usr/bin/env bash
if [[ ${DESKTOP_RELEASE_GPG_PASSPHRASE+x} ]]; then
    exec gpg --batch --no-tty --pinentry-mode loopback --passphrase-fd 3 "$@" 3<<<"$DESKTOP_RELEASE_GPG_PASSPHRASE"
fi
exec gpg --batch --no-tty "$@"
GPG
chmod 700 "$tmp/gpg-sign"

mkdir -- "$out"
cd -- "$out"
gpg --batch --armor --export "$fingerprint" > MONTERREY-RELEASE-KEY.asc
gpg --batch --export "$fingerprint" > "$tmp/public.gpg"
test -s MONTERREY-RELEASE-KEY.asc

for name in "${packages[@]}"; do
    cp -- "${inputs[$name]}" "$name"
    if [[ $name == *.rpm ]]; then
        # Use the OpenPGP format and digest understood by RPM 4.x clients.
        rpmsign --define "_gpg_name $fingerprint" --define "__gpg $tmp/gpg-sign" \
            --define '_gpg_digest_algo sha256' --addsign "./$name"
        rpmkeys --dbpath "$tmp/rpmdb" --import MONTERREY-RELEASE-KEY.asc
        embedded=$(rpmkeys --dbpath "$tmp/rpmdb" --checksig --verbose "./$name")
        grep -Eq 'Signature, key ID [[:xdigit:]]+: OK' <<< "$embedded" || { echo "$embedded" >&2; exit 1; }
    fi
    size=$(stat -c %s "$name")
    if (( size > budget )); then
        echo "Signed package exceeds the $budget-byte budget: $name" >&2
        exit 1
    fi
done
sha256sum -- "${packages[@]}" > SHA256SUMS
sha256sum --check --strict SHA256SUMS
for name in "${packages[@]}" SHA256SUMS; do
    "$tmp/gpg-sign" --local-user "$fingerprint" --digest-algo SHA256 --armor --detach-sign -- "$name"
    gpgv --keyring "$tmp/public.gpg" -- "$name.asc" "$name"
done
