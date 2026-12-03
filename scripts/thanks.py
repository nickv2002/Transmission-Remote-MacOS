#!/usr/bin/env python3
# Writes the "Thanks" and "Translations" sections of a release's notes for the
# commits in <range>. Contributors are the non-owner authors and Co-authored-by
# names of those commits, mapped to GitHub logins by <contributors.tsv>.
# Languages come from "Add ... translations" commit subjects in the same range.
#
# Usage: scripts/thanks.py <range> <contributors.tsv>
# Exit 1, with the unmapped names on stderr, if a contributor has no login.
import collections
import re
import subprocess
import sys

OWNER_NAMES = {"Nick Vance"}

rng, mapping_file = sys.argv[1], sys.argv[2]

logins = {}
with open(mapping_file, encoding="utf-8") as f:
    for line in f:
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        name, login = line.split("\t")
        logins[name] = login

fmt = "%x1e%s%x1f%an%x1f%(trailers:key=Co-authored-by,valueonly,separator=%x1d)"
out = subprocess.run(
    ["git", "log", rng, "--reverse", "--no-merges", f"--format={fmt}"],
    capture_output=True, text=True, check=True,
).stdout

people = collections.OrderedDict()
unmapped = set()
languages = []
for record in out.split("\x1e")[1:]:
    subject, author, trailers = record.split("\x1f")
    subject = subject.strip()
    match = re.match(r"^Add (.+) translations?$", subject)
    if match:
        for name in re.split(r",\s*|\s+and\s+", match.group(1)):
            if name and name not in languages:
                languages.append(name)
    names = [author] + [
        re.sub(r"\s*<.*$", "", t).strip() for t in trailers.split("\x1d") if t.strip()
    ]
    for name in names:
        if not name or name in OWNER_NAMES or name.startswith("Claude "):
            continue
        login = logins.get(name)
        if login is None:
            unmapped.add(name)
            continue
        subjects = people.setdefault(login, [])
        if subject not in subjects:
            subjects.append(subject)

if unmapped:
    print("No GitHub login in scripts/contributors.tsv for: " + ", ".join(sorted(unmapped)), file=sys.stderr)
    sys.exit(1)

if people:
    print()
    print("### Thanks")
    print()
    for login, subjects in people.items():
        print(f"- Thanks @{login} for: " + "; ".join(subjects) + ".")

if languages:
    print()
    print("### Translations")
    print()
    print(
        "Human fixes and additions for the languages added in this release ("
        + ", ".join(languages)
        + ") are encouraged and welcome. The translations are machine-generated, "
        "so native speakers can make them sound right. Send a pull request or an issue "
        "with the corrected strings."
    )
