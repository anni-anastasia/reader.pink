#!/bin/zsh
# Runs the in-app voice test on a connected, unlocked iPhone and copies the report and recordings to the Mac.
# Usage: scripts/device_voicetest.sh <device udid> <output folder> [de|en] [all]
# The app must be installed. The first run asks for speech recognition on the phone.
set -euo pipefail
device=$1 out=$2 language=${3:-de}
all=NO; [[ "${4:-}" == all ]] && all=YES
files="Library/Application Support/reader.pink/voicetest"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
mkdir -p "$out"

fetch() {
  xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
    --domain-identifier pink.reader.app --source "$1" --destination "$2" >/dev/null 2>&1
}
xcrun devicectl device process launch --terminate-existing --device "$device" pink.reader.app \
  -- -voicetest "$language" -voicetest-all "$all" | tail -1
for _ in {1..120}; do
  sleep 5
  fetch "$files/report.json" "$out/report.json" || continue
  if python3 -I - "$out/report.json" "$started" <<'P'
import json, sys
r = json.load(open(sys.argv[1]))
if r["date"] < sys.argv[2] or r["state"] == "running":
    print("  testing", r.get("current"), file=sys.stderr); sys.exit(1)
if r["state"] == "cancelled": print("CANCELLED: the app has to stay open")
print(f'{r["device"]}, iOS {r["system"]}, {r["language"]}, transcribed: {r["isTranscribed"]}')
for v in r["voices"]:
    s = v["samples"]; time = sum(x["renderTime"] for x in s) or 1
    c = [x for x in s if "errors" in x]; words = sum(x["wordCount"] for x in c)
    errors = f'{100 * sum(x["errors"] for x in c) / words:.1f}%' if words else "-"
    print(f'{v["name"]:22} {sum(x["duration"] for x in s) / time:5.1f}x  errors {errors:>6}  start {v["startTime"]:.1f}s  '
          f'{v["peakMemory"]:.0f} MB  heat {v["thermalState"]}  {v.get("error", "")}')
    for x in s:
        for d in x["differences"]: print(f'    {x["id"]}: {d["expected"] or "-"} -> {d["heard"] or "-"}')
        if x["issues"]: print(f'    {x["id"]}: {x["issues"]}')
        if "errors" not in x and r["isTranscribed"]: print(f'    {x["id"]}: nothing understood')
P
  then fetch "$files" "$out/files" || true; exit 0; fi
done
echo "No finished report after 10 minutes. Is the phone unlocked and permission given?"; exit 1
