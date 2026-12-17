#!/usr/bin/env bash
# Writes a release's page:
#   tools/release/notes.sh <version> <prerelease true|false> <owner/repo> <image: pushed|failed|rehearsal> <missing.txt>
set -euo pipefail
v=${1:?} prerelease=${2:?} repo=${3:?} image=${4:?} missing=${5:?}
registry=ghcr.io/${repo,,}

echo "# Cafe $v"
echo
if [[ $prerelease == true ]]; then
    echo "> [!NOTE]"
    echo "> A release candidate, for testing before the release. The server image's \`latest\` tag stays on the last release."
    echo
fi
if [[ -s $missing || $image == failed ]]; then
    echo "> [!WARNING]"
    echo "> **Incomplete.** These failed to build, so this release must stay a draft until they are here:"
    [[ $image == failed ]] && echo "> - the server image, \`$registry:$v\`"
    while IFS='|' read -r name what; do
        echo "> - \`$name\`: $what"
    done <"$missing"
    echo
fi

cat <<EOF
## Install

**Server**: with Docker, \`docker pull $registry:$v\` (see the [quick start](https://github.com/$repo#quick-start)), or one of the \`cafe-server\` programs for Linux and macOS.

**Desktop**: \`.deb\` for Debian and Ubuntu, \`.rpm\` for Fedora and openSUSE, \`.pkg.tar.zst\` for Arch, \`.flatpak\` for any Linux, \`.dmg\` for macOS, \`.msi\` for Windows. The macOS and Windows installers are not signed by Apple or Microsoft, so the first time macOS asks you to allow the app in System Settings ▸ Privacy & Security, and Windows SmartScreen asks you to choose **More info ▸ Run anyway**.

**Android**: the \`arm64\` APK suits most phones and tablets; \`armv7\` is for older 32-bit devices and \`x86_64\` for emulators. Until releases have their own signing key, each build is signed with a different throwaway key: to update, uninstall the old version first (your reading position is on the server).

**iPad and iPhone**: the \`.ipa\` is unsigned. Sign and install it with a sideloading tool such as AltStore or Sideloadly and your Apple ID. With a free Apple ID the app opens for 7 days before it needs signing again.

## Check a download

Every file is listed with its SHA-256 in \`SHA256SUMS\`, and GitHub attests that each one was built by this repository's release workflow:

\`\`\`sh
sha256sum --check --ignore-missing SHA256SUMS
gh attestation verify cafe-desktop_${v}_amd64.deb --repo $repo
\`\`\`
EOF
