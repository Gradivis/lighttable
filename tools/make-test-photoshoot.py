#!/usr/bin/env python3
"""Makes the TEST photoshoot for alpha 40's Add an existing photoshoot.

    python3 tools/make-test-photoshoot.py ["<parent folder>"]

Writes ONE folder, "<parent>/TEST photoshoot (delete me)/" (default parent: ~/LightTable-samples), and refuses if it is already
there; nothing else is touched. Every image is generated here (gradients, noise, shapes, a "TEST nn" label), never
anyone's photo. Inside:

    TEST Rooftops/                    the folder to add (no photoshoot.json, so adding it is the test)
        Finals/                       three generated finals, one sharing a stem with a flagged original
        picks.json                    picks and flags as the app writes them, under another photoshoot id
        originals.json                the originals index, as Add from a Card or Folder writes it
        previews/<date>/<name>-<first 12 hex of SHA-256>.webp   lossy WebP, quality 80, as the app makes them
    Originals (working copy)/         16 generated originals in two capture-date folders, read-only (0444) as ingest
                                      leaves them; three are named .CR3 but hold a small JPEG (stand-ins)

One picked original is missing on purpose, and two originals are flagged for deletion (one also picked).
Needs Pillow with WebP (python3 -c "import PIL.features as f; print(f.check('webp'))").
"""

import hashlib
import json
import os
import random
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

PARENT = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else Path.home() / "LightTable-samples"
ROOT = PARENT / "TEST photoshoot (delete me)"
SHOOT = ROOT / "TEST Rooftops"
WORKING = ROOT / "Originals (working copy)"
SEEDED_ID = "test-seeded-photoshoot-id"
NOW = "2026-11-15T18:00:00Z"

# (capture-date folder, file name, saved as)
ORIGINALS = [("2026-11-01", f"IMG_{n:04d}.{ext}", fmt) for n, ext, fmt in [
    (1, "JPG", "JPEG"), (2, "JPG", "JPEG"), (3, "JPG", "JPEG"), (4, "PNG", "PNG"),
    (5, "JPG", "JPEG"), (6, "CR3", "JPEG"), (7, "JPG", "JPEG"), (8, "JPG", "JPEG")]] + \
    [("2026-11-02", f"IMG_{n:04d}.{ext}", fmt) for n, ext, fmt in [
        (9, "JPG", "JPEG"), (10, "PNG", "PNG"), (11, "JPG", "JPEG"), (12, "CR3", "JPEG"),
        (13, "PNG", "PNG"), (14, "JPG", "JPEG"), (15, "CR3", "JPEG"), (16, "JPG", "JPEG")]]
PICKED = ["2026-11-01/IMG_0002.JPG", "2026-11-01/IMG_0006.CR3", "2026-11-02/IMG_0011.JPG", "2026-11-02/IMG_0099.JPG"]  # 0099: missing
FLAGGED = ["2026-11-01/IMG_0006.CR3", "2026-11-02/IMG_0014.JPG"]
FINALS = [("TEST final 01.jpg", 21), ("TEST final 02.jpg", 22), ("IMG_0006.jpg", 23)]


def font(size):
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def picture(number, size=(1200, 800)):
    rng = random.Random(number)
    w, h = size
    a = [rng.randrange(40, 220) for _ in range(3)]
    b = [rng.randrange(40, 220) for _ in range(3)]
    image = Image.new("RGB", size)
    pixels = image.load()
    for y in range(h):
        for x in range(0, w, 4):
            t = (x / w + y / h) / 2
            noise = rng.randrange(-12, 13)
            colour = tuple(max(0, min(255, int(a[i] + (b[i] - a[i]) * t) + noise)) for i in range(3))
            for dx in range(4):
                pixels[x + dx, y] = colour
    draw = ImageDraw.Draw(image)
    for _ in range(5):
        x, y, r = rng.randrange(w), rng.randrange(h), rng.randrange(40, 160)
        shape = draw.ellipse if rng.random() < 0.5 else draw.rectangle
        shape([x - r, y - r, x + r, y + r], outline=(255, 255, 255), width=6)
    draw.text((60, 60), f"TEST {number:02d}", fill=(255, 255, 255), font=font(140))
    draw.text((64, 230), "generated stand-in, not a photo", fill=(255, 255, 255), font=font(40))
    return image


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def iso(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")


def main():
    if ROOT.exists():
        sys.exit(f"{ROOT} is already there; nothing was written. Move it to the Trash first to make it again.")
    for folder in [SHOOT / "Finals", WORKING]:
        folder.mkdir(parents=True)

    index = {}
    for at, (day, name, fmt) in enumerate(ORIGINALS):
        number = int(name[4:8])
        path = WORKING / day / name
        path.parent.mkdir(exist_ok=True)
        picture(number).save(path, fmt, **({"quality": 88} if fmt == "JPEG" else {}))
        mtime = datetime(2026, int(day[5:7]), int(day[8:10]), 10, at, tzinfo=timezone.utc).timestamp()
        os.utime(path, (mtime, mtime))
        digest = sha256(path)
        key = f"{day}/{name}"
        index[key] = {"bodySerial": None, "captured": None, "fileNumber": number, "imageUniqueID": None, "ingested": NOW,
                      "mtime": iso(mtime), "name": name, "sha256": digest, "shutterCount": None, "size": path.stat().st_size,
                      "source": "TEST generator", "stem": Path(name).stem}
        preview = SHOOT / "previews" / day / f"{name}-{digest[:12]}.webp"
        preview.parent.mkdir(parents=True, exist_ok=True)
        with Image.open(path) as opened:
            image = opened.convert("RGB")
            image.thumbnail((1600, 1600))
            image.save(preview, "WEBP", quality=80)
        os.chmod(path, 0o444)

    for name, number in FINALS:
        picture(number, size=(1600, 1067)).save(SHOOT / "Finals" / name, "JPEG", quality=90)

    write_json(SHOOT / "originals.json", {"originals": index, "photoshoot": SEEDED_ID, "version": 1})
    write_json(SHOOT / "picks.json", {
        "flags": {"deletion": {"files": {k: {"flagged": NOW} for k in FLAGGED}, "folder": str(WORKING),
                               "label": "Flagged for deletion", "updated": NOW}},
        "photoshoot": SEEDED_ID,
        "stages": {"editing": {"files": {k: {"selected": NOW} for k in PICKED}, "folder": str(WORKING),
                               "label": "Selected for editing", "updated": NOW}},
        "version": 1})
    print(f"Made {ROOT}")
    print(f"  add this folder:      {SHOOT}")
    print(f"  Originals:            {WORKING}")
    print(f"  Finals:               {SHOOT / 'Finals'}")


if __name__ == "__main__":
    main()
