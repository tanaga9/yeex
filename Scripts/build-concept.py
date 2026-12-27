#!/usr/bin/env python3
"""Build the README artwork from docs/concept using Python 3, librsvg and ImageMagick."""

import argparse
import base64
import html
import json
import math
from pathlib import Path
import random
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

DOCS = Path(__file__).resolve().parents[1] / "docs"
ART = DOCS / "concept"

# All eight strokes of the cord share this route, from plug to viewer.
CORD = (
    "M540 976 V994 C540 1046 507 1057 507 1083 C507 1126 575 1123 631 1086 "
    "C680 1054 721 1006 785 1006 C864 1006 860 1083 783 1098 "
    "C717 1111 681 1113 681 1156 V1169"
)


def label(glyphs, name, text, x, y, size, angle, ink="#383735", weight=2.2):
    """Set a centered caption with repeatable variations in each letter."""
    rng = random.Random(name)
    letters = [glyphs[c] for c in text]
    length = sum(width + 4 for width, _ in letters) - 4
    strokes = [
        f'<g id="{name}" aria-label="{html.escape(text)}" transform="translate({x} {y}) '
        f'rotate({angle}) scale({size / 20}) translate({-length / 2} -10)" fill="none" '
        f'stroke="{ink}" stroke-width="{weight}" stroke-linecap="round" stroke-linejoin="round">'
    ]
    offset = 0
    for width, path in letters:
        if path:
            strokes.append(
                f'<path transform="translate({offset} {rng.uniform(-.65, .65):.2f}) '
                f'rotate({rng.uniform(-3, 3):.1f} {width / 2} 10) '
                f'skewX({rng.uniform(-7, -2):.1f}) scale(1 {rng.uniform(.96, 1.04):.2f})" '
                f'd="{path}"/>'
            )
        offset += width + 4
    return "\n".join(strokes + ["</g>"])


def connector(pitch, scale):
    """Any two holes must accept the two pins. Use one pitch for both parts."""
    x, y = 540, 529
    radius = pitch / math.sqrt(3)
    left, right = x - pitch / 2, x + pitch / 2
    low = y + radius / 2
    high = y - radius
    # Map the three label columns into the scaled socket's local coordinates.
    top = y + (526 - 635) / scale
    ports = [
        ("date", left, low, f"M{x - 360 / scale} {top} V{low - 32}q0 32 32 32 H{left}"),
        ("filename", x, high, f"M{x} {top} V{high}"),
        ("random", right, low, f"M{x + 360 / scale} {top} V{low - 32}q0 32 -32 32 H{right}"),
    ]
    holes = []
    for key, cx, cy, route in ports:
        holes.append(f"""<g id="order-line-{key}">
<path d="{route}" stroke="#d2cfcb" stroke-width="5" stroke-linecap="round" stroke-linejoin="round" fill="none"/>
</g>
<g id="hole-{key}">
 <circle cx="{cx}" cy="{cy}" r="12.6" fill="url(#inside)"/>
 <circle cx="{cx}" cy="{cy}" r="10.3" fill="url(#bore)" stroke="#67635e" stroke-width="1.1"/>
 </g>""")
    pins = []
    for axis, cx in [("vertical", left), ("horizontal", right)]:
        pins.append(f"""<g id="pin-{axis}">
 <rect x="{cx - 8.5}" y="622" width="17" height="52" rx="8.5" fill="url(#prong)" stroke="#817f7a" stroke-width=".75"/>
 <path d="M{cx - 7} 630q3 -10 13 -4" fill="none" stroke="#fcfcfc" opacity=".62" stroke-width="1.6"/>
 <rect x="{cx - 10}" y="657" width="20" height="7" rx="2.4" fill="url(#rim)"/></g>""")
    return "\n".join(holes), "\n".join(pins)


