#!/bin/bash
# Prepends a new release entry to appcast.xml.
# Usage: update_appcast.sh <version> <download_url> <ed_signature> <file_size_bytes> [summary_file]
# If summary_file exists and is non-empty, its text is shown as a paragraph above
# the changelog bullets (the top of the Sparkle update dialog).
set -euo pipefail

version="${1:?usage: update_appcast.sh <version> <download_url> <signature> <length> [summary_file]}"
download_url="${2:?}"
signature="${3:?}"
length="${4:?}"
summary_file="${5:-}"

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
appcast="${repo_root}/appcast.xml"
changelog="${repo_root}/CHANGELOG.md"

pub_date=$(date -u +"%a, %d %b %Y %H:%M:%S +0000")

# Bullet points of one version's CHANGELOG.md section, as an HTML list.
# "## VERSION — DATE" starts the section; the next "## " heading ends it.
bullets_html() {
  local lines
  lines=$(awk \
    "/^## $1 /{found=1; next} /^## /{if(found)exit} found && /^- /{print}" \
    "$changelog")
  [[ -n "$lines" ]] || return 0
  local html="<ul>" line
  while IFS= read -r line; do
    html+="<li>${line#- }</li>"
  done <<< "$lines"
  printf '%s</ul>' "$html"
}

notes_html=$(bullets_html "$version")
[[ -n "$notes_html" ]] || notes_html="<ul><li>See CHANGELOG for details.</li></ul>"

# Sparkle's update window shows only the newest item's description, so the
# previous releases are repeated here: people who skipped a few still see what
# they missed. The appcast is static, so this is a fixed number, not "everything
# since the installed version".
earlier_releases=2
for older in $(awk -v v="$version" -v n="$earlier_releases" \
    '/^## /{if(seen && n-- > 0) print $2; if($2==v) seen=1}' "$changelog"); do
  older_html=$(bullets_html "$older")
  [[ -z "$older_html" ]] || notes_html+="<h4>${older}</h4>${older_html}"
done

# Sparkle shows this HTML, so the docs link has to live here; the GitHub body
# gets the same link from scripts/release.sh.
notes_html+="<p><a href=\"https://nickv2002.github.io/Transmission-Remote-MacOS/\">Documentation</a></p>"

if [[ -n "$summary_file" && -s "$summary_file" ]]; then
  summary_html=$(python3 -I -c '
import html, sys
print(html.escape(" ".join(open(sys.argv[1], encoding="utf-8").read().split()), quote=False))
' "$summary_file")
  notes_html="<p>${summary_html}</p>${notes_html}"
fi

new_item=$(cat <<ITEM
    <item>
      <title>${version}</title>
      <sparkle:version>${version}</sparkle:version>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <pubDate>${pub_date}</pubDate>
      <description><![CDATA[${notes_html}]]></description>
      <enclosure
        url="${download_url}"
        sparkle:edSignature="${signature}"
        length="${length}"
        type="application/octet-stream"/>
    </item>
ITEM
)

python3 - "$appcast" "$new_item" <<'PYEOF'
import sys
appcast_path = sys.argv[1]
new_item = sys.argv[2]
with open(appcast_path, 'r', encoding='utf-8') as f:
    content = f.read()
updated = content.replace('  </channel>', new_item + '\n  </channel>', 1)
if updated == content:
    print("error: </channel> not found in appcast.xml", file=sys.stderr)
    sys.exit(1)
with open(appcast_path, 'w', encoding='utf-8') as f:
    f.write(updated)
PYEOF

# The app reads the GitHub Pages copy. Versions up to 2026.12.27.1 read the root
# one through raw.githubusercontent.com, which throttles macOS 15, so keep both.
cp "$appcast" "${repo_root}/docs/appcast.xml"

echo "==> appcast.xml updated with ${version}"
