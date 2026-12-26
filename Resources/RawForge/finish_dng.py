#!/usr/bin/env python3
"""Turn RawForge's denoised DNG into one LightTable can develop like the original RAW.

Usage: finish_dng.py ORIGINAL_RAW DENOISED_DNG OUT_DNG [COLOUR_DNG]
       finish_dng.py --cfa ORIGINAL_RAW   (prints {"cfa": [rows, cols]}, the CFA repeat, so the right model is chosen)

RawForge writes the visible sensor area as a uint16 CFA (black 0, white 65535; X-Trans: the original's levels) with no
orientation, crop or EXIF, and its clipped highlights sit at a lower ceiling per colour (white balanced to neutral),
which pulls each colour's mean down. The CFA repeats every 2x2 (Bayer) or 6x6 (Fujifilm X-Trans) pixels.
This script fits one gain per CFA colour (R, G, B) on mid-tones that maps the denoised pixels back onto the
original's normalised scale (about 1.0 on the test CR2), fades to the original's own pixels in clipped and near-clipped
highlights, writes the result at the original's own black and white levels, and
gives it the original's orientation, default crop, colour matrix and as-shot white balance. When exiftool is on PATH it
then copies the original's EXIF, maker notes and lens data across (best effort; the DNG is valid without them).

COLOUR_DNG (ND-TONE) is LightTable's engine's DNG of the original (`lt.cameraColourDng`). A RAF or CR2 has no colour
matrices: the engine develops it with a look fitted to its camera JPEG, and its DNG carries that look as colour tags
(forward matrix, hue/saturation map, tone curve, baseline exposure, as-shot white) and the white level it reads the raw
with. The result takes those in place of LibRaw's matrix and white level, so it develops with the RAW's tone and white
balance; without them it rendered darker and off-white (on the test RAF, sRGB mean 172 against 151).
From process V1005 the COLOUR_DNG's XMP also carries `LightTable:BaseAnchor`, the point the RAW's Adobe-like base
anchors on (no DNG tag holds it); the result carries it too, in an XMP packet of its own, so it develops at the RAW's
brightness with the base on. Without it (a COLOUR_DNG of an older process) nothing is added.

Exit status: 0 done, 2 bad arguments, 3 a photo this cannot finish (size or CFA layout differs), 1 anything else.
The last stdout line is a JSON summary.
"""

import json
import re
import shutil
import subprocess
import sys

import numpy as np
import rawpy
import tifffile

# Fit only on mid-tones where neither side is near black (where the original is clipped at 0) or clipped.
FIT_LOW, FIT_HIGH = 0.02, 0.8
DENOISED_CLIP = 0.98
# An original pixel at or above this share of the clip level is clipped.
CLIPPED = 0.999
# Highlights: from this fraction of a colour's clip ceiling up to HIGHLIGHT_END the result fades from the denoised
# pixel to the original one, so blown and near-blown highlights keep the original's values (little noise up there).
HIGHLIGHT_START, HIGHLIGHT_END = 0.8, 0.95

# ND-TONE: the result's TIFF ImageDescription (SuperDenoisePaths.finishMark): a result without it is made again.
FINISH_MARK = "LightTable Neural Denoise 3"

# The colour model a COLOUR_DNG gives (DNG 1.6 tag codes): matrices, white, exposure and profile look. Never image
# structure (size, CFA, levels, crop), which stays the original's as LibRaw reads it.
COLOUR_TAGS = {
    50721, 50722,  # ColorMatrix1, 2
    50723, 50724,  # CameraCalibration1, 2
    50727, 50728, 50729,  # AnalogBalance, AsShotNeutral, AsShotWhiteXY
    50730, 51109,  # BaselineExposure, BaselineExposureOffset
    50778, 50779,  # CalibrationIlluminant1, 2
    50931, 50932, 50936, 50941,  # CameraCalibrationSignature, ProfileCalibrationSignature, ProfileName, ProfileEmbedPolicy
    50937, 50938, 50939, 51107,  # ProfileHueSatMapDims, Data1, Data2, Encoding
    50940,  # ProfileToneCurve
    50964, 50965,  # ForwardMatrix1, 2
    50981, 50982, 51108,  # ProfileLookTableDims, Data, Encoding
    51110,  # DefaultBlackRender
}
WHITE_LEVEL = 50717
XMP_TAG = 700
# V1005 (LightTable fork): the base anchor property of a COLOUR_DNG's XMP, copied into the result's own packet.
BASE_ANCHOR = re.compile(r'LightTable:BaseAnchor=(["\'])([^"\']*)\1')
LT_XMP_NS = "http://ns.gradivis.com/lighttable/1.0/"
# How far the engine's white level may sit from LibRaw's and still describe the same samples (1% on the test CR2).
WHITE_TOLERANCE = 0.1
CFA_PHOTOMETRIC = 32803

