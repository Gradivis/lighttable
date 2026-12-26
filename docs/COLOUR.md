# Colour

How LightTable handles colour, so gradients do not band and a photo looks the same from camera to gallery. The recipe below is settled; everything under "Proposed" is still open, and where it differs from the recipe the recipe wins.

## The recipe

| Step | Standard |
|---|---|
| Edit | 16-bit |
| 16 to 8-bit step | Dither (or grain) at that step, once, at the end |
| Master | 16-bit TIFF |
| Finals | sRGB, 8-bit JPEG, quality 100, 4:4:4 (no chroma subsampling) |
| Never | ProPhoto at 8 bits |

Optional later: 10-bit HEIC or AVIF for Apple screens. Not decided.

What LightTable does today against it: finals are rendered sRGB 8-bit JPEG at quality 100, 4:4:4, since alpha 45 (below); the 16-bit TIFF master is not built yet; LightTable has no dither step of its own (it never converts a final's depth).

## What is done today

- **Previews** (alpha 38): ImageIO decodes the original (raw included), the image is drawn into an 8-bit sRGB buffer, and libwebp encodes it with no colour profile. A wide-gamut original's preview is slightly less saturated at the extremes.
- **Grid thumbnails**: drawn by ImageIO, which honours an embedded profile; the system colour-manages them to the display.
- **Web variants** for galleries: redrawn into 8-bit sRGB, profile and metadata stripped, so every browser shows the same colours.
- **Finals' previews** (alpha 39): the same path as the originals' previews.

## Decided

- **Finals JPEGs are sRGB, 8-bit.** The standard for every final in a photoshoot's Finals folder, the files galleries are made from. Alpha 42's Export to Finals renders them so: `lightcraft-cli render` with `--quality 92 --opt colorSpace=srgb --opt bitDepth=8`, full size, an sRGB profile embedded (a unit test renders a Display P3 image and reads back an 8-bit JPEG tagged sRGB). Quality 92 is LightCraft's own default, written out so a change of default in LightCraft never changes finals unnoticed. **Alpha 45: quality 100**, LightCraft's highest (4:4:4, no chroma subsampling), with `--opt sharpen=none --opt metadata=all`, and Lightroom's export at quality 1.0, each in one named constant (`LightCraft.jpegQuality`, `Finals.jpegQuality` in the plugin); still sRGB 8-bit. 16-bit TIFF for print is a later slice, direction decided.
- **Print-quality exports will be 16-bit TIFF.** A decided direction, not built: no slice has it yet, and alpha 42 exports JPEG only.

## Proposed

### Previews and thumbnails

Keep sRGB for previews. They are a browsing cache, not a final; sRGB is what an untagged WebP is read as everywhere, so there is no wrong reading. Display P3 would keep the saturated edges a P3 screen can show, but the WebP would then need an embedded ICC profile (libwebp's simple encoder writes none; it needs the mux API, a small addition, about 0.5 KB per file for the profile), and anything that ignores the profile would show it washed out. Cost of P3 is modest in code; the benefit is only visible on saturated colours on a P3 display. **Uncertain:** whether the slight desaturation is noticeable in real photos.

Banding in a preview is mostly from WebP quality 80 on smooth skies and skin, not from the colour space. If it shows, quality 85 to 90 costs some size; it does not need 16 bits.

### Reading finals

Always decode through ImageIO without asking it to ignore profiles, so an embedded profile (sRGB, Display P3, Adobe RGB, ProPhoto) is honoured and converted to the display. A final with no profile is treated as sRGB. Never strip a final's profile; LightTable only ever reads finals.

### Exports from Lightroom Classic and LightCraft

- **Finals JPEGs (what galleries are made from)**: sRGB, 8-bit (JPEG cannot hold more), quality about 90 or higher (since superseded: quality 100, 4:4:4, the recipe above), full resolution. sRGB because the web and most viewers assume it; a gallery's web variants are converted to sRGB anyway, so exporting in a wider space only defers the conversion. Display P3 JPEGs are an option for wide gamut on Apple screens, but the web variants would still be sRGB unless that changes too.
- **Working files and re-edits**: 16-bit TIFF (or PSD) in a wide space (ProPhoto RGB or Adobe RGB) when a file goes on to Photoshop or another editor. The raw plus its XMP stays the true master.
- **Why 8-bit gradients band**: 8 bits give 256 levels per channel. A smooth sky or a soft studio backdrop can span only 20 to 40 of them across the frame, so each step is a visible band, and every further edit (curves, saturation) on an 8-bit file spreads the steps further apart. 16-bit gives 65,536 levels, so edits do not open gaps; the banding then only comes from the final 8-bit export, where dither hides it.
- **Dither**: converting from 16-bit to 8-bit with a little noise (dither) breaks the bands into grain the eye does not see. Lightroom Classic's export does not offer a dither switch and its behaviour is not documented (**uncertain**); Photoshop's "Use Dither" in Color Settings does. A deliberate small amount of grain on smooth areas has the same effect.
- **ProPhoto into 8-bit is the classic banding trap**: ProPhoto's huge gamut spreads 256 levels over colours that mostly do not exist in a photo. Never export ProPhoto at 8 bits.

### Practical settings to avoid banding

1. Edit raws (Lightroom Classic and LightCraft both work at high precision internally).
2. Export finals as sRGB JPEG, quality 90 or more; check skies and backdrops at 100%.
3. For files that go on to another editor, export 16-bit TIFF, and only convert to 8-bit once, at the end.
4. Where a smooth area bands in the final, add light grain before export rather than raising JPEG quality further.
5. Keep web variants and previews in sRGB; if banding shows there, raise WebP quality before anything else.
6. Calibrate the display you edit on; banding seen only on one screen is often the screen.

