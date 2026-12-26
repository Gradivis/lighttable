# Rust crates in the engine

Every crate linked into LightTable's engine library on macOS (Apple silicon): the normal dependency graph of `engine/Cargo.toml` as resolved by `engine/Cargo.lock`, without dev-only or test crates. Generated with `cargo metadata --filter-platform aarch64-apple-darwin` and checked by hand for the licence column; regenerate it whenever the lockfile or the pinned LightCraft revision changes.

Every crate here declares an open-source licence in its manifest. Where a crate offers a choice ("MIT OR Apache-2.0"), it is listed as the crate states it. Summary and the non-Rust material are in [CREDITS.md](../CREDITS.md).

379 crates.

| Crate | Version | Licence | Source |
|---|---|---|---|
| `ab_glyph` | 0.2.32 | Apache-2.0 | [link](https://github.com/alexheretic/ab-glyph) |
| `ab_glyph_rasterizer` | 0.1.10 | Apache-2.0 | [link](https://github.com/alexheretic/ab-glyph) |
| `adler2` | 2.0.1 | 0BSD OR MIT OR Apache-2.0 | [link](https://github.com/oyvindln/adler2) |
| `aead` | 0.5.2 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/traits) |
| `aes` | 0.8.4 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/block-ciphers) |
| `aes-gcm` | 0.10.3 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/AEADs) |
| `aligned` | 0.4.3 | MIT OR Apache-2.0 | [link](https://github.com/rust-embedded-community/aligned) |
| `aligned-vec` | 0.6.4 | MIT | [link](https://github.com/sarah-ek/aligned-vec/) |
| `alloc-no-stdlib` | 2.0.4 | BSD-3-Clause | [link](https://github.com/dropbox/rust-alloc-no-stdlib) |
| `alloc-no-stdlib` | 3.0.0 | BSD-3-Clause | [link](https://github.com/dropbox/rust-alloc-no-stdlib) |
| `alloc-stdlib` | 0.2.4 | BSD-3-Clause | [link](https://github.com/dropbox/rust-alloc-no-stdlib) |
| `alloc-stdlib` | 0.3.0 | BSD-3-Clause | [link](https://github.com/dropbox/rust-alloc-no-stdlib) |
| `allocator-api2` | 0.2.21 | MIT OR Apache-2.0 | [link](https://github.com/zakarumych/allocator-api2) |
| `anyhow` | 1.0.104 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/anyhow) |
| `arg_enum_proc_macro` | 0.3.4 | MIT | [link](https://github.com/lu-zero/arg_enum_proc_macro) |
| `arrayvec` | 0.7.8 | MIT OR Apache-2.0 | [link](https://github.com/bluss/arrayvec) |
| `as-slice` | 0.2.1 | MIT OR Apache-2.0 | [link](https://github.com/japaric/as-slice) |
| `ash` | 0.38.0+1.3.281 | MIT OR Apache-2.0 | [link](https://github.com/ash-rs/ash) |
| `autocfg` | 1.5.1 | Apache-2.0 OR MIT | [link](https://github.com/cuviper/autocfg) |
| `av-scenechange` | 0.14.1 | MIT | [link](https://github.com/rust-av/av-scenechange) |
| `av1-grain` | 0.2.5 | BSD-2-Clause | [link](https://github.com/rust-av/av1-grain) |
| `avif-serialize` | 0.8.9 | BSD-3-Clause | [link](https://github.com/kornelski/avif-serialize) |
| `base16ct` | 0.2.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/base16ct) |
| `base64ct` | 1.8.3 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats) |
| `bit-set` | 0.10.0 | Apache-2.0 OR MIT | [link](https://github.com/contain-rs/bit-set) |
| `bit-vec` | 0.9.1 | Apache-2.0 OR MIT | [link](https://github.com/contain-rs/bit-vec) |
| `bit_field` | 0.10.4 | MIT OR Apache-2.0 | [link](https://github.com/phil-opp/rust-bit-field) |
| `bitflags` | 1.3.2 | MIT/Apache-2.0 | [link](https://github.com/bitflags/bitflags) |
| `bitflags` | 2.13.2 | MIT OR Apache-2.0 | [link](https://github.com/bitflags/bitflags) |
| `bitstream-io` | 4.10.0 | MIT/Apache-2.0 | [link](https://github.com/tuffy/bitstream-io) |
| `block-buffer` | 0.10.4 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/utils) |
| `block2` | 0.6.2 | MIT | [link](https://github.com/madsmtm/objc2) |
| `brotli-decompressor` | 5.0.3 | BSD-3-Clause/MIT | [link](https://github.com/dropbox/rust-brotli-decompressor) |
| `brotli-decompressor` | 6.4.2 | BSD-3-Clause/MIT | [link](https://github.com/dropbox/rust-brotli-decompressor) |
| `built` | 0.8.1 | MIT | [link](https://github.com/lukaslueg/built) |
| `bumpalo` | 3.20.3 | MIT OR Apache-2.0 | [link](https://github.com/fitzgen/bumpalo) |
| `bytemuck` | 1.25.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/Lokathor/bytemuck) |
| `bytemuck_derive` | 1.12.1 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/Lokathor/bytemuck) |
| `byteorder` | 1.5.0 | Unlicense OR MIT | [link](https://github.com/BurntSushi/byteorder) |
| `byteorder-lite` | 0.1.0 | Unlicense OR MIT | [link](https://github.com/image-rs/byteorder-lite) |
| `cc` | 1.5.1 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/cc-rs) |
| `cfg-if` | 1.0.5 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/cfg-if) |
| `cfg_aliases` | 0.2.2 | MIT | [link](https://github.com/katharostech/cfg_aliases) |
| `chacha20` | 0.9.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/stream-ciphers) |
| `chacha20poly1305` | 0.10.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/AEADs/tree/master/chacha20poly1305) |
| `chrono` | 0.4.45 | MIT OR Apache-2.0 | [link](https://github.com/chronotope/chrono) |
| `cipher` | 0.4.4 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/traits) |
| `codespan-reporting` | 0.13.1 | Apache-2.0 | [link](https://github.com/brendanzab/codespan) |
| `coe-rs` | 0.1.2 | MIT | [link](https://github.com/sarah-ek/coe-rs/) |
| `color_quant` | 1.1.0 | MIT | [link](https://github.com/image-rs/color_quant.git) |
| `const-oid` | 0.9.6 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/const-oid) |
| `constant_time_eq` | 0.6.1 | CC0-1.0 OR MIT-0 OR Apache-2.0 | [link](https://codeberg.org/cesarb/constant_time_eq) |
| `core-foundation-sys` | 0.8.7 | MIT OR Apache-2.0 | [link](https://github.com/servo/core-foundation-rs) |
| `cpufeatures` | 0.2.17 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/utils) |
| `craft-ai-agents` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-ai-integrations) |
| `craft-atomic` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-cms` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-codepage` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-color` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-color-transform` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-control` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-control-protocol` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-crw` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-dds` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-develop` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-develop-model` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-docpath` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-flags` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-gainmap` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-geom` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-gif` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-heif` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-http-url` | 0.1.0 | Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-image-codecs` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-jpeg` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-jxl` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-media` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-metadata` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-mime` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-naming` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-pdf` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-plist` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-psd` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-raw` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-sniff` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-sqlite` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-tiff` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-video` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-xml` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `craft-zip` | 0.1.0 | MIT OR Apache-2.0 | [link](https://github.com/storytold/craft-libs) |
| `crc32fast` | 1.5.3 | MIT OR Apache-2.0 | [link](https://github.com/srijs/rust-crc32fast) |
| `crossbeam-deque` | 0.8.8 | MIT OR Apache-2.0 | [link](https://github.com/crossbeam-rs/crossbeam) |
| `crossbeam-epoch` | 0.9.21 | MIT OR Apache-2.0 | [link](https://github.com/crossbeam-rs/crossbeam) |
| `crossbeam-utils` | 0.8.23 | MIT OR Apache-2.0 | [link](https://github.com/crossbeam-rs/crossbeam) |
| `crypto-bigint` | 0.5.5 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/crypto-bigint) |
| `crypto-common` | 0.1.7 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/traits) |
| `ctr` | 0.9.2 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/block-modes) |
| `curve25519-dalek` | 4.1.3 | BSD-3-Clause | [link](https://github.com/dalek-cryptography/curve25519-dalek/tree/main/curve25519-dalek) |
| `der` | 0.7.10 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/der) |
| `digest` | 0.10.7 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/traits) |
| `dirs` | 7.0.0 | MIT OR Apache-2.0 | [link](https://codeberg.org/dirs/dirs-rs) |
| `dirs-sys` | 0.5.0 | MIT OR Apache-2.0 | [link](https://github.com/dirs-dev/dirs-sys-rs) |
| `dispatch2` | 0.3.1 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `document-features` | 0.2.12 | MIT OR Apache-2.0 | [link](https://github.com/slint-ui/document-features) |
| `dyn-stack` | 0.10.0 | MIT | [link](https://github.com/kitegi/dynstack/) |
| `ecdsa` | 0.16.9 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/signatures/tree/master/ecdsa) |
| `ed25519` | 2.2.3 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/signatures/tree/master/ed25519) |
| `ed25519-dalek` | 2.2.0 | BSD-3-Clause | [link](https://github.com/dalek-cryptography/curve25519-dalek/tree/main/ed25519-dalek) |
| `either` | 1.18.0 | MIT OR Apache-2.0 | [link](https://github.com/rayon-rs/either) |
| `elliptic-curve` | 0.13.8 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/traits/tree/master/elliptic-curve) |
| `encoding_rs` | 0.8.44 | (Apache-2.0 OR MIT) AND BSD-3-Clause | [link](https://github.com/hsivonen/encoding_rs) |
| `enum-as-inner` | 0.6.1 | MIT/Apache-2.0 | [link](https://github.com/bluejekyll/enum-as-inner) |
| `equator` | 0.1.10 | MIT | [link](https://github.com/sarah-ek/equator/) |
| `equator` | 0.4.2 | MIT | [link](https://github.com/sarah-ek/equator/) |
| `equator-macro` | 0.1.9 | MIT | [link](https://github.com/sarah-ek/equator/) |
| `equator-macro` | 0.4.2 | MIT | [link](https://github.com/sarah-ek/equator/) |
| `equivalent` | 1.0.2 | Apache-2.0 OR MIT | [link](https://github.com/indexmap-rs/equivalent) |
| `errno` | 0.3.14 | MIT OR Apache-2.0 | [link](https://github.com/lambda-fairy/rust-errno) |
| `exr` | 1.74.3 | BSD-3-Clause | [link](https://github.com/johannesvollmer/exrs) |
| `faer-core` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/faer-rs/) |
| `faer-entity` | 0.17.0 | MIT | [link](https://github.com/sarah-ek/faer-rs/) |
| `fax` | 0.2.7 | MIT | [link](https://github.com/pdf-rs/fax) |
| `fdeflate` | 0.3.7 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/fdeflate) |
| `fearless_simd` | 0.4.1 | Apache-2.0 OR MIT | [link](https://github.com/linebender/fearless_simd) |
| `ff` | 0.13.1 | MIT/Apache-2.0 | [link](https://github.com/zkcrypto/ff) |
| `find-msvc-tools` | 0.1.14 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/cc-rs) |
| `flate2` | 1.1.10 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/flate2-rs) |
| `foldhash` | 0.2.0 | Zlib | [link](https://github.com/orlp/foldhash) |
| `font-types` | 0.12.5 | MIT OR Apache-2.0 | [link](https://github.com/googlefonts/fontations) |
| `fs4` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/al8n/fs4) |
| `gemm` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-c32` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-c64` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-common` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-f16` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-f32` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `gemm-f64` | 0.17.1 | MIT | [link](https://github.com/sarah-ek/gemm/) |
| `generic-array` | 0.14.7 | MIT | [link](https://github.com/fizyk20/generic-array.git) |
| `getrandom` | 0.2.17 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/getrandom) |
| `getrandom` | 0.3.4 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/getrandom) |
| `getrandom` | 0.4.3 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/getrandom) |
| `ghash` | 0.5.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/universal-hashes) |
| `gif` | 0.14.2 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/image-gif) |
| `gpu-allocator` | 0.28.0 | MIT OR Apache-2.0 | [link](https://github.com/Traverse-Research/gpu-allocator) |
| `group` | 0.13.0 | MIT/Apache-2.0 | [link](https://github.com/zkcrypto/group) |
| `half` | 2.7.1 | MIT OR Apache-2.0 | [link](https://github.com/VoidStarKat/half-rs) |
| `harfrust` | 0.13.3 | MIT | [link](https://github.com/harfbuzz/harfrust) |
| `hashbrown` | 0.16.1 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/hashbrown) |
| `hashbrown` | 0.17.1 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/hashbrown) |
| `hayro-jpeg2000` | 0.3.5 | Apache-2.0 OR MIT | [link](https://github.com/LaurenzV/hayro) |
| `heck` | 0.5.0 | MIT OR Apache-2.0 | [link](https://github.com/withoutboats/heck) |
| `hkdf` | 0.12.4 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/KDFs/) |
| `hmac` | 0.12.1 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/MACs) |
| `iana-time-zone` | 0.1.65 | MIT OR Apache-2.0 | [link](https://github.com/strawlab/iana-time-zone) |
| `image` | 0.25.10 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/image) |
| `image-webp` | 0.2.4 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/image-webp) |
| `imgref` | 1.12.3 | CC0-1.0 OR Apache-2.0 | [link](https://github.com/kornelski/imgref) |
| `indexmap` | 2.14.2 | Apache-2.0 OR MIT | [link](https://github.com/indexmap-rs/indexmap) |
| `inout` | 0.1.4 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/utils) |
| `itertools` | 0.14.0 | MIT OR Apache-2.0 | [link](https://github.com/rust-itertools/itertools) |
| `itoa` | 1.0.18 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/itoa) |
| `jiff` | 0.2.46 | Unlicense OR MIT | [link](https://github.com/BurntSushi/jiff) |
| `jiff-core` | 0.1.8 | Unlicense OR MIT | [link](https://github.com/BurntSushi/jiff) |
| `jixel` | 0.3.4 | BSD-3-Clause OR Apache-2.0 | [link](https://github.com/awxkee/jixel) |
| `jobserver` | 0.1.35 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/jobserver-rs) |
| `jpeg-encoder` | 0.6.1 | (MIT OR Apache-2.0) AND IJG | [link](https://github.com/vstroebel/jpeg-encoder) |
| `jxl-bitstream` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-coding` | 1.0.1 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-color` | 0.11.0 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-frame` | 0.13.3 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-grid` | 0.6.2 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-image` | 0.13.0 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-jbr` | 0.2.1 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-modular` | 0.11.3 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-oxide` | 0.12.6 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-oxide-common` | 1.0.0 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-render` | 0.12.4 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-threadpool` | 1.0.0 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `jxl-vardct` | 0.11.1 | MIT OR Apache-2.0 | [link](https://github.com/tirr-c/jxl-oxide.git) |
| `lazy_static` | 1.5.1 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang-nursery/lazy-static.rs) |
| `lebe` | 0.5.3 | BSD-3-Clause | [link](https://github.com/johannesvollmer/lebe) |
| `libc` | 0.2.191 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/libc) |
| `libloading` | 0.8.9 | ISC | [link](https://github.com/nagisa/rust_libloading/) |
| `libm` | 0.2.16 | MIT | [link](https://github.com/rust-lang/compiler-builtins) |
| `lightcraft-catalog` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-codecs` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-color` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-denoise` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-denoise-core` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-develop` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-engine` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-faces` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-fetch` | 0.23.0 | Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-film` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-geocode` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-geom` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-gpu` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-inpaint` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-lensdb` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-merge` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-meta` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-pipeline` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-preview` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-raster` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-raw` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-scenes` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `lightcraft-slideshow` | 0.23.0 | MIT OR Apache-2.0 | [link](https://github.com/Gradivis/lightcraft) |
| `litrs` | 1.0.0 | MIT OR Apache-2.0 | [link](https://github.com/LukasKalbertodt/litrs) |
| `lock_api` | 0.4.14 | MIT OR Apache-2.0 | [link](https://github.com/Amanieu/parking_lot) |
| `log` | 0.4.34 | MIT OR Apache-2.0 | [link](https://github.com/rust-lang/log) |
| `loop9` | 0.1.5 | MIT | [link](https://gitlab.com/kornelski/loop9.git) |
| `matrixcompare-core` | 0.1.0 | MIT | [link](https://github.com/Andlon/matrixcompare) |
| `matrixmultiply` | 0.3.11 | MIT/Apache-2.0 | [link](https://github.com/bluss/matrixmultiply/) |
| `maybe-rayon` | 0.1.1 | MIT | [link](https://github.com/shssoichiro/maybe-rayon) |
| `md-5` | 0.10.6 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/hashes) |
| `memchr` | 2.8.3 | Unlicense OR MIT | [link](https://github.com/BurntSushi/memchr) |
| `miniz_oxide` | 0.8.9 | MIT OR Zlib OR Apache-2.0 | [link](https://github.com/Frommi/miniz_oxide/tree/master/miniz_oxide) |
| `miniz_oxide` | 0.9.1 | MIT OR Zlib OR Apache-2.0 | [link](https://github.com/Frommi/miniz_oxide/tree/master/miniz_oxide) |
| `moxcms` | 0.8.1 | BSD-3-Clause OR Apache-2.0 | [link](https://github.com/awxkee/moxcms.git) |
| `multiversion_no_op` | 1.0.0 | Apache-2.0 OR MIT | [link](https://github.com/hsivonen/multiversion_no_op) |
| `naga` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `naga-types` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `ndarray` | 0.17.2 | MIT OR Apache-2.0 | [link](https://github.com/rust-ndarray/ndarray) |
| `new_debug_unreachable` | 1.0.6 | MIT | [link](https://github.com/mbrubeck/rust-debug-unreachable) |
| `nix` | 0.31.3 | MIT | [link](https://github.com/nix-rust/nix) |
| `no_std_io2` | 0.9.4 | Apache-2.0 OR MIT | [link](https://github.com/wcampbell0x2a/no-std-io2) |
| `nom` | 8.0.0 | MIT | [link](https://github.com/rust-bakery/nom) |
| `noop_proc_macro` | 0.3.0 | MIT | [link](https://github.com/lu-zero/noop_proc_macro) |
| `num-bigint` | 0.4.8 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-bigint) |
| `num-bigint-dig` | 0.8.6 | MIT/Apache-2.0 | [link](https://github.com/dignifiedquire/num-bigint) |
| `num-complex` | 0.4.6 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-complex) |
| `num-derive` | 0.4.2 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-derive) |
| `num-integer` | 0.1.47 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-integer) |
| `num-iter` | 0.1.46 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-iter) |
| `num-rational` | 0.4.2 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-rational) |
| `num-traits` | 0.2.19 | MIT OR Apache-2.0 | [link](https://github.com/rust-num/num-traits) |
| `objc2` | 0.6.5 | MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-core-foundation` | 0.3.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-core-graphics` | 0.3.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-encode` | 4.1.0 | MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-foundation` | 0.3.2 | MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-io-surface` | 0.3.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-metal` | 0.3.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `objc2-quartz-core` | 0.3.2 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/madsmtm/objc2) |
| `once_cell` | 1.21.4 | MIT OR Apache-2.0 | [link](https://github.com/matklad/once_cell) |
| `opaque-debug` | 0.3.1 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/utils) |
| `option-ext` | 0.2.0 | MPL-2.0 | [link](https://github.com/soc/option-ext.git) |
| `ordered-float` | 5.5.0 | MIT | [link](https://github.com/reem/rust-ordered-float) |
| `owned_ttf_parser` | 0.25.1 | Apache-2.0 | [link](https://github.com/alexheretic/owned-ttf-parser) |
| `p256` | 0.13.2 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/elliptic-curves/tree/master/p256) |
| `p384` | 0.13.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/elliptic-curves/tree/master/p384) |
| `parking_lot` | 0.12.5 | MIT OR Apache-2.0 | [link](https://github.com/Amanieu/parking_lot) |
| `parking_lot_core` | 0.9.12 | MIT OR Apache-2.0 | [link](https://github.com/Amanieu/parking_lot) |
| `paste` | 1.0.15 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/paste) |
| `pastey` | 0.1.1 | MIT OR Apache-2.0 | [link](https://github.com/as1100k/pastey) |
| `pem-rfc7468` | 0.7.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/pem-rfc7468) |
| `pin-project-lite` | 0.2.17 | Apache-2.0 OR MIT | [link](https://github.com/taiki-e/pin-project-lite) |
| `pkcs1` | 0.7.5 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/pkcs1) |
| `pkcs5` | 0.7.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/pkcs5) |
| `pkcs8` | 0.10.2 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/pkcs8) |
| `png` | 0.18.1 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/image-png) |
| `pollster` | 1.0.1 | Apache-2.0/MIT | [link](https://github.com/zesterer/pollster) |
| `poly1305` | 0.8.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/universal-hashes) |
| `polyval` | 0.6.2 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/universal-hashes) |
| `ppv-lite86` | 0.2.21 | MIT OR Apache-2.0 | [link](https://github.com/cryptocorrosion/cryptocorrosion) |
| `presser` | 0.3.1 | MIT OR Apache-2.0 | [link](https://github.com/EmbarkStudios/presser) |
| `primeorder` | 0.13.6 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/elliptic-curves/tree/master/primeorder) |
| `proc-macro2` | 1.0.107 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/proc-macro2) |
| `profiling` | 1.0.18 | MIT OR Apache-2.0 | [link](https://github.com/aclysma/profiling) |
| `profiling-procmacros` | 1.0.18 | MIT OR Apache-2.0 | [link](https://github.com/aclysma/profiling) |
| `pulp` | 0.18.22 | MIT | [link](https://github.com/sarah-ek/pulp/) |
| `pxfm` | 0.1.30 | BSD-3-Clause OR Apache-2.0 | [link](https://github.com/awxkee/pxfm) |
| `qoi` | 0.4.1 | MIT/Apache-2.0 | [link](https://github.com/aldanor/qoi-rust) |
| `quick-error` | 2.0.1 | MIT/Apache-2.0 | [link](http://github.com/tailhook/quick-error) |
| `quick-xml` | 0.41.0 | MIT | [link](https://github.com/tafia/quick-xml) |
| `quote` | 1.0.47 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/quote) |
| `rand` | 0.8.8 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/rand) |
| `rand_chacha` | 0.3.1 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/rand) |
| `rand_core` | 0.6.4 | MIT OR Apache-2.0 | [link](https://github.com/rust-random/rand) |
| `rav1e` | 0.8.1 | BSD-2-Clause | [link](https://github.com/xiph/rav1e/) |
| `ravif` | 0.13.0 | BSD-3-Clause | [link](https://github.com/kornelski/cavif-rs) |
| `raw-cpuid` | 10.7.0 | MIT | [link](https://github.com/gz/rust-cpuid) |
| `raw-window-handle` | 0.6.2 | MIT OR Apache-2.0 OR Zlib | [link](https://github.com/rust-windowing/raw-window-handle) |
| `raw-window-metal` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/rust-windowing/raw-window-metal) |
| `rawpointer` | 0.2.1 | MIT/Apache-2.0 | [link](https://github.com/bluss/rawpointer/) |
| `rayon` | 1.12.0 | MIT OR Apache-2.0 | [link](https://github.com/rayon-rs/rayon) |
| `rayon-core` | 1.13.0 | MIT OR Apache-2.0 | [link](https://github.com/rayon-rs/rayon) |
| `read-fonts` | 0.43.3 | MIT OR Apache-2.0 | [link](https://github.com/googlefonts/fontations) |
| `reborrow` | 0.5.5 | MIT | [link](https://github.com/sarah-ek/reborrow/) |
| `renderdoc-sys` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/ebkalderon/renderdoc-rs) |
| `rfc6979` | 0.4.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/signatures/tree/master/rfc6979) |
| `rgb` | 0.8.53 | MIT | [link](https://github.com/kornelski/rust-rgb) |
| `ring` | 0.17.14 | Apache-2.0 AND ISC | [link](https://github.com/briansmith/ring) |
| `roxmltree` | 0.21.2 | MIT OR Apache-2.0 | [link](https://github.com/RazrFalcon/roxmltree) |
| `rsa` | 0.9.10 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/RSA) |
| `rustc-hash` | 1.1.0 | Apache-2.0/MIT | [link](https://github.com/rust-lang-nursery/rustc-hash) |
| `rustc_version` | 0.4.1 | MIT OR Apache-2.0 | [link](https://github.com/djc/rustc-version-rs) |
| `rustix` | 1.1.6 | Apache-2.0 WITH LLVM-exception OR Apache-2.0 OR MIT | [link](https://github.com/bytecodealliance/rustix) |
| `rustls` | 0.23.46 | Apache-2.0 OR ISC OR MIT | [link](https://github.com/rustls/rustls) |
| `rustls-pki-types` | 1.15.1 | MIT OR Apache-2.0 | [link](https://github.com/rustls/pki-types) |
| `rustls-rustcrypto` | 0.0.2-alpha | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/rustls-rustcrypto) |
| `rustls-webpki` | 0.102.8 | ISC | [link](https://github.com/rustls/webpki) |
| `rustls-webpki` | 0.103.16 | ISC | [link](https://github.com/rustls/webpki) |
| `rustversion` | 1.0.23 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/rustversion) |
| `scopeguard` | 1.2.0 | MIT OR Apache-2.0 | [link](https://github.com/bluss/scopeguard) |
| `sec1` | 0.7.3 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/sec1) |
| `semver` | 1.0.28 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/semver) |
| `seq-macro` | 0.3.6 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/seq-macro) |
| `serde` | 1.0.229 | MIT OR Apache-2.0 | [link](https://github.com/serde-rs/serde) |
| `serde_core` | 1.0.229 | MIT OR Apache-2.0 | [link](https://github.com/serde-rs/serde) |
| `serde_derive` | 1.0.229 | MIT OR Apache-2.0 | [link](https://github.com/serde-rs/serde) |
| `serde_json` | 1.0.154 | MIT OR Apache-2.0 | [link](https://github.com/serde-rs/json) |
| `sha2` | 0.10.9 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/hashes) |
| `shlex` | 2.0.1 | MIT OR Apache-2.0 | [link](https://github.com/comex/rust-shlex) |
| `signature` | 2.2.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/traits/tree/master/signature) |
| `simd-adler32` | 0.3.10 | MIT | [link](https://github.com/mcountryman/simd-adler32) |
| `simd_helpers` | 0.1.0 | MIT | [link](https://github.com/lu-zero/simd_helpers) |
| `simdutf8` | 0.1.5 | MIT OR Apache-2.0 | [link](https://github.com/rusticstuff/simdutf8) |
| `siphasher` | 1.0.4 | MIT OR Apache-2.0 | [link](https://github.com/jedisct1/rust-siphash) |
| `smallvec` | 1.16.2 | MIT OR Apache-2.0 | [link](https://github.com/servo/rust-smallvec) |
| `spin` | 0.9.9 | MIT | [link](https://github.com/mvdnes/spin-rs.git) |
| `spirv` | 0.4.0+sdk-1.4.341.0 | Apache-2.0 | [link](https://github.com/gfx-rs/rspirv) |
| `spki` | 0.7.3 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/formats/tree/master/spki) |
| `stable_deref_trait` | 1.2.1 | MIT OR Apache-2.0 | [link](https://github.com/storyyeller/stable_deref_trait) |
| `static_assertions` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/nvzqz/static-assertions-rs) |
| `subtle` | 2.6.1 | BSD-3-Clause | [link](https://github.com/dalek-cryptography/subtle) |
| `syn` | 2.0.119 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/syn) |
| `syn` | 3.0.6 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/syn) |
| `sysctl` | 0.5.5 | MIT | [link](https://github.com/johalun/sysctl-rs) |
| `thiserror` | 1.0.69 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/thiserror) |
| `thiserror` | 2.0.21 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/thiserror) |
| `thiserror-impl` | 1.0.69 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/thiserror) |
| `thiserror-impl` | 2.0.21 | MIT OR Apache-2.0 | [link](https://github.com/dtolnay/thiserror) |
| `tiff` | 0.11.3 | MIT | [link](https://github.com/image-rs/image-tiff) |
| `tinyvec` | 1.13.3 | Zlib OR Apache-2.0 OR MIT | [link](https://github.com/Lokathor/tinyvec) |
| `toml_datetime` | 1.1.3+spec-1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/toml-rs/toml) |
| `toml_edit` | 0.25.21+spec-1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/toml-rs/toml) |
| `toml_parser` | 1.1.7+spec-1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/toml-rs/toml) |
| `toml_writer` | 1.2.0+spec-1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/toml-rs/toml) |
| `tracing` | 0.1.44 | MIT | [link](https://github.com/tokio-rs/tracing) |
| `tracing-core` | 0.1.36 | MIT | [link](https://github.com/tokio-rs/tracing) |
| `ttf-parser` | 0.25.1 | MIT OR Apache-2.0 | [link](https://github.com/harfbuzz/ttf-parser) |
| `typed-path` | 0.13.0 | MIT OR Apache-2.0 | [link](https://github.com/chipsenkbeil/typed-path) |
| `typenum` | 1.20.1 | MIT OR Apache-2.0 | [link](https://github.com/paholg/typenum) |
| `unicode-ident` | 1.0.26 | (MIT OR Apache-2.0) AND Unicode-3.0 | [link](https://github.com/dtolnay/unicode-ident) |
| `unicode-normalization` | 0.1.26 | (MIT OR Apache-2.0) AND Unicode-3.0 | [link](https://github.com/unicode-rs/unicode-normalization) |
| `unicode-segmentation` | 1.13.3 | MIT OR Apache-2.0 | [link](https://github.com/unicode-rs/unicode-segmentation) |
| `unicode-width` | 0.2.2 | MIT OR Apache-2.0 | [link](https://github.com/unicode-rs/unicode-width) |
| `universal-hash` | 0.5.1 | MIT OR Apache-2.0 | [link](https://github.com/RustCrypto/traits) |
| `untrusted` | 0.9.0 | ISC | [link](https://github.com/briansmith/untrusted) |
| `v_frame` | 0.3.9 | BSD-2-Clause | [link](https://github.com/rust-av/v_frame) |
| `version_check` | 0.9.5 | MIT/Apache-2.0 | [link](https://github.com/SergioBenitez/version_check) |
| `wasm-bindgen` | 0.2.129 | MIT OR Apache-2.0 | [link](https://github.com/wasm-bindgen/wasm-bindgen) |
| `wasm-bindgen-macro` | 0.2.129 | MIT OR Apache-2.0 | [link](https://github.com/wasm-bindgen/wasm-bindgen/tree/master/crates/macro) |
| `wasm-bindgen-macro-support` | 0.2.129 | MIT OR Apache-2.0 | [link](https://github.com/wasm-bindgen/wasm-bindgen/tree/main/crates/macro-support) |
| `wasm-bindgen-shared` | 0.2.129 | MIT OR Apache-2.0 | [link](https://github.com/wasm-bindgen/wasm-bindgen/tree/master/crates/shared) |
| `web-time` | 1.1.0 | MIT OR Apache-2.0 | [link](https://github.com/daxpedda/web-time) |
| `webpki-roots` | 1.0.10 | CDLA-Permissive-2.0 | [link](https://github.com/rustls/webpki-roots) |
| `weezl` | 0.1.12 | MIT OR Apache-2.0 | [link](https://github.com/image-rs/weezl) |
| `wgpu` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `wgpu-core` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `wgpu-core-deps-apple` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `wgpu-hal` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `wgpu-naga-bridge` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `wgpu-types` | 30.0.1 | MIT OR Apache-2.0 | [link](https://github.com/gfx-rs/wgpu) |
| `winnow` | 1.0.5 | MIT | [link](https://github.com/winnow-rs/winnow) |
| `x25519-dalek` | 2.0.1 | BSD-3-Clause | [link](https://github.com/dalek-cryptography/curve25519-dalek/tree/main/x25519-dalek) |
| `y4m` | 0.8.0 | MIT | [link](https://github.com/image-rs/y4m.git) |
| `zerocopy` | 0.8.59 | BSD-2-Clause OR Apache-2.0 OR MIT | [link](https://github.com/google/zerocopy) |
| `zerocopy-derive` | 0.8.59 | BSD-2-Clause OR Apache-2.0 OR MIT | [link](https://github.com/google/zerocopy) |
| `zeroize` | 1.9.1 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/utils) |
| `zeroize_derive` | 1.5.0 | Apache-2.0 OR MIT | [link](https://github.com/RustCrypto/utils) |
| `zip` | 9.8.2 | MIT | [link](https://github.com/zip-rs/zip2) |
| `zlib-rs` | 0.6.8 | Zlib | [link](https://github.com/trifectatechfoundation/zlib-rs) |
| `zmij` | 1.0.23 | MIT | [link](https://github.com/dtolnay/zmij) |
| `zune-core` | 0.5.3 | MIT OR Apache-2.0 OR Zlib | [link](https://github.com/etemesi254/zune-image) |
| `zune-inflate` | 0.2.54 | MIT OR Apache-2.0 OR Zlib | [crates.io](https://crates.io/crates/zune-inflate) |
| `zune-jpeg` | 0.5.15 | MIT OR Apache-2.0 OR Zlib | [link](https://github.com/etemesi254/zune-image/tree/dev/crates/zune-jpeg) |
| `zune-jpegxl` | 0.5.2 | MIT OR Apache-2.0 OR Zlib | [link](https://github.com/etemesi254/zune-image/tree/dev/crates/zune-jpegxl) |