# LibRaw's flip to TIFF Orientation.
FLIP_TO_ORIENTATION = {0: 1, 3: 3, 5: 8, 6: 6}


class Unsupported(Exception):
    pass


SUPPORTED_REPEATS = {(2, 2), (6, 6)}


def dng_colours(raw):
    """The original's CFA repeat (2x2 Bayer or 6x6 X-Trans) as DNG colour indices (0 R, 1 G, 2 B); LibRaw numbers the
    second green 3."""
    desc = raw.color_desc.decode()
    letters = [[desc[i] for i in row] for row in raw.raw_pattern.tolist()]
    if (len(letters), len(letters[0]) if letters else 0) not in SUPPORTED_REPEATS or any(len(r) != len(letters[0]) for r in letters):
        raise Unsupported("only Bayer (2x2) and X-Trans (6x6) sensors are supported")
    if any(c not in "RGB" for row in letters for c in row):
        raise Unsupported(f"colour filter {desc} is not red, green and blue")
    return [["RGB".index(c) for c in row] for row in letters]


def repeat(colours):
    return len(colours), len(colours[0])


def tiled(per_position, shape):
    """A per-CFA-position table tiled over the whole picture."""
    rows, cols = len(per_position), len(per_position[0])
    return np.tile(np.array(per_position, dtype=np.float64), (shape[0] // rows + 1, shape[1] // cols + 1))[:shape[0], :shape[1]]


def positions(colours, c):
    """Every (dy, dx) in the repeat whose colour is c."""
    rows, cols = repeat(colours)
    return [(dy, dx) for dy in range(rows) for dx in range(cols) if colours[dy][dx] == c]


def black_per_position(raw):
    per_channel = raw.black_level_per_channel
    return [[float(per_channel[i]) for i in row] for row in raw.raw_pattern.tolist()]


def rational(value, denominator=10000):
    return [int(round(value * denominator)), denominator]


def clip_ceilings(clipped, denoised, colours):
    """Where the original sensor clipped, RawForge leaves each colour at a lower ceiling of its own (the highlight is
    white balanced to neutral: on the test CR2 R stops near 0.46, G 0.85, B 0.63 while the original reads 1.0). The
    ceiling is the denoised value typical of clipped pixels; None when too few clipped pixels to tell."""
    rows, cols = repeat(colours)
    ceilings = {}
    for c in range(3):
        values = [denoised[dy::rows, dx::cols][clipped[dy::rows, dx::cols]] for dy, dx in positions(colours, c)]
        values = np.concatenate(values)
        ceilings[c] = float(np.median(values)) if values.size >= 1000 else None
    return ceilings


def fit_gains(original, denoised, colours, ceilings):
    """One gain per colour, the median of original / denoised over mid-tones below the clip ceiling; the denoiser
    keeps the mean, so it is well posed. The least-squares gain through the origin is returned too, for the report."""
    rows, cols = repeat(colours)
    sums = {c: [0.0, 0.0, 0, []] for c in range(3)}
    for dy in range(rows):
        for dx in range(cols):
            o = original[dy::rows, dx::cols]
            d = denoised[dy::rows, dx::cols]
            ceiling = ceilings[colours[dy][dx]]
            top = DENOISED_CLIP if ceiling is None else min(DENOISED_CLIP, HIGHLIGHT_START * ceiling)
            mask = (o > FIT_LOW) & (o < FIT_HIGH) & (d > 0) & (d < top)
            om, dm = o[mask], d[mask]
            s = sums[colours[dy][dx]]
            s[0] += float(np.dot(om, dm))
            s[1] += float(np.dot(dm, dm))
            s[2] += int(mask.sum())
            s[3].append(om / dm)
    gains, least_squares = {}, {}
    for c, (od, dd, n, ratios) in sums.items():
        if n < 1000 or dd == 0:
            raise Unsupported(f"too few mid-tone pixels to fit colour {'RGB'[c]}")
        # The median ratio is the gain: least squares weights the brightest pixels most, and near-clipped neighbours
        # of blown highlights (desaturated by RawForge) pulled it to 1.2 for G on the test CR2 while the median is 1.0.
        gains[c] = float(np.median(np.concatenate(ratios)))
        least_squares[c] = od / dd
    return gains, least_squares


def mean_ratios(original, finished, colours):
    rows, cols = repeat(colours)
    out = {}
    for c in range(3):
        o_sum = f_sum = 0.0
        for dy, dx in positions(colours, c):
            o_sum += float(original[dy::rows, dx::cols].sum())
            f_sum += float(finished[dy::rows, dx::cols].sum())
        out["RGB"[c]] = f_sum / o_sum if o_sum else None
    return out


def base_anchor_packet(xmp):
    """An XMP packet holding only the COLOUR_DNG's `LightTable:BaseAnchor` (V1005), as bytes; None when it has none."""
    text = xmp.decode("utf-8", "replace") if isinstance(xmp, (bytes, bytearray)) else str(xmp or "")
    found = BASE_ANCHOR.search(text)
    if not found:
        return None
    parts = found.group(2).split()
    try:
        x, y = (float(v) for v in parts)
    except ValueError:
        return None
    if not (len(parts) == 2 and np.isfinite(x) and np.isfinite(y) and x > 0 and y > 0):
        return None
    return ('<?xpacket begin="\ufeff" id="W5M0MpCehiHzreSzNTczkc9d"?>\n'
            '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
            f'<rdf:Description rdf:about="" xmlns:LightTable="{LT_XMP_NS}" LightTable:BaseAnchor="{x!r} {y!r}"/>'
            '</rdf:RDF></x:xmpmeta>\n<?xpacket end="w"?>').encode("utf-8")


def camera_colour(path):
    """The COLOUR_DNG's colour tags as tifffile extratags (with its base anchor as an XMP packet of its own, V1005), and
    the white level of its raw image (None if not one)."""
    with tifffile.TiffFile(path) as tif:
        first = tif.pages[0]
        tags = []
        for tag in first.tags.values():
            if tag.code in COLOUR_TAGS:
                value = tag.value.tolist() if isinstance(tag.value, np.ndarray) else tag.value
                tags.append((tag.code, int(tag.dtype), tag.count, value, True))
            elif tag.code == XMP_TAG:
                packet = base_anchor_packet(tag.value)
                if packet:
                    tags.append((XMP_TAG, 1, len(packet), packet, True))
        white = None
        for page in [first, *(first.pages or [])]:
            if page.photometric == CFA_PHOTOMETRIC and WHITE_LEVEL in page.tags:
                level = page.tags[WHITE_LEVEL].value
                white = float(level[0] if isinstance(level, tuple) else level)
                break
    if not any(code == 50721 for code, *_ in tags):
        raise Unsupported("the engine's DNG of the photo has no colour matrix")
    return tags, white


def copy_metadata(original_path, out_path):
    """Best effort: EXIF, maker notes and lens data from the original. Image-structure tags are never copied
    (exiftool treats them as unsafe), and Orientation stays the one this script wrote."""
    exiftool = shutil.which("exiftool")
    if not exiftool:
        return "exiftool not found"
    args = [exiftool, "-q", "-q", "-overwrite_original", "-TagsFromFile", original_path,
            "-EXIF:all", "-MakerNotes:all", "-XMP:all", "-IPTC:all",
            "--IFD0:Orientation", "--IFD0:ImageDescription", "--IFD1:all", "--PreviewImage", "--ThumbnailImage", "--JpgFromRaw", out_path]
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode != 0:
        return "exiftool failed: " + (result.stderr.strip() or str(result.returncode))
    # Camera profiles match on UniqueCameraModel, which Adobe writes as "Make Model" unless the model already
    # starts with the make (Canon's "Canon EOS 5D Mark III").
    read = subprocess.run([exiftool, "-s3", "-IFD0:Make", "-IFD0:Model", out_path], capture_output=True, text=True)
    lines = read.stdout.splitlines()
    if read.returncode == 0 and len(lines) == 2 and lines[1].strip():
        make, model = lines[0].strip(), lines[1].strip()
        unique = model if model.lower().startswith(make.split()[0].lower()) else f"{make} {model}"
        subprocess.run([exiftool, "-q", "-q", "-overwrite_original", f"-IFD0:UniqueCameraModel={unique}", out_path],
                       capture_output=True, text=True)
    return "copied"


def finish(original_path, denoised_path, out_path, colour_path=None):
    with rawpy.imread(original_path) as raw:
        visible = raw.raw_image_visible.astype(np.float64)
        colours = dng_colours(raw)
        black = black_per_position(raw)
        white = float(raw.white_level)
        sizes = raw.sizes
        cam_xyz = np.array(raw.rgb_xyz_matrix[:3], dtype=np.float64)
        cam_wb = [float(v) for v in raw.camera_whitebalance[:3]]

    with tifffile.TiffFile(denoised_path) as tif:
        page = tif.pages[0]
        denoised = page.asarray().astype(np.float64)
        tags = page.tags
        d_pattern = list(tags["CFAPattern"].value) if "CFAPattern" in tags else [0, 1, 1, 2]
        d_white = float(tags["WhiteLevel"].value if "WhiteLevel" in tags else 65535)
        d_black_tag = tags["BlackLevel"].value if "BlackLevel" in tags else (0, 1)
    d_black = d_black_tag[0] / d_black_tag[1] if isinstance(d_black_tag, tuple) and len(d_black_tag) >= 2 else 0.0

    if denoised.shape != visible.shape:
        raise Unsupported(f"denoised size {denoised.shape} differs from the visible area {visible.shape}")
    if [c for row in colours for c in row] != [int(v) for v in d_pattern]:
        raise Unsupported(f"CFA layout {colours} differs from the denoised {d_pattern}")

    black_map = tiled(black, visible.shape)
    original = np.clip((visible - black_map) / (white - black_map), 0.0, 1.0)
    denoised = np.clip((denoised - d_black) / (d_white - d_black), 0.0, 1.0)

    colour_tags, colour_white = camera_colour(colour_path) if colour_path else ([], None)
    # The engine reads the raw with its own white level, not LibRaw's (15636 against 15488 on the test CR2, 16320
    # against 16383 on the RAF): the result declares the engine's, and its faded highlights keep the original's own
    # values, so they clip where the RAW's do. A white far from LibRaw's is on another scale (a decoder that rescales its
    # samples), so it is not taken.
    out_white = colour_white if colour_white and abs(colour_white - white) <= WHITE_TOLERANCE * white else white
    # Clipped by the lower of the two: LibRaw's one level per camera is over what a 5D Mark III reads at some ISOs (15488
    # against 15334, the engine's 15276), and by it alone no highlight of those was found clipped, so none was kept.
    clipped = visible >= black_map + CLIPPED * (min(white, out_white) - black_map)
    ceilings = clip_ceilings(clipped, denoised, colours)
    gains, least_squares = fit_gains(original, denoised, colours, ceilings)

    def per_position(values):
        return tiled([[values[c] for c in row] for row in colours], visible.shape)

    normalised = np.clip(denoised * per_position(gains), 0.0, 1.0)
    ceiling_map = per_position({c: (v if v is not None else np.inf) for c, v in ceilings.items()})
    fade = np.clip((denoised / ceiling_map - HIGHLIGHT_START) / (HIGHLIGHT_END - HIGHLIGHT_START), 0.0, 1.0)
    fade[clipped] = 1.0
    ceiling = max(white, out_white)
    out = (normalised * (white - black_map) + black_map) * (1.0 - fade) + np.minimum(visible, ceiling) * fade
    normalised = normalised * (1.0 - fade) + original * fade
    highlight_share = float((fade > 0).mean())
    finished = np.clip(np.rint(out), 0, ceiling).astype(np.uint16)
    del denoised, ceiling_map, fade, out

    after = mean_ratios(original, np.clip(normalised, 0.0, 1.0), colours)
    height, width = finished.shape

    # The crop margins are counted from the full sensor; the visible area starts at the margins.
    crop_x = max(0, sizes.crop_left_margin - sizes.left_margin)
    crop_y = max(0, sizes.crop_top_margin - sizes.top_margin)
    crop_w = sizes.crop_width or width
    crop_h = sizes.crop_height or height
    if crop_x + crop_w > width or crop_y + crop_h > height:
        crop_x, crop_y, crop_w, crop_h = 0, 0, width, height
    orientation = FLIP_TO_ORIENTATION.get(sizes.flip, 1)

    neutral = [cam_wb[1] / v if v else 1.0 for v in cam_wb]
    color_matrix = [part for value in cam_xyz.flatten() for part in rational(value)]
    black_flat = [part for row in black for value in row for part in rational(value, 1)]
    rows, cols = repeat(colours)

    camera = "LightTable Super Denoise"
    # TIFF types: 1 BYTE, 2 ASCII, 3 SHORT, 4 LONG, 5 RATIONAL, 10 SRATIONAL (rationals as flat numerator, denominator).
    extratags = [
        (254, 4, 1, 0, False),
        (274, 3, 1, orientation, True),
        (50706, 1, 4, [1, 4, 0, 0], True),
        # 1.3: forward matrices and profile maps (a COLOUR_DNG's) are DNG 1.2 and later.
        (50707, 1, 4, [1, 3, 0, 0], True),
        (50708, 2, len(camera), camera, True),
        (33421, 3, 2, [rows, cols], True),
        (33422, 1, rows * cols, [c for row in colours for c in row], True),
        (50710, 1, 3, [0, 1, 2], True),
        (50711, 3, 1, 1, True),
        (50713, 3, 2, [rows, cols], True),
        (50714, 5, rows * cols, black_flat, True),
        (50717, 4, 1, int(out_white), True),
        (50719, 4, 2, [crop_x, crop_y], True),
        (50720, 4, 2, [crop_w, crop_h], True),
        (50721, 10, 9, color_matrix, True),
        (50728, 5, 3, [part for v in neutral for part in rational(v)], True),
        (50778, 3, 1, 21, True),
    ]
    if colour_tags:
        given = {code for code, *_ in colour_tags}
        extratags = [t for t in extratags if t[0] not in given and t[0] not in COLOUR_TAGS] + colour_tags
    extratags.sort(key=lambda t: t[0])
    tifffile.imwrite(out_path, finished, photometric=32803, planarconfig=1, extrasamples=[],
                     software="LightTable Super Denoise", description=FINISH_MARK, metadata=None, extratags=extratags)
    metadata = copy_metadata(original_path, out_path)

    return {
        "gains": {"RGB"[c]: round(g, 5) for c, g in gains.items()},
        "least_squares_gains": {"RGB"[c]: round(g, 5) for c, g in least_squares.items()},
        "mean_ratio_after": {k: (round(v, 5) if v is not None else None) for k, v in after.items()},
        "clip_ceilings": {"RGB"[c]: (round(v, 4) if v is not None else None) for c, v in ceilings.items()},
        "highlight_share": round(highlight_share, 5),
        "size": [width, height],
        "crop": [crop_x, crop_y, crop_w, crop_h],
        "orientation": orientation,
        "black": black,
        "white": out_white,
        "colour": "engine" if colour_tags else "libraw",
        "metadata": metadata,
    }


def cfa(original_path):
    with rawpy.imread(original_path) as raw:
        return {"cfa": list(repeat(dng_colours(raw)))}


def main(argv):
    probe = len(argv) == 3 and argv[1] == "--cfa"
    if len(argv) not in (4, 5) and not probe:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    try:
        summary = cfa(argv[2]) if probe else finish(*argv[1:])
    except Unsupported as error:
        print(f"unsupported: {error}", file=sys.stderr)
        return 3
    print(json.dumps(summary))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
