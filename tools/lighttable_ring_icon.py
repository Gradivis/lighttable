#!/usr/bin/env python3
"""LightTable app icon: a ring of woven light trails, drawn entirely from geometry in this file.

Origin: every curve is an ellipse computed below. No stock art, photographs, fonts or image services.
Tools:  Python 3 standard library (writes the SVGs), Google Chrome in headless mode (SVG to PNG),
        Pillow (resizing). Set CHROME if Chrome is somewhere else.

Usage:  python3 tools/lighttable_ring_icon.py [--out FOLDER]

Writes, from the repository's root (or into FOLDER instead):
  docs/icon/AppIcon-source-1024.png                    the full square, opaque, no corners, rim or shadow
  LightTable/LightTable.icon/Assets/light-table.png    the ring on transparency, same scale as the full square
  LightTable/Assets.xcassets/AppIcon.appiconset/*.png  the ten Mac sizes; 16 and 32 points have fewer, heavier trails
"""
import argparse, math, os, subprocess, tempfile

BG_TOP, BG_BOTTOM = "#10171a", "#040607"
TRAIL = [(0, "#22d6c8"), (.24, "#7cf0f2"), (.46, "#4a8cff"), (.63, "#ffd3a0"), (.76, "#ffab3d"), (1, "#ff5a26")]
RING = (364, 172, 32)                      # outer radius, inner radius, trails
SMALL = {"32": (5, 27), "16": (3, 50)}     # trails, line width
C = 512
FULL = 1024/824      # the tile body is 824 wide; full-bleed art fills the square
SCREEN = 'style="mix-blend-mode:screen"'
CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")

num = lambda v: f"{v:.2f}".rstrip("0").rstrip(".")
def path(points, close=False):
    return "M" + "L".join(f"{num(x)} {num(y)}" for x, y in points) + ("Z" if close else "")

def body(half=412, r=185.4, k=1.27):
    """The macOS rounded square with continuous corners (superellipse quadrants)."""
    e = r*k; n = math.log(2)/-math.log(1 - .2929*r/e); lo, hi = C-half, C+half
    arc = [(e*(1-abs(math.cos(a))**(2/n)), e*(1-abs(math.sin(a))**(2/n))) for a in (i*math.pi/80 for i in range(41))]
    return path([(lo+x, lo+y) for x, y in arc] + [(hi-x, lo+y) for x, y in reversed(arc)]
                + [(hi-x, hi-y) for x, y in arc] + [(lo+x, hi-y) for x, y in reversed(arc)], True)

