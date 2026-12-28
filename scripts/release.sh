#!/bin/bash
# Cuts a release: bumps the version, builds + signs + notarizes, generates a
# changelog, tags, pushes, publishes a GitHub Release, and installs the build
# into /Applications. The only command the owner needs to run.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"

branch=$(git rev-parse --abbrev-ref HEAD)
if [[ "$branch" != "main" ]]; then
  echo "error: must be on main (currently on $branch)" >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "error: working tree is not clean" >&2
  exit 1
fi

version=$(scripts/next_version.sh)
tag="v${version}"
prev_tag=$(git describe --tags --abbrev=0 2>/dev/null || true)

echo "==> releasing ${tag} (previous tag: ${prev_tag:-none})"

# First, so any 1Password prompt appears right away; failing here changes nothing.
notary_key_dir=""
if ! xcrun notarytool history --keychain-profile "${NOTARY_PROFILE:-transgui-notary}" >/dev/null 2>&1; then
  notary_key_dir=$(mktemp -d)
  trap 'rm -rf "$notary_key_dir"' EXIT
  scripts/notary_key.sh "$notary_key_dir"
fi

# Drafted now, while the owner is still at the terminal, so any manual prompt
# happens before the long build. Stored apart from the changelog body, which
# changelog.sh rewrites. Fails open: no file means no summary on the release.
mkdir -p build
release_summary_file="build/release-summary.md"
rm -f "$release_summary_file"
scripts/release_summary.sh "$version" "$prev_tag" "$release_summary_file"

echo "==> updating project.yml version"
sed -i '' -E "s/MARKETING_VERSION: \"[^\"]*\"/MARKETING_VERSION: \"${version}\"/" project.yml
sed -i '' -E "s/CURRENT_PROJECT_VERSION: \"[^\"]*\"/CURRENT_PROJECT_VERSION: \"${version}\"/" project.yml

scripts/build_release.sh
NOTARY_KEY_DIR="$notary_key_dir" scripts/notarize.sh "$version"
scripts/changelog.sh "$version" "$prev_tag"
scripts/verification_notes.sh "$version"

echo "==> signing update for Sparkle"
# GitHub replaces spaces with dots in asset filenames, so use dots here to match.
zip_name="Transmission.Remote-${version}.zip"
zip_path="dist/${zip_name}"
sig_output=$(sign_update "$zip_path")
signature=$(printf '%s' "$sig_output" | grep -oE 'sparkle:edSignature="[^"]*"' \
  | sed 's/sparkle:edSignature="//;s/"//')

if [[ -z "$signature" ]]; then
  echo "error: could not extract edSignature from sign_update output" >&2
  echo "sign_update output: $sig_output" >&2
  exit 1
fi

file_size=$(/usr/bin/stat -f%z "$zip_path")
download_url="https://github.com/nickv2002/Transmission-Remote-MacOS/releases/download/v${version}/${zip_name}"

scripts/update_appcast.sh "$version" "$download_url" "$signature" "$file_size" "$release_summary_file"

echo "==> committing version bump + changelog + appcast"
git add project.yml CHANGELOG.md appcast.xml docs/appcast.xml
# The commit is signed through 1Password, which may have locked during the build.
# Each retry brings its prompt back, so retry for a while so the owner can unlock it.
attempts=20
# Unsigned commits (no commit.gpgsign) have no prompt to wait for.
[[ "$(git config --get commit.gpgsign || true)" == "true" ]] || attempts=1
for ((attempt = 1; ; attempt++)); do
  git commit -m "Release ${version}" && break
  if ((attempt == attempts)); then
    echo "error: could not commit the release; nothing was tagged or pushed. To start over: git restore --staged --worktree project.yml CHANGELOG.md appcast.xml docs/appcast.xml" >&2
    exit 1
  fi
  echo "==> release commit failed (attempt ${attempt}/${attempts}); unlock 1Password, retrying in 30s"
  osascript -e 'display notification "Unlock 1Password to sign the release commit." with title "Release is waiting"' || true
  sleep 30
done

echo "==> tagging ${tag}"
git tag "$tag"

echo "==> pushing"
git push
git push origin "$tag"

echo "==> creating GitHub release"
release_body_file="build/release-body.md"
docs_link="Documentation: https://nickv2002.github.io/Transmission-Remote-MacOS/"
if [[ -s "$release_summary_file" ]]; then
  { cat "$release_summary_file"; echo; cat build/release-notes.md; echo; echo "$docs_link"; } > "$release_body_file"
else
  { cat build/release-notes.md; echo; echo "$docs_link"; } > "$release_body_file"
fi
gh release create "$tag" "dist/Transmission.Remote-${version}.zip" \
  --repo nickv2002/Transmission-Remote-MacOS \
  --title "${version}" --notes-file "$release_body_file"

echo "==> updating the Homebrew tap"
# The GitHub release is already public, so a failure here must not abort; rerun the script by hand.
if ! scripts/update_tap.sh "$version" --push; then
  echo "==> WARNING: Homebrew tap update failed; rerun: scripts/update_tap.sh ${version} --push" >&2
fi

scripts/install_local.sh

echo "==> done: ${tag}"
