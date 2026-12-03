#!/usr/bin/env python3
"""End-to-end test of File ▸ Import / Export Server Profiles.

Drives a Debug build with System Events (menus, open/save panels, sheets and
Settings) against a throwaway preferences file in /tmp. No server is needed.

    TRANSGUI_DEBUG_APP=/path/to/Transmission\\ Remote.app scripts/test-profile-transfer.py

The app must be in English, the terminal needs Accessibility permission, and no
other "Transmission Remote" may be running: System Events resolves its
references by process name, so a second copy could receive the clicks. The test
app is brought to the front while it runs; don't use the Mac meanwhile.
"""
import json, os, plistlib, shutil, subprocess, sys, tempfile, time

DOMAIN = "com.nickvance.transmission-remote-mac"
LAST_BOOKMARK = "NSOSPLastRootDirectory"
REPO = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
APP = os.path.realpath(os.environ.get("TRANSGUI_DEBUG_APP", ""))
WINDOW = 'window "Transmission Remote"'
SETTINGS = '(first window whose name starts with "Settings")'

SAMPLE = {"format": "transmission-remote-profiles", "version": 1, "profiles": [
    {"name": "Imported Fixture", "host": "127.0.0.1", "port": 19091, "username": "fixture",
     "pathMappings": [{"remote": "/video", "local": "smb://files.invalid/video"}]},
    {"name": "Seedbox", "host": "seed.invalid", "port": 443, "useHTTPS": True},
    {"name": "Broken", "host": "https://user:secret@"}]}
LATE = {"format": "transmission-remote-profiles", "version": 1,
        "profiles": [{"name": "Late Arrival", "host": "late.invalid", "port": 443}]}
LEGACY = """[Hosts]
Count=1
Host1=Old Home

[Connection.Old Home]
Host=home.invalid
Port=19999
Password=bm90LWltcG9ydGVk
"""

if not os.path.isdir(APP) or not os.environ.get("TRANSGUI_DEBUG_APP"):
    sys.exit("Set TRANSGUI_DEBUG_APP to a Debug build of the app.")
if APP.startswith((os.path.expanduser("~/Documents/"), REPO + "/")):
    sys.exit("Launch a build from outside the checkout and ~/Documents.")
if subprocess.run(["pgrep", "-x", "Transmission Remote"], capture_output=True).returncode == 0:
    sys.exit("Quit every running Transmission Remote first.")

work = os.path.realpath(tempfile.mkdtemp(prefix="transgui-profiles.", dir="/tmp"))
prefs_path = os.path.join(work, "e2e-prefs.json")
shutil.copy(os.path.join(REPO, "scripts/fixture/preferences.json"), prefs_path)
for name, text in (("sample.json", json.dumps(SAMPLE)), ("late.json", json.dumps(LATE)), ("transgui.ini", LEGACY)):
    with open(os.path.join(work, name), "w") as f:
        f.write(text)

results, pid = [], None


def ax(body):
    script = f'tell application "System Events"\ntell (first process whose unix id is {pid})\n{body}\nend tell\nend tell'
    p = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=60)
    if p.returncode:
        raise RuntimeError(p.stderr.strip()[-300:])
    return p.stdout.strip()


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f"  [{detail}]" if detail and not ok else ""))


def prefs():
    with open(prefs_path) as f:
        return json.load(f)


def names():
    return [s["name"] for s in prefs()["servers"]]


def click(target, wait=1.5):
    ax(f"click {target}")
    time.sleep(wait)


def press(button):
    click(f'button "{button}" of sheet 1 of {WINDOW}')


def menu(item):
    ax("set frontmost to true")  # panel buttons ignore clicks otherwise
    time.sleep(0.5)
    click(f'menu item "{item}" of menu "File" of menu bar item "File" of menu bar 1')


def sheets():
    return int(ax(f"return count of sheets of {WINDOW}"))


def panel_folder():
    return ax(f'return value of pop up button "Where:" of sheet 1 of {WINDOW}')


def require_work_folder():
    if panel_folder() != os.path.basename(work):
        raise RuntimeError(f"the panel is in {panel_folder()}, not the test folder")


