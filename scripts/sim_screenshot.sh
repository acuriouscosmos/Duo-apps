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

runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"]
       if r.get("isAvailable") and r["identifier"].split(".")[-1].startswith("iOS")]
print(rts[-1]["identifier"] if rts else "")')
[[ -n "$runtime" ]] || { echo "::warning::No iOS simulator runtime"; exit 0; }

echo "Device type: $devtype  Runtime: $runtime"
udid=$(xcrun simctl create "DuoCI" "$devtype" "$runtime")
trap 'xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true; xcrun simctl delete "$udid" >/dev/null 2>&1 || true' EXIT

xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app_path"
xcrun simctl launch "$udid" "$bundle_id"
sleep 8
xcrun simctl io "$udid" screenshot "$out_dir/duo-launch.png"
echo "Saved $out_dir/duo-launch.png"
