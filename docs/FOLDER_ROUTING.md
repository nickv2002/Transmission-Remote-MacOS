---
title: Folder routing recipe
---

# Pick a download folder automatically

Transmission Remote doesn't have folder rules and won't get them. You can get the same result with a small script that runs whenever a `.torrent` file lands in a folder: it reads the names of the files inside the torrent, picks a download folder by your rules and adds the torrent to your server.

## What's here

Both files are in [`examples/folder-routing`](https://github.com/nickv2002/Transmission-Remote-MacOS/tree/main/examples/folder-routing):

- [`route-torrent.py`](https://github.com/nickv2002/Transmission-Remote-MacOS/blob/main/examples/folder-routing/route-torrent.py): the script. You don't need to edit it.
- [`rules.toml`](https://github.com/nickv2002/Transmission-Remote-MacOS/blob/main/examples/folder-routing/rules.toml): your server and rules. Edit this one.
- [`Route Torrents.shortcut`](https://github.com/nickv2002/Transmission-Remote-MacOS/blob/main/examples/folder-routing/Route%20Torrents.shortcut): a ready-made Shortcuts automation that runs the script.

## Set it up

1. Install [uv](https://docs.astral.sh/uv/) (`brew install uv`). It installs the script's two libraries on first run.
2. Put both files together in a folder outside `~/Documents`, `~/Desktop` and `~/Downloads`, for example `~/bin/route-torrent/`, so automations can read them without a permission prompt.
3. Edit `rules.toml`: your server's host, port and user name, the folders on the server, and the rules.
4. Store the password in your login Keychain. The command prompts for it, so it stays out of your shell history:

   ```sh
   security add-generic-password -s route-torrent -a your-user-name -w
   ```

5. Try it by hand:

   ```sh
   uv run --script ~/bin/route-torrent/route-torrent.py ~/Downloads/example.torrent
   ```

   It prints the folder it picked, for example `Added example.torrent to /downloads/tv`.

To keep the rules somewhere else, set `ROUTE_TORRENT_RULES` to their path.

## Run it automatically

Automations start with a short `PATH`, so give the full path to `uv` (`which uv` prints it; `/opt/homebrew/bin/uv` on Apple silicon with Homebrew). The Shortcuts command below, and the ready-made shortcut, use `/opt/homebrew/bin/uv` and `~/bin/route-torrent/`; if yours differ, change them in the Run Shell Script action.

### Shortcuts (macOS 27 and later)

In Shortcuts, choose Shortcuts ▸ Settings ▸ Advanced and turn on Allow Running Scripts. Then import the ready-made shortcut or build it yourself, and finish with the last step below.

![Shortcuts Advanced settings with Allow Running Scripts turned on](images/folder-routing-allow-scripts.png)

#### Import the ready-made shortcut

1. Download [`Route Torrents.shortcut`](https://github.com/nickv2002/Transmission-Remote-MacOS/blob/main/examples/folder-routing/Route%20Torrents.shortcut) and open it, then click Add Shortcut.
2. Imported automations arrive unset and turned off. Open the shortcut, and in the trigger at the top click Choose Folder… and pick Downloads, then tick **Added**.
3. Click the arrow next to "When items are changed in folder" and tick **Automation** to turn it on.

   ![The imported trigger set to Downloads, Added and Automation ticked](images/folder-routing-imported-trigger.png)

#### Or build it yourself

1. Create a shortcut. In the action list on the right, search for "folder" and add **Folder** from the Automation section. It starts on your Downloads folder, where browsers save `.torrent` files. Leave only **Added** ticked.
2. Add **Run Shell Script**, set Pass Input to **as arguments**, and use:

   ```sh
   ls "$HOME/Downloads" >/dev/null; /opt/homebrew/bin/uv run --script "$HOME/bin/route-torrent/route-torrent.py" "$@"
   ```

   The `ls` makes Shortcuts ask for access to Downloads when you run it below.

3. Set Input to **Shortcut Input**, then click that token and choose **Added files**. Skip this and the script gets the watched folder instead of the new files, and does nothing. Shortcuts adds the Receive block at the top by itself.

   ![Choosing Added files for the shortcut input](images/folder-routing-added-files.png)

The finished shortcut:

![The finished shortcut: a folder trigger on Downloads and Run Shell Script](images/folder-routing-shortcut.png)

#### Allow access to Downloads

Click Run (▶) once. macOS asks whether Shortcuts may access files in your Downloads folder; click Allow. The run adds nothing, since no file was added. Without this access the automation still fires but passes no files, so nothing happens and nothing says why. Full Disk Access isn't needed.

![macOS asking whether Shortcuts may access the Downloads folder](images/folder-routing-downloads-prompt.png)

From then on it runs without asking each time a file lands in the folder, and skips anything that isn't a `.torrent` file. It can read the Keychain password without a prompt because the item was created by the same `security` tool the script uses to read it. Shortcuts won't watch a folder on an external drive.

### Hazel

Create a [Hazel](https://www.noodlesoft.com/) rule on the folder with the condition "Extension is torrent" and the action Run shell script:

```sh
/opt/homebrew/bin/uv run --script "$HOME/bin/route-torrent/route-torrent.py" "$1"
```

## Notes

- Pass file names to other programs as separate arguments. Never build a shell command string from them: a downloaded file's name can contain quotes and commands.
- Magnet links carry no file list, so these rules don't apply to them.