def open_file(name):
    menu("Import Server Profiles…")
    require_work_folder()
    found = ax(f'''repeat with r in rows of outline 1 of scroll area 1 of splitter group 1 of splitter group 1 of sheet 1 of {WINDOW}
  try
    if value of text field 1 of UI element 1 of r is "{name}" then
      set selected of r to true
      return "yes"
    end if
  end try
end repeat
return "no"''')
    if found != "yes":
        raise RuntimeError(name + " is not listed in the open panel")
    press("Open")


def save_as(name):
    menu("Export Server Profiles…")
    require_work_folder()
    ax(f'set value of text field "Save As:" of sheet 1 of {WINDOW} to "{name}"')
    press("Save")


def preview():
    return ax(f"return value of text area 1 of scroll area 1 of sheet 1 of {WINDOW}")


def server_rows():
    return ax(f"return value of static texts of UI elements of rows of table 1 of scroll area 1 of {SETTINGS}")


def run():
    start = names()
    open_file("sample.json")
    text = preview()
    check("preview lists mappings, user and the unusable entry",
          all(x in text for x in ("smb://files.invalid/video", "User name: fixture", "Can’t be imported"))
          and "secret" not in text, text)
    press("Cancel")
    check("Cancel saves nothing", names() == start and sheets() == 0, names())

    open_file("sample.json")
    press("Import")
    check("Import saves both servers", names() == start + ["Imported Fixture", "Seedbox"], names())
    in_menu = ax('return name of menu items of menu "Server" of menu bar item "Server" of menu bar 1')
    check("Server menu shows them", "Imported Fixture" in in_menu and "Seedbox" in in_menu, in_menu)

    open_file("sample.json")
    enabled = ax(f'return enabled of button "Import" of sheet 1 of {WINDOW}')
    check("re-import skips everything and disables Import",
          preview().count("Already saved") == 2 and enabled == "false", preview())
    press("Cancel")

    open_file("transgui.ini")
    press("Import")
    check("transgui.ini imports", names()[-1] == "Old Home", names())
    check("without its password", not prefs()["servers"][-1].get("password"))

    save_as("exported.json")
    with open(os.path.join(work, "exported.json")) as f:
        raw = f.read()
    check("export has every server and no password or headers",
          len(json.loads(raw)["profiles"]) == len(names()) and "fixture-pass" not in raw
          and '"password"' not in raw and '"headers"' not in raw)

    with open(prefs_path) as f:
        before = f.read()
    save_as("e2e-prefs.json")
    click(f'button "Replace" of sheet 1 of sheet 1 of {WINDOW}', wait=2)
    shown = ax(f"return value of static texts of sheet 1 of {WINDOW}")
    with open(prefs_path) as f:
        check("export over the preferences file is refused", "preferences" in shown and f.read() == before, shown)
    press("OK")

    click('(first menu item of menu 1 of menu bar item 2 of menu bar 1 whose name starts with "Settings")', wait=2)
    click(f"button 1 of {SETTINGS}")  # add a server and leave it unapplied
    check("Settings has an unapplied new server",
          "New Server" in server_rows() and "New Server" not in names(), server_rows())
    saved = names()
    open_file("late.json")
    press("Import")
    check("import keeps the unapplied server and shows the new one",
          "New Server" in server_rows() and "Late Arrival" in server_rows() and names() == saved + ["Late Arrival"],
          server_rows())

    click(f'(first button of {WINDOW} whose subrole is "AXCloseButton")', wait=1)
    menu("Import Server Profiles…")
    check("Import brings back a closed main window", sheets() == 1)
    press("Cancel")


# The Debug build shares the installed app's defaults, where the panels remember
# their last folder, so put that back afterwards.
exported = subprocess.run(["defaults", "export", DOMAIN, "-"], capture_output=True)
previous = plistlib.loads(exported.stdout).get(LAST_BOOKMARK) if exported.returncode == 0 else None
try:
    subprocess.run(["open", "-n", "-a", APP, "--args", "-PreferencesPath", prefs_path], check=True)
    time.sleep(4)
    pid = int(subprocess.run(["pgrep", "-f", prefs_path], capture_output=True, text=True, check=True).stdout.split()[0])
    run()
finally:
    if pid:
        subprocess.run(["kill", str(pid)])
        time.sleep(1)
    if previous is not None:
        subprocess.run(["defaults", "write", DOMAIN, LAST_BOOKMARK, "-data", previous.hex()])
    shutil.rmtree(work, ignore_errors=True)

print(f"{sum(results)}/{len(results)} passed")
sys.exit(0 if results and all(results) else 1)
