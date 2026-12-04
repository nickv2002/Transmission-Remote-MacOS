#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["transmission-rpc", "torrent-parser"]
# ///
"""Add .torrent files to Transmission, picking the download folder by rule.

Usage: route-torrent.py FILE...

Settings and rules come from rules.toml next to this script, or from the file
named by ROUTE_TORRENT_RULES. Arguments that aren't .torrent files are skipped.
"""

import fnmatch
import os
import subprocess
import sys
import tomllib
from pathlib import Path

import torrent_parser
from transmission_rpc import Client


def load_config() -> dict:
    path = os.environ.get("ROUTE_TORRENT_RULES") or Path(__file__).with_name("rules.toml")
    with open(path, "rb") as file:
        return tomllib.load(file)


def password(user: str) -> str:
    """From the login Keychain, never from a file."""
    return subprocess.run(
        ["/usr/bin/security", "find-generic-password", "-s", "route-torrent", "-a", user, "-w"],
        check=True, capture_output=True, text=True,
    ).stdout.rstrip("\n")


def file_names(torrent: Path) -> list[str]:
    info = torrent_parser.parse_torrent_file(str(torrent))["info"]
    if "files" in info:
        return [str(entry["path"][-1]) for entry in info["files"]]
    return [str(info["name"])]


def folder_for(names: list[str], config: dict) -> str:
    lowered = [name.lower() for name in names]
    for rule in config.get("rule", []):
        pattern = rule["pattern"].lower()
        if any(fnmatch.fnmatchcase(name, pattern) for name in lowered):
            return rule["folder"]
    return config["default_folder"]


def main() -> None:
    torrents = []
    for argument in sys.argv[1:]:
        if argument.lower().endswith(".torrent"):
            torrents.append(Path(argument))
        else:
            print(f"Skipped {argument}: not a .torrent file", file=sys.stderr)
    if not torrents:
        return

    config = load_config()
    server = config["server"]
    client = Client(
        protocol="https" if server.get("https") else "http",
        host=server["host"],
        port=server["port"],
        username=server["user"],
        password=password(server["user"]),
    )
    for torrent in torrents:
        folder = folder_for(file_names(torrent), config)
        client.add_torrent(torrent, download_dir=folder)
        print(f"Added {torrent.name} to {folder}")


if __name__ == "__main__":
    main()
