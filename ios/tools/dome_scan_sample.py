# A scan with the dome of 60 LEDs for the screenshots of the iOS check, made from the photos of "Cloth scan":
#   python3 tools/dome_scan_sample.py <folder with the projects of pallet_rti_test>     (run from the ios folder)
import json
import shutil
import sys
from pathlib import Path

root = Path(sys.argv[1])
source, target = root / "Cloth scan", root / "Dome scan"
lines = Path("RelightCam/Capture/DomeDefault.lp.txt").read_text().split("\n")
lights = [[float(v) for v in l.split()[-3:]] for l in lines if len(l.split()) >= 4 and not l.startswith("#")]
meta = json.loads((source / "project.json").read_text())
photos = meta["frames"]
(target / "frames").mkdir(parents=True, exist_ok=True)
names = [f"frame_{i:03d}.jpg" for i in range(len(lights))]
for i, name in enumerate(names):
    shutil.copy(source / "frames" / photos[i % len(photos)], target / "frames" / name)
meta.update(name="Dome scan", frames=names, excluded=[7], leds={n: i for i, n in enumerate(names)},
            lightsFrom="UAntwerpen textile dome, 60 LEDs", highlights=[{"x": 0, "y": 0, "valid": True, "dir": d} for d in lights])
for key in ("rti", "pallet", "cloth"):
    meta.pop(key, None)
(target / "project.json").write_text(json.dumps(meta))
print(f"{len(lights)} photos")
