#!/usr/bin/env python3
"""Makes a fake camera card for a from-scratch test of a new photoshoot (alpha 45).

    python3 tools/make-test-card.py ["<parent folder>"]
    LT_RAW_SAMPLE=~/LightTable-samples/lt-raw-sample/5DM39758.CR2 python3 tools/make-test-card.py
    LT_RAW_SAMPLE=… python3 tools/make-test-card.py --from-scratch ["<parent folder>"]     (alpha 47)

Writes ONE folder, "<parent>/TEST card (delete me)/" (default parent: $TMPDIR), and refuses if it is already there;
nothing else is touched. Every image is generated here (gradients, shapes, a "TEST nn" label) with an EXIF capture
date, never anyone's photo. Inside, as a card lays it out:

    DCIM/100CANON/IMG_0001.JPG … IMG_0008.JPG    generated JPEGs, captured on two days (two capture-date folders)
    DCIM/100CANON/IMG_0009.CR2 + IMG_0009.JPG    only with LT_RAW_SAMPLE: a COPY of that raw file under a card-style
                                                 name, beside a generated JPEG of the same stem (a raw + JPEG pair)

The raw sample is only read and copied, never changed, and is never committed to git. Use the card with Add from a
Card or Folder in LightTable. Needs Pillow (python3 -c "import PIL").

Alpha 47, --from-scratch: everything docs/MANUAL-TEST-from-scratch.md needs, in ONE folder, "<parent>/TEST from scratch
(delete me)/" (default parent: $TMPDIR): the card as above in "TEST card/", and two empty folders, "TEST Finals/" and
"TEST Photo Dump/", for a TEST persona, so the test's photoshoot, working copy and finals stay inside it too. Then it
prints the test's steps with these paths filled in. tools/make-test-photoshoot.py makes the other fixture (Add an
existing photoshoot); this one is for a new photoshoot.
"""

import os
import random
import shutil
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FROM_SCRATCH = "--from-scratch" in sys.argv[1:]
ARGS = [a for a in sys.argv[1:] if a != "--from-scratch"]
PARENT = Path(ARGS[0]).expanduser() if ARGS else Path(os.environ.get("TMPDIR", "/tmp"))
KIT = PARENT / "TEST from scratch (delete me)"
ROOT = KIT / "TEST card" if FROM_SCRATCH else PARENT / "TEST card (delete me)"
CARD = ROOT / "DCIM" / "100CANON"
STEPS = Path(__file__).resolve().parent.parent / "docs" / "MANUAL-TEST-from-scratch.md"
# (number, EXIF DateTimeOriginal)
SHOTS = [(n, f"2026:11:{14 if n <= 4 else 15} 1{n}:00:00") for n in range(1, 9)]
RAW_NUMBER = 9


def font(size):
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def picture(number, size=(1200, 800)):
    rng = random.Random(number)
    a = tuple(rng.randrange(40, 220) for _ in range(3))
    b = tuple(rng.randrange(40, 220) for _ in range(3))
    image = Image.composite(Image.new("RGB", size, a), Image.new("RGB", size, b), Image.linear_gradient("L").resize(size))
    draw = ImageDraw.Draw(image)
    for _ in range(5):
        x, y, r = rng.randrange(size[0]), rng.randrange(size[1]), rng.randrange(40, 160)
        draw.ellipse([x - r, y - r, x + r, y + r], outline=(255, 255, 255), width=6)
    draw.text((60, 60), f"TEST {number:02d}", fill=(255, 255, 255), font=font(140))
    draw.text((64, 230), "generated stand-in, not a photo", fill=(255, 255, 255), font=font(40))
    return image


def save(number, taken):
    exif = Image.Exif()
    exif[0x0110] = "TEST generator"          # Model
    exif.get_ifd(0x8769)[0x9003] = taken     # DateTimeOriginal
    path = CARD / f"IMG_{number:04d}.JPG"
    picture(number).save(path, "JPEG", quality=90, exif=exif)
    return path


def raw_date(path):
    """EXIF DateTimeOriginal of a TIFF-based raw (CR2, NEF, DNG …), or None if Pillow can't read it."""
    try:
        with Image.open(path) as opened:
            return opened.getexif().get_ifd(0x8769).get(0x9003)
    except Exception:
        return None


def main():
    top = KIT if FROM_SCRATCH else ROOT
    if top.exists():
        sys.exit(f"{top} is already there; nothing was written. Move it to the Trash first to make it again.")
    CARD.mkdir(parents=True)
    if FROM_SCRATCH:
        for name in ["TEST Finals", "TEST Photo Dump"]:
            (KIT / name).mkdir()
    for number, taken in SHOTS:
        save(number, taken)
    sample = os.environ.get("LT_RAW_SAMPLE")
    if sample:
        source = Path(sample).expanduser()
        if not source.is_file():
            sys.exit(f"LT_RAW_SAMPLE is not a file: {source}. The JPEGs are made; no raw was added.")
        raw = CARD / f"IMG_{RAW_NUMBER:04d}{source.suffix.upper()}"
        shutil.copyfile(source, raw)        # a copy; the sample itself is only read
        # The pair's JPEG gets the raw's own capture date, so both land in one capture-date folder, as a camera's do.
        save(RAW_NUMBER, raw_date(raw) or "2026:11:15 19:00:00")
        print(f"  raw + JPEG pair:      {raw.name} (a copy of {source.name}) and IMG_{RAW_NUMBER:04d}.JPG")
    else:
        print("  no raw (set LT_RAW_SAMPLE to a camera raw file to add a raw + JPEG pair)")
    print(f"Made {top}")
    print(f"  choose this folder in Add from a Card or Folder: {ROOT}")
    if FROM_SCRATCH:
        print_steps()


def print_steps():
    """The manual test's steps, from the doc, with this run's folders filled in."""
    text = STEPS.read_text(encoding="utf-8")
    steps = text[text.index("## Steps"):] if "## Steps" in text else text
    for placeholder, path in [("<KIT>", KIT), ("<CARD>", ROOT), ("<FINALS>", KIT / "TEST Finals"),
                              ("<PHOTO DUMP>", KIT / "TEST Photo Dump")]:
        steps = steps.replace(placeholder, str(path))
    print()
    print(steps)


if __name__ == "__main__":
    main()
