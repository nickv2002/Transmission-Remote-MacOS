#!/usr/bin/env bash
# Seed the disposable Docker fixture (port 19091, never 9091) with official,
# freely redistributable Linux distro torrents, for README/docs screenshots.
# Usage: scripts/screenshots/seed.sh   (needs internet; run `make fixture-up` first)
set -euo pipefail
URL=http://localhost:19091/transmission/rpc
AUTH=fixture:fixture-pass
SID=$(curl -s -u "$AUTH" -D- -o /dev/null "$URL" | awk -F': ' 'tolower($1)=="x-transmission-session-id"{print $2}' | tr -d '\r')
rpc() { curl -s -u "$AUTH" -H "X-Transmission-Session-Id: $SID" -d "$1" "$URL"; }

# Cap the speed so the ISOs only partly download and the list shows varied progress.
rpc '{"method":"session-set","arguments":{"speed-limit-down":3000,"speed-limit-down-enabled":true,"speed-limit-up":200,"speed-limit-up-enabled":true,"download-queue-size":6}}' >/dev/null

add() { # url label
  local id
  id=$(rpc "{\"method\":\"torrent-add\",\"arguments\":{\"filename\":\"$1\",\"labels\":[\"$2\"]}}" | sed -n 's/.*"\(id\|duplicate\)":\([0-9]*\).*/\2/p' | head -1)
  echo "added $1 -> $id"
}
D=https://cdimage.debian.org/debian-cd
add $D/current/amd64/bt-cd/debian-13.8.0-amd64-netinst.iso.torrent server
add $D/current-live/amd64/bt-hybrid/debian-live-13.8.0-amd64-gnome.iso.torrent desktop
add $D/current-live/amd64/bt-hybrid/debian-live-13.8.0-amd64-cinnamon.iso.torrent desktop
add https://releases.ubuntu.com/24.04/ubuntu-24.04.4-desktop-amd64.iso.torrent desktop
add https://releases.ubuntu.com/24.04/ubuntu-24.04.4-live-server-amd64.iso.torrent server
add https://archlinux.org/releng/releases/2026.12.01/torrent/ desktop
add https://cdimage.kali.org/current/kali-linux-2026.3-installer-netinst-amd64.iso.torrent security
add https://cdimage.kali.org/current/kali-linux-2026.3-installer-amd64.iso.torrent security
add $D/current/amd64/bt-cd/debian-edu-13.8.0-amd64-netinst.iso.torrent education
rpc '{"method":"torrent-start","arguments":{}}' >/dev/null
# A couple stopped, so the list shows more than one state.
for n in debian-edu debian-live-13.8.0-amd64-cinnamon; do
  id=$(rpc '{"method":"torrent-get","arguments":{"fields":["id","name"]}}' | python3 -c "import json,sys;print(next(t['id'] for t in json.load(sys.stdin)['arguments']['torrents'] if '$n' in t['name']))")
  rpc "{\"method\":\"torrent-stop\",\"arguments\":{\"ids\":[$id]}}" >/dev/null
done
echo "Seeded. Let it run a minute, then capture."
