# libwebp 1.6.0 (vendored)

The WebP encoder LightTable uses for previews (alpha 38). ImageIO reads WebP but cannot write it.

- `lib/libwebp.a`, `lib/libsharpyuv.a`: static libraries, arm64 only, minimum macOS 15.0, copied on 2026-11-15 from
  Homebrew's `webp` 1.6.0 bottle (`/opt/homebrew/Cellar/webp/1.6.0`). SHA-256:
  - libwebp.a `4bf980c45a515c866233df3517961e4738fcb295e9147c65cb91cbe8d496a8d8`
  - libsharpyuv.a `a44444b22ac3cdda753e1de9f8e3894e7f1221a8fe86ba4fa365c207312602c8`
- `include/webp/encode.h`, `include/webp/types.h`: the public headers the encoder needs, unchanged.
- `include/module.modulemap`: our own, so Swift can `import CWebP`; it links both libraries statically.
- `COPYING` (BSD-3-Clause, Copyright (c) 2010, Google Inc.) and `PATENTS` (Google's additional patent grant): unchanged from the
  1.6.0 release tarball.

Upstream: https://chromium.googlesource.com/webm/libwebp, release tarball
https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz

To update: copy the same four files from a newer Homebrew `webp` (or build the tarball for arm64) and update the
hashes above.
