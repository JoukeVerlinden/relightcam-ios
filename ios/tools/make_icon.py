# relightCam app icon: the light dome from above, as in its assembly booklet, with one LED on.
# Large icons show the whole dome; small ones (40 pt and below: Spotlight, Settings, notifications) only its top
# with thicker lines, so they stay legible. Every size is drawn at its own pixel size, in three appearances:
# default, dark and tinted (both on a transparent background, as iOS expects). Writes the PNGs and Contents.json:
#   pip install pillow && python3 tools/make_icon.py        (run from the ios folder)
import json
import re
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path("RelightCam/Assets.xcassets/AppIcon.appiconset")
SCALE = 8  # drawn larger, then scaled down

# joints and arms come from the app's own drawing of the dome
source = Path("RelightCam/Core/DomePlan.swift").read_text()
def numbers(start, end):
    return [float(v) for v in re.findall(r"-?\d+(?:\.\d+)?", source.split(start)[1].split(end)[0])]
joint_list = numbers("static let joints: [Point] = points([", "])")
joints = list(zip(joint_list[::2], joint_list[1::2]))
arm_list = [int(v) for v in numbers("let n: [Int] = [", "]")]
arms = list(zip(arm_list[::2], arm_list[1::2]))
kinds = re.search(r'kinds: \[Character\] = Array\("([AB]+)"\)', source).group(1)
assert (len(joints), len(arms), len(kinds)) == (25, 60, 60)

LOOKS = {  # background, long arms, short arms, LED, ring around the LED
    "": ((36, 92, 180), (255, 255, 255), (169, 195, 236), (255, 255, 255), (36, 92, 180)),
    "-dark": (None, (157, 189, 242), (84, 116, 176), (255, 255, 255), (0, 0, 0, 0)),
    "-tinted": (None, (205, 205, 205), (120, 120, 120), (255, 255, 255), (0, 0, 0, 0)),
}


def draw(px, small, look):
    back, long, short, led, ring = LOOKS[look]
    s = px * SCALE if px < 600 else px * 3
    image = Image.new("RGBA", (s, s), (back + (255,)) if back else (0, 0, 0, 0))
    pen = ImageDraw.Draw(image)
    # the top of the dome: the arms of LED 1 to 30, which end on the second ring of joints
    count, size, width, radius = (30, 0.60, 0.036, 0.105) if small else (60, 0.345, 0.0175, 0.078)
    at = lambda p: (s * (0.5 + p[0] * size), s * (0.5 - p[1] * size))
    def disc(p, r, fill):
        pen.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=fill)
    for kind, colour in (("B", short), ("A", long)):
        for (a, b), k in list(zip(arms, kinds))[:count]:
            if k == kind:
                p, q, w = at(joints[a]), at(joints[b]), s * width
                pen.line([p, q], fill=colour, width=round(w))
                disc(p, w / 2, colour)
                disc(q, w / 2, colour)
    a, b = arms[0]
    lit = at(((joints[a][0] + joints[b][0]) / 2, (joints[a][1] + joints[b][1]) / 2))
    disc(lit, s * (radius + (0.03 if small else 0.022)), ring)
    disc(lit, s * radius, led)
    image = image.resize((px, px), Image.LANCZOS)
    return image.convert("RGB") if back else image  # the default icon must not have an alpha channel


SIZES = [(20, (2, 3)), (29, (2, 3)), (38, (2, 3)), (40, (2, 3)), (60, (2, 3)), (64, (2, 3)), (68, (2,)), (76, (2,)), (83.5, (2,)), (1024, (1,))]
entries = []
for pt, scales in SIZES:
    for scale in scales:
        for look in LOOKS:
            name = f"icon-1024{look}.png" if pt == 1024 else f"icon-{pt:g}@{scale}x{look}.png"
            draw(round(pt * scale), pt <= 40, look).save(OUT / name, optimize=True)
            entry = {"filename": name, "idiom": "universal", "platform": "ios", "size": f"{pt:g}x{pt:g}"}
            if pt != 1024:
                entry["scale"] = f"{scale}x"
            if look:
                entry["appearances"] = [{"appearance": "luminosity", "value": look[1:]}]
            entries.append(entry)
(OUT / "Contents.json").write_text(json.dumps({"images": entries, "info": {"author": "xcode", "version": 1}}, indent=2, sort_keys=True) + "\n")
print(f"wrote {len(entries)} icons")
