#!/usr/bin/env python3
"""Makes the test-app fixture tree that TestAppFixtureTests and the on-screen checklist (sections 3 and 4) use.

    python3 tools/make-test-app-fixture.py ["<folder>"]

Writes "<folder>" (default: ~/LightTable-samples/lt-test-app) and refuses if it is already there and not empty. Every
picture is generated here, never anyone's photo, and the same each run. Inside:

    home/                                   the isolated run's fake home (empty)
    data/LTTEST-1127 Fixture Shoot/         no photoshoot.json: register it with "Add an existing photoshoot"
        Finals/, Exports/                   empty
        Originals/
            LTTEST-gradient.png             600 x 400 gradient, no sidecar
            LTTEST-flip.png + .xmp          600 x 400, white 80 x 80 square top LEFT in the pixels; the sidecar's
                                            crop.flip_h shows it top RIGHT, and Rotate right puts it bottom right
            LTTEST-spots.png + .xmp         400 x 300 texture with dark blobs A (100, 90) and B (300, 220) and bright
                                            mark C (300, 80); the sidecar heals A, removes B and darkens C with a
                                            radial mask (HealEngineTests' rotate-and-flip picture)
            LTTEST-5DM39758.CR2 + .xmp      a copy of the approved raw sample (LT_RAW_SAMPLE, else
                                            ~/LightTable-samples/lt-raw-sample/5DM39758.CR2) with exposure +0.3; left out,
                                            with a warning, when the sample is not there

Sidecars hold only `lc:settings` (LightCraft develop JSON), in the packet SidecarWriter.emptyPacket declares.
The LightTable.app build and ON-SCREEN-CHECKLIST.md that once sat beside data/ are not made here.
"""

import json
import math
import os
import shutil
import sys
from pathlib import Path
from xml.sax.saxutils import quoteattr

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else Path.home() / "LightTable-samples" / "lt-test-app"
SHOOT = ROOT / "data" / "LTTEST-1127 Fixture Shoot"
ORIGINALS = SHOOT / "Originals"
RAW = Path(os.environ.get("LT_RAW_SAMPLE") or Path.home() / "LightTable-samples" / "lt-raw-sample" / "5DM39758.CR2")

FLIP = {"crop": {"flip_h": True}}
SPOTS = {
    "spots": [
        {"mode": "heal", "points": [{"x": 0.25, "y": 0.3}], "size": 0.03, "feather": 50.0, "opacity": 100.0,
         "source_offset": {"x": 0.15, "y": 0.0}},
        {"mode": "remove", "points": [{"x": 0.75, "y": 0.7333}], "size": 0.03, "feather": 50.0, "opacity": 100.0,
         "source_offset": {"x": -0.1, "y": 0.0}},
    ],
    "masks": [
        {"id": 1, "name": "mark", "visible": True, "on_photo": True, "adjust": {"exposure": -2},
         "components": [{"shape": {"kind": "radial", "center": {"x": 0.75, "y": 0.2667}, "rx": 0.03, "ry": 0.03,
                                   "angle": 0, "feather": 0, "invert": False}}]},
    ],
}
EXPOSURE = {"light": {"exposure": 0.3}}


def sidecar(path, settings):
    value = quoteattr(json.dumps(settings, separators=(",", ":")), {'"': "&quot;"})
    path.write_text(
        '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
        'xmlns:lc="http://ns.lightcraft.app/lc/1.0/" xmlns:lt="http://ns.lighttable.app/lt/1.0/" '
        f'lc:settings={value}/></rdf:RDF></x:xmpmeta>\n', encoding="utf-8")


def label(image, text):
    try:
        font = ImageFont.load_default(size=20)
    except TypeError:
        font = ImageFont.load_default()
    ImageDraw.Draw(image).text((image.width // 2, image.height // 2), text, fill=(200, 200, 200), font=font, anchor="mm")


def gradient():
    image = Image.new("RGB", (600, 400))
    image.putdata([(40 + x * 160 // 600, 60 + y * 100 // 400, 150 - x * 100 // 600) for y in range(400) for x in range(600)])
    label(image, "LTTEST gradient")
    return image


def flip():
    # Every corner but the square's stays well under the test's 235 ceiling.
    image = Image.new("RGB", (600, 400))
    image.putdata([(50 + x * 60 // 600, 50 + y * 60 // 400, 90) for y in range(400) for x in range(600)])
    ImageDraw.Draw(image).rectangle((0, 0, 79, 79), fill=(255, 255, 255))
    label(image, "LTTEST flip")
    return image


def spots():
    def texture(x, y):
        if math.hypot(x - 100, y - 90) <= 6:
            return 30
        if math.hypot(x - 300, y - 220) <= 6:
            return 60
        if math.hypot(x - 300, y - 80) <= 6:
            return 230
        return int(120 + 15 * math.sin(x / 5) * math.cos(y / 7))
    image = Image.new("L", (400, 300))
    image.putdata([texture(x, y) for y in range(300) for x in range(400)])
    return image


def main():
    if ROOT.exists() and (not ROOT.is_dir() or any(ROOT.iterdir())):
        sys.exit(f"refusing: {ROOT} is already there and not empty")
    for folder in [ROOT / "home", ORIGINALS, SHOOT / "Finals", SHOOT / "Exports"]:
        folder.mkdir(parents=True, exist_ok=True)
    gradient().save(ORIGINALS / "LTTEST-gradient.png")
    flip().save(ORIGINALS / "LTTEST-flip.png")
    sidecar(ORIGINALS / "LTTEST-flip.xmp", FLIP)
    spots().save(ORIGINALS / "LTTEST-spots.png")
    sidecar(ORIGINALS / "LTTEST-spots.xmp", SPOTS)
    if RAW.is_file():
        shutil.copyfile(RAW, ORIGINALS / "LTTEST-5DM39758.CR2")
        sidecar(ORIGINALS / "LTTEST-5DM39758.xmp", EXPOSURE)
    else:
        print(f"warning: no raw sample at {RAW}, so LTTEST-5DM39758.CR2 is left out", file=sys.stderr)
    print(ROOT)


if __name__ == "__main__":
    main()
