#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp "$here/metadata.rs" "$scratch/main.rs"
cat > "$scratch/Cargo.toml" <<'EOF'
[package]
name = "monterrey-pdf-metadata-probe"
version = "0.0.0"
edition = "2024"

[[bin]]
name = "metadata-probe"
path = "main.rs"

[dependencies]
lopdf = { version = "=0.46.0", default-features = false }

[profile.release]
opt-level = "s"
lto = true
codegen-units = 1
panic = "abort"
strip = true
EOF
cargo build -q --release --manifest-path "$scratch/Cargo.toml"
binary="$scratch/target/release/metadata-probe"
wc -c < "$binary"
for pdf in "$@"; do
    printf '%s\n' "$pdf"
    "$binary" info "$pdf"
    "$binary" full "$pdf"
done
