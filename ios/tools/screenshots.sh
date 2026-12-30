#!/bin/bash
# Photographs every screen of the app in an iPhone 17 simulator (used by the iOS check; run from the ios folder):
#   tools/screenshots.sh <derived data> <projects of pallet_rti_test> <out>
set -e
app=$(find "$1/Build/Products" -name "*.app" -maxdepth 2 | head -1)
projects=$2 out=$3
id=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$app/Info.plist")
mkdir -p "$out"
PHONE=$(xcrun simctl list devices available -j | python3 -c "import json,sys; print(next(d['udid'] for v in json.load(sys.stdin)['devices'].values() for d in v if d['name']=='iPhone 17'))")
xcrun simctl boot "$PHONE" || true # after the build: a first start next to it makes the build three times as slow
xcrun simctl bootstatus "$PHONE" | tail -1
xcrun simctl install "$PHONE" "$app"
xcrun simctl privacy "$PHONE" grant camera "$id" || true
docs="$(xcrun simctl get_app_container "$PHONE" "$id" data)/Documents"
mkdir -p "$docs"

# Is there anything below the status bar yet? A slow Mac shows the previous screen first, then the white launch
# screen for a while.
drawn() {
  xcrun simctl io "$PHONE" screenshot --type=bmp /tmp/now.bmp > /dev/null 2>&1 && python3 - <<'P'
import struct, sys
d = open("/tmp/now.bmp", "rb").read()
start, height, depth = struct.unpack_from("<I", d, 10)[0], struct.unpack_from("<i", d, 22)[0], struct.unpack_from("<H", d, 28)[0] // 8
px = d[start:]
cut = len(px) // 10
px = px[:-cut] if height > 0 else px[cut:]
sys.exit(0 if len({px[i:i + 3] for i in range(0, len(px) - depth, depth * 53)}) > 40 else 1)
P
}

# shot <name> <seconds to wait once the screen is drawn> <launch arguments>
shot() {
  local begin=$SECONDS state=blank
  xcrun simctl launch --terminate-running-process "$PHONE" "$id" "${@:3}" > /dev/null
  sleep 3
  for _ in $(seq 20); do
    if drawn; then
      sleep "$2"
      if drawn; then state=drawn; break; fi
    fi
    sleep 1
  done
  xcrun simctl io "$PHONE" screenshot --type=jpeg "$out/$1.jpg" 2> /dev/null
  echo "$1: $state, $((SECONDS - begin)) s"
}

shot 01-start 8
python3 tools/dome_scan_sample.py "$projects"
cp -R "$projects" "$docs/"
shot 02-scans 4
shot 03-scan 2 -open-project "Dome scan"
shot 04-view 2 -open-project "Cloth scan" -scroll-view
shot 05-photos 3 -open-project "Dome scan" -open-photos
shot 06-pallet 8 -open-project "Pallet scan" -open-pallet
shot 07-sphere 45 -open-project "Cloth scan" -open-sphere
shot 08-capture 4 -open-project "Dome scan" -open-capture
shot 09-settings 4 -open-project "Dome scan" -open-capture -open-settings
shot 09b-timer 4 -open-project "Dome scan" -open-capture -show-countdown
shot 10-viewer 5 -open-project "Pallet scan" -open-viewer
shot 11-cloth 8 -open-project "Cloth scan" -open-cloth
shot 12-cutout 6 -open-project "Cloth scan" -open-cloth -cloth-open-mask
shot 13-settings 6 -open-project "Cloth scan" -open-cloth -cloth-open-settings
shot 14-help 6 -open-help
shot 15-credits 8 -open-help -open-credits
shot 17-join 5 -open-project "Cloth scan" -open-join
shot 16-manual 4 -open-project "Dome scan" -open-capture -open-settings -manual

# a crash leaves a report on the Mac
for r in ~/Library/Logs/DiagnosticReports/*elight*; do
  if [ -e "$r" ]; then echo "crash: $r"; head -c 6000 "$r"; exit 1; fi
done
