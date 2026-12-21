#!/usr/bin/env bash
# Boot an iPhone Duo simulator (if this Xcode has one), install the app, screenshot it.
# Usage: sim_screenshot.sh <path/to/App.app> <bundle-id> <out-dir>
set -euo pipefail

app_path="$1"; bundle_id="$2"; out_dir="$3"
mkdir -p "$out_dir"

devtype=$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
types = json.load(sys.stdin)["devicetypes"]
print(next((t["identifier"] for t in types if "duo" in t["name"].lower()), ""))')
if [[ -z "$devtype" ]]; then
  echo "::notice::No iPhone Duo simulator in this Xcode; skipping screenshots"
  exit 0
fi

# Pick the newest available runtime that actually supports this device type.
runtime=$(xcrun simctl list runtimes -j | DEVTYPE="$devtype" python3 -c '
import json, os, sys
dt = os.environ["DEVTYPE"]
rts = [r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable")]
for r in rts:
    ok = any(t.get("identifier") == dt for t in r.get("supportedDeviceTypes", []))
    print("  runtime", r["identifier"], "supports duo:", ok, file=sys.stderr)
ok = [r for r in rts if any(t.get("identifier") == dt for t in r.get("supportedDeviceTypes", []))]
print(ok[-1]["identifier"] if ok else "")')
[[ -n "$runtime" ]] || { echo "::warning::No installed runtime supports the iPhone Duo simulator"; exit 0; }

echo "Device type: $devtype  Runtime: $runtime"
udid=$(xcrun simctl create "DuoCI" "$devtype" "$runtime")
trap 'xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true; xcrun simctl delete "$udid" >/dev/null 2>&1 || true' EXIT

xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app_path"
xcrun simctl launch "$udid" "$bundle_id"
sleep 8
# The Duo simulator has two displays (inner + outer); simctl lists them when asked to choose.
displays=$(xcrun simctl io "$udid" screenshot "$out_dir/probe.png" 2>&1 \
  | sed -nE 's/.*--display=([0-9]+) +(.*)$/\1 \2/p' || true)
rm -f "$out_dir/probe.png"
# shoot <prefix>: one screenshot per display (or one when simctl lists none).
shoot() {
  local prefix="$1"
  if [[ -z "$displays" ]]; then
    xcrun simctl io "$udid" screenshot "$out_dir/${prefix}.png" && echo "Saved $out_dir/${prefix}.png"
    return 0
  fi
  while read -r id desc; do
    name=$(tr -c 'A-Za-z0-9\n' '_' <<< "$desc")
    xcrun simctl io "$udid" screenshot --display="$id" "$out_dir/${prefix}-display${id}-${name}.png" \
      && echo "Saved display $id ($desc)"
  done <<< "$displays"
}
shoot duo

# AUDIT probe: is there a way to unfold the simulator (inner display)?
echo "::group::simctl probe"
xcrun simctl help 2>&1 | head -120 || true
xcrun simctl io "$udid" enumerate 2>&1 | head -120 || true
xcrun simctl ui "$udid" 2>&1 | head -40 || true
xcrun simctl help ui 2>&1 | head -60 || true
xcrun simctl help io 2>&1 | head -80 || true
xcrun simctl list devicetypes -j | python3 -c '
import json, sys
for t in json.load(sys.stdin)["devicetypes"]:
    if "duo" in t["name"].lower(): print(json.dumps(t, indent=1))' || true
dtpath=$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
print(next((t.get("bundlePath", "") for t in json.load(sys.stdin)["devicetypes"] if "duo" in t["name"].lower()), ""))')
if [[ -n "$dtpath" ]]; then
  find "$dtpath" -maxdepth 4 | head -60
  for f in "$dtpath"/Contents/Resources/*.plist; do echo "== $f"; plutil -p "$f" | head -150; done
fi
echo "::endgroup::"

# Optional fixed scenes: apps/<App>/sim_scenes.txt, one per line: <name> <seconds to wait> <launch arguments...>
scenes="${APP_DIR:-}/sim_scenes.txt"
if [[ -f "$scenes" ]]; then
  while read -r scene wait args; do
    [[ -z "$scene" || "$scene" == \#* ]] && continue
    # AUDIT: "@appearance dark|light" switches the simulator's appearance for the scenes that follow.
    if [[ "$scene" == "@appearance" ]]; then xcrun simctl ui "$udid" appearance "$wait" || true; sleep 3; continue; fi
    xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    xcrun simctl launch "$udid" "$bundle_id" $args >/dev/null
    sleep "$wait"
    shoot "scene-${scene}"
    # Small JPEG copies in the log ("SHOT <file> <base64 line>"), for readers who can fetch logs but not artifacts.
    for f in "$out_dir"/scene-"${scene}"*.png; do
      [[ -f "$f" ]] || continue
      small="$out_dir/small-$(basename "${f%.png}").jpg"
      if sips -Z 1100 -s format jpeg -s formatOptions 62 "$f" --out "$small" >/dev/null 2>&1; then
        base64 -i "$small" | fold -w 120 | sed "s|^|SHOT $(basename "$small") |"
      fi
    done
  done < "$scenes"
fi
