#!/bin/bash
# Notarizes and staples the exported .app, then zips the stapled app into
# dist/Transmission.Remote-<version>.zip — the artifact uploaded to GitHub.
# (Dot separator matches what GitHub names the asset after upload.)
#
# Credentials: the keychain profile transgui-notary (NOTARY_PROFILE overrides) if
# it exists; else the API key in NOTARY_KEY_DIR (release.sh fetches it up front),
# else scripts/notary_key.sh fetches it into a temp dir that's deleted on exit.
#
# Usage: scripts/notarize.sh <version>
set -euo pipefail

version="${1:?usage: notarize.sh <version>}"
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

app_path="build/export/Transmission Remote.app"
submit_zip="build/notarize-submission.zip"
dist_dir="dist"
dist_zip="$dist_dir/Transmission.Remote-${version}.zip"

if [[ ! -d "$app_path" ]]; then
  echo "error: $app_path not found — run scripts/build_release.sh first" >&2
  exit 1
fi

# Preferred: a keychain profile (xcrun notarytool store-credentials transgui-notary ...).
profile="${NOTARY_PROFILE:-transgui-notary}"
auth=(--keychain-profile "$profile")
if ! xcrun notarytool history "${auth[@]}" >/dev/null 2>&1; then
  key_dir="${NOTARY_KEY_DIR:-}"
  if [[ -z "$key_dir" ]]; then
    key_dir=$(mktemp -d)
    trap 'rm -rf "$key_dir"' EXIT
    scripts/notary_key.sh "$key_dir"
  fi
  key_path=$(echo "$key_dir"/AuthKey_*.p8)
  key_id=$(basename "$key_path" .p8)
  key_id="${key_id#AuthKey_}"
  auth=(--key "$key_path" --key-id "$key_id" --issuer "$(<"$key_dir/issuer_id")")
fi

echo "==> zipping for submission"
rm -f "$submit_zip"
ditto -c -k --keepParent "$app_path" "$submit_zip"

echo "==> submitting to notarytool"
xcrun notarytool submit "$submit_zip" "${auth[@]}" --wait

echo "==> stapling ticket"
xcrun stapler staple "$app_path"

echo "==> verifying"
xcrun stapler validate "$app_path"
spctl --assess --type execute --verbose "$app_path"

echo "==> zipping stapled app for release"
mkdir -p "$dist_dir"
rm -f "$dist_zip"
# --norsrc/--noextattr/--noqtn/--noacl: keep AppleDouble "._*" entries out of the zip.
# Plain unzip / Archive Utility extract them as real files inside the bundle, which
# breaks the code-signature seal ("app is damaged"); only ditto hid them.
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$app_path" "$dist_zip"
if unzip -l "$dist_zip" | grep -q '/\._'; then
  echo "error: $dist_zip contains AppleDouble (._*) entries" >&2
  exit 1
fi

echo "==> notarized artifact: $dist_zip"
