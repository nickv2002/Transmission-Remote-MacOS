#!/bin/bash
# Fetches the App Store Connect API key from 1Password into <dir>, as the .p8
# file plus an `issuer_id` file, for scripts/notarize.sh.
#
# The caller owns <dir> (use `mktemp -d`, which is 0700) and must delete it.
#
# Usage: scripts/notary_key.sh <dir>
set -euo pipefail
umask 077

dir="${1:?usage: notary_key.sh <dir>}"
op_account="nickfam.1password.com"
op_vault="Private"
op_item_name="App Store Connect API Key File"
op_item="op://${op_vault}/${op_item_name}"

echo "==> fetching App Store Connect API key from 1Password (${op_item})"
key_filename=$(op item get "$op_item_name" --vault "$op_vault" --account "$op_account" --format json \
  | /usr/bin/python3 -c 'import json, sys; print(json.load(sys.stdin)["files"][0]["name"])')
op read "${op_item}/issuer id" --account "$op_account" --out-file "${dir}/issuer_id" >/dev/null
op read "${op_item}/${key_filename}" --account "$op_account" --out-file "${dir}/${key_filename}" >/dev/null