def coconut():
    """Use the app icon's fruit and straw with a transparent background."""
    icon = DOCS.parent / "Resources" / "YeeXIcon.svg"
    svg = ET.parse(icon).getroot()
    ns = "{http://www.w3.org/2000/svg}"
    ET.register_namespace("", ns[1:-1])
    # The outer rectangles and ground shadow belong to the dark app tile.
    groups = svg.findall(ns + "g")
    if len(groups) != 2:
        raise ValueError(f"Expected fruit and straw groups in {icon.name}")
    defs = svg.find(ns + "defs")
    defs.remove(defs.find("./*[@id='background']"))
    # Names such as 'rim' are also used by the plug in the diagram.
    parts = [defs, *groups]
    for part in parts:
        for node in part.iter():
            if "id" in node.attrib:
                node.set("id", "fruit-" + node.get("id"))
            for key, value in node.items():
                if value.startswith("url(#"):
                    node.set(key, value.replace("url(#", "url(#fruit-"))
    return "".join(ET.tostring(part, encoding="unicode") for part in parts).strip()


def assemble():
    glyphs = json.loads((ART / "glyphs.json").read_text(encoding="utf-8"))
    layout = (ART / "layout.svg.in").read_text(encoding="utf-8").rstrip()
    # Import the arrow group in its native coordinates, without the preview viewport.
    arrows = (ART / "shuffle.svg").read_text(encoding="utf-8")
    group = arrows[arrows.index(">", arrows.index("<svg")) + 1:arrows.rindex("</svg>")]
    scale = 1.26
    holes, pins = connector(pitch=54, scale=scale)
    return layout.format(
        models=base64.b64encode((ART / "models.png").read_bytes()).decode("ascii"),
        shuffle=group.strip(),
        coconut=coconut(),
        scale=scale, holes=holes, pins=pins, cord=CORD,
        source=label(glyphs, "source", "One folder", 284, 87, 34, -3),
        count=label(glyphs, "count", "10,000 images", 810, 77, 30, 2),
        aside=label(glyphs, "aside", "...and counting", 815, 122, 21, 2, "#646362", 2),
        order_0=label(glyphs, "order-0", "Date modified", 180, 484, 30, -1.5),
        order_1=label(glyphs, "order-1", "Filename", 540, 484, 30, .4),
        order_2=label(glyphs, "order-2", "Random", 900, 484, 30, 1.4),
        v_label=label(glyphs, "v-label", "Vertical", 331, 912, 32, -2),
        h_label=label(glyphs, "h-label", "Horizontal", 782, 912, 32, 2),
        swap=label(glyphs, "swap", "Any two orders", 540, 770, 28, -2, "#454341"),
        name=label(glyphs, "name", "YeeX", 540, 766, 25, -1),
        keys=label(glyphs, "keys", "Arrow keys", 160, 1007, 27, -2),
        scroll=label(glyphs, "scroll", "Scroll", 918, 1007, 27, 2),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare both files without writing them")
    args = parser.parse_args()
    for tool in ("rsvg-convert", "magick"):
        if not shutil.which(tool):
            parser.error(f"Missing {tool}. On macOS run: brew install librsvg imagemagick")

    # Render both outputs successfully before replacing either tracked file.
    with tempfile.TemporaryDirectory(dir=DOCS) as tmp:
        svg = Path(tmp) / "yeex-concept.svg"
        png = svg.with_suffix(".png")
        webp = svg.with_suffix(".webp")
        svg.write_text(assemble(), encoding="utf-8")
        subprocess.run(["rsvg-convert", svg, "-o", png], check=True)
        subprocess.run([
            "magick", png, "-resize", "1728x", "-quality", "93",
            "-define", "webp:method=6", webp,
        ], check=True)

        changed = []
        for output in (svg, webp):
            target = DOCS / output.name
            if target.exists() and target.read_bytes() == output.read_bytes():
                continue
            changed.append(output.name)
            if not args.check:
                output.replace(target)
        if changed and args.check:
            raise SystemExit("Missing or out of date: " + ", ".join(changed))
        print("Built " + ", ".join(changed) if changed else "SVG and WebP are up to date.")


if __name__ == "__main__":
    main()
