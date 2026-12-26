# The app icon

An original drawing: a ring of woven light trails, teal to amber, on black. Every curve is computed in `tools/lighttable_ring_icon.py`; there is no stock art and no artwork file behind it.

```sh
python3 tools/lighttable_ring_icon.py
```

It needs Python 3, Pillow and Google Chrome, which it runs without a window to turn the drawing into pictures. It writes every Mac file that uses the icon:

- `docs/icon/AppIcon-source-1024.png`: the full square, no transparency.
- `LightTable/LightTable.icon/Assets/light-table.png`: the ring alone. `LightTable.icon` is an Icon Composer file that puts it on a near-black gradient; Xcode compiles it into the Mac app's icon (`ASSETCATALOG_COMPILER_APPICON_NAME: LightTable`).
- `LightTable/Assets.xcassets/AppIcon.appiconset`: the ten Mac sizes, on Apple's icon grid (an 824 point rounded square centred on 1024, with a soft shadow). The 16 and 32 point sizes are redrawn with fewer, heavier trails. Not used by the build; kept for anything that needs a plain PNG.

LightTable Mobile has its own icon, a lit panel with four frames, drawn by `tools/make-app-icon.swift`:

```sh
swift tools/make-app-icon.swift ../lighttable-mobile
```
