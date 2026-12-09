# sevenz-rust2

Source snapshot of sevenz-rust2 0.24.2 from crates.io, under the Apache-2.0 licence.
Monterrey builds only the reader. Local changes to `reader.rs` and `decoder.rs`
enforce the app's directory, entry-count and dictionary limits before the
decoder allocates. Only single-coder stored, LZMA and LZMA2 blocks are admitted.