def ring(size=""):
    """Return (gradient, artwork) for the ring: one ellipse, turned a little for every trail."""
    a, b, n = RING; w = 0
    if size:
        n, w = SMALL[size]; a -= w/2-4; b += w/2-4
        if size == "16": b = max(b, 150)
    closed = size == "16"                                # too few pixels there for loose ends
    s = a/330
    grad = (f'<linearGradient id="trail" gradientUnits="userSpaceOnUse" x1="{num(C-300*s)}" y1="{num(C-190*s)}" x2="{num(C+290*s)}" y2="{num(C+200*s)}">'
            + "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in TRAIL) + "</linearGradient>")
    trails = []
    for i in range(n):
        t = math.radians(i*180/n + 12)
        q = lambda u: (C+a*math.cos(u)*math.cos(t)-b*math.sin(u)*math.sin(t), C+a*math.cos(u)*math.sin(t)+b*math.sin(u)*math.cos(t))
        # every trail starts and stops at its own moment, so the opening has loose ends
        g0, g1 = (-72-(i*7 % 5)*3, -58+(i*3 % 5)*3) if size else (-78-(i*7 % 11)*2.4, -52+(i*5 % 13)*2.2)
        angle = lambda u: math.degrees(math.atan2(q(u)[1]-C, q(u)[0]-C))
        keep = [j for j in range(360) if closed or not g0 < angle(math.radians(j)) < g1]
        k = next((x for x in range(1, len(keep)) if keep[x] != keep[x-1]+1), 0)
        trails.append(path([q(math.radians(j)) for j in keep[k:]+keep[:k]], closed))
    everything = "".join(trails); pen = 'fill="none" stroke="url(#trail)" stroke-linecap="round"'
    if size:
        art = f'<path d="{everything}" {pen} stroke-width="{w}" opacity=".45" filter="url(#b20)" {SCREEN}/>'
        art += "".join(f'<path d="{p}" {pen} stroke-width="{w}" opacity=".82" {SCREEN}/>' for p in trails)
    else:
        art = (f'<path d="{everything}" {pen} stroke-width="10" opacity=".4" filter="url(#b20)" {SCREEN}/>'
               f'<path d="{everything}" {pen} stroke-width="6" opacity=".4" filter="url(#b5)" {SCREEN}/>')
        art += "".join(f'<path d="{p}" {pen} stroke-width="{3 if i%3 else 5.5}" opacity="{.62 if i%3 else 1}" {SCREEN}/>' for i, p in enumerate(trails))
    return grad, art

def svg(size="", kind="tile"):
    grad, art = ring(size); b = body()
    blur = lambda i, d: f'<filter id="{i}" filterUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"><feGaussianBlur stdDeviation="{d}"/></filter>'
    defs = grad + blur("b5", 5) + blur("b20", 20)
    defs += f'<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{BG_TOP}"/><stop offset="1" stop-color="{BG_BOTTOM}"/></linearGradient>'
    if kind == "tile":
        defs += (f'<clipPath id="body"><path d="{b}"/></clipPath>' + blur("b12", 12) +
                 '<linearGradient id="rim" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".42"/>'
                 '<stop offset=".3" stop-color="#fff" stop-opacity=".13"/><stop offset="1" stop-color="#fff" stop-opacity=".1"/></linearGradient>')
        inner = (f'<path d="{b}" transform="translate(0 12)" opacity=".38" filter="url(#b12)"/>'
                 f'<g clip-path="url(#body)" style="isolation:isolate"><path d="{b}" fill="url(#bg)"/>{art}'
                 f'<path d="{b}" fill="none" stroke="url(#rim)" stroke-width="5"/></g>')
    else:
        big = f'<g transform="translate({C} {C}) scale({FULL:.5f}) translate(-{C} -{C})">{art}</g>'
        back = '<rect width="1024" height="1024" fill="url(#bg)"/>' if kind == "fullbleed" else ""
        inner = f'<g style="isolation:isolate">{back}{big}</g>'
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024" color-interpolation-filters="sRGB">'
            f'<defs>{defs}</defs>{inner}</svg>')

def render(source, target, profile):
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-first-run", f"--user-data-dir={profile}", "--hide-scrollbars",
                    "--force-device-scale-factor=1", "--default-background-color=00000000", "--window-size=1024,1024",
                    f"--screenshot={target}", "file://"+source], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def main():
    from PIL import Image
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    out = os.path.abspath(ap.parse_args().out)
    def save(im, *parts):
        target = os.path.join(out, *parts); os.makedirs(os.path.dirname(target), exist_ok=True); im.save(target); print(target)
    with tempfile.TemporaryDirectory() as tmp:
        def picture(text):
            source, shot = os.path.join(tmp, "icon.svg"), os.path.join(tmp, "shot.png")
            with open(source, "w") as fh: fh.write(text)
            render(source, shot, os.path.join(tmp, "profile")); return Image.open(shot).convert("RGBA")
        save(picture(svg(kind="fullbleed")).convert("RGB"), "docs", "icon", "AppIcon-source-1024.png")
        save(picture(svg(kind="ring")), "LightTable", "LightTable.icon", "Assets", "light-table.png")
        for size, points in (("16", [16]), ("32", [32]), ("", [128, 256, 512])):
            tile = picture(svg(size))
            for z in points:
                for k in (1, 2):
                    save(tile.resize((z*k, z*k), Image.LANCZOS), "LightTable", "Assets.xcassets", "AppIcon.appiconset", f"icon_{z}x{z}{'@2x' if k == 2 else ''}.png")

if __name__ == "__main__":
    main()
