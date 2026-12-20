#!/usr/bin/env bash
# Capture README/docs screenshots of the Debug app against the seeded fixture.
# Needs: `make fixture-up`, scripts/screenshots/seed.sh, a built Debug app, and
# Screen Recording permission for the calling process. No Accessibility needed:
# detail tabs and the Labels section come from launch arguments, the selection
# from the AppleScript dictionary.
# Usage: scripts/screenshots/capture.sh [outdir]   (default docs/assets/shots)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$ROOT/docs/assets/shots}"; mkdir -p "$OUT"
WORK=$(mktemp -d /tmp/shots.XXXX)   # never under ~/Documents: it triggers a folder prompt
APP=$(ls -dt ~/Library/Developer/Xcode/DerivedData/TransmissionRemote-*/Build/Products/Debug/"Transmission Remote.app" | head -1)
BIN="$APP/Contents/MacOS/Transmission Remote"
swiftc -O "$ROOT/scripts/screenshots/windowid.swift" -o "$WORK/windowid"
swiftc -O "$ROOT/scripts/screenshots/pixelate-peers.swift" -o "$WORK/pixelate-peers"
python3 - "$ROOT" "$WORK" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]+'/scripts/fixture/preferences.json'))
p['servers'][0]['name']='Linux ISOs'; p['currentServer']='Linux ISOs'
p['refreshSeconds']=2
json.dump(p,open(sys.argv[2]+'/preferences.json','w'),indent=2)
PY

shot() { # name style tab select settingsPane
  local name=$1 style=$2 tab=$3 sel=$4 pane=${5:-}
  pkill -f "Debug/Transmission Remote.app" 2>/dev/null || true; sleep 1
  local args=(-PreferencesPath "$WORK/preferences.json" -DetailTabIdentifier "$tab" -ApplePersistenceIgnoreState YES
    "-NSWindow Frame MainWindow" "72 55 1030 760 0 0 1440 869"  # fixed layout, whatever the last run saved
    "-NSSplitView Subview Frames DetailSplit" "(\"0.000000, 0.000000, 829.000000, 250.000000, NO, NO\", \"-7.000000, 245.000000, 843.000000, 485.000000, NO, NO\")")
  # Labels are only fetched while something shows them (the Info tab); elsewhere keep the section collapsed.
  [ "$tab" = info ] && args+=(-SidebarLabelsExpanded YES)
  [ -n "$pane" ] && args+=(-OpenSettings "$pane")
  "$BIN" "${args[@]}" >"$WORK/app.log" 2>&1 &
  local pid=$!
  sleep 6
  swift -e "import AppKit; NSRunningApplication(processIdentifier: $pid)?.activate()" 2>/dev/null
  if [ -n "$sel" ]; then
    # Target by bundle path, not id: another copy (the installed app) may be running.
    osascript -e "tell application \"$APP\" to set selection to {first item of (torrents whose name contains \"$sel\")}" >/dev/null
  fi
  sleep 4
  local id; id=$("$WORK/windowid" "$pid" ${pane:+Settings} || "$WORK/windowid" "$pid")
  local suffix=""; [ "$style" = dark ] && suffix="-dark"
  screencapture -x -o -l "$id" "$OUT/$name$suffix.png"
  # Peers show real swarm IP addresses: downscale to the published 1600px width, then pixelate them.
  if [ "$name" = peers ]; then sips -Z 1600 "$OUT/$name$suffix.png" >/dev/null; "$WORK/pixelate-peers" "$OUT/$name$suffix.png"; fi
  echo "captured $name$suffix"
}

# The app ignores launch-time appearance arguments, so the dark pass flips macOS itself to Dark Mode
# (needs Automation permission for System Events) and always restores the previous setting.
set_dark() { osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1" >/dev/null; }
WAS_DARK=$(osascript -e 'tell application "System Events" to tell appearance preferences to get dark mode')
trap 'set_dark "$WAS_DARK"' EXIT
for style in ${STYLES:-light dark}; do
  if [ "$style" = dark ]; then set_dark true; else set_dark false; fi
  shot main        $style info       "kali-linux-2026.3-installer-amd64"
  shot info        $style info       "kali-linux-2026.3-installer-amd64"
  shot files       $style files      "kali-linux-2026.3-installer-amd64"
  shot trackers    $style trackers   "kali-linux-2026.3-installer-amd64"
  shot peers       $style peers      "kali-linux-2026.3-installer-amd64"
  shot properties  $style properties "kali-linux-2026.3-installer-amd64"
  shot settings-general $style info "" general
  shot settings-speed   $style info "" speed
done
pkill -f "Debug/Transmission Remote.app" 2>/dev/null || true
