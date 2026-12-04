# Pick a download folder automatically

Transmission Remote doesn't have folder rules yet. You can get the same result with a small script that runs whenever a `.torrent` file lands in a folder: it reads the names of the files inside the torrent, picks a download folder by your rules and adds the torrent to your server.

## What's here

Both files are in [`examples/folder-routing`](../examples/folder-routing):

- [`route-torrent.py`](../examples/folder-routing/route-torrent.py): the script. You don't need to edit it.
- [`rules.toml`](../examples/folder-routing/rules.toml): your server and rules. Edit this one.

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

Automations start with a short `PATH`, so give the full path to `uv` (`which uv` prints it; `/opt/homebrew/bin/uv` on Apple silicon with Homebrew).

### Shortcuts (macOS 26+, screenshots from macOS 27.2)

1. In Shortcuts, choose Shortcuts ▸ Settings ▸ Advanced and turn on Allow Running Scripts.

   ![Shortcuts Advanced settings with Allow Running Scripts turned on](images/folder-routing-allow-scripts.png)

2. Create a shortcut. In the action list on the right, search for "folder" and add **Folder** from the Automation section. It starts on your Downloads folder, where browsers save `.torrent` files. Leave only **Added** ticked.
3. Add **Run Shell Script**, set Pass Input to **as arguments**, and use:

   ```sh
   ls "$HOME/Downloads" >/dev/null; /opt/homebrew/bin/uv run --script "$HOME/bin/route-torrent/route-torrent.py" "$@"
   ```

   The `ls` makes Shortcuts ask for access to Downloads in step 5.

4. Set Input to **Shortcut Input**, then click that token and choose **Added files**. Skip this and the script gets the watched folder instead of the new files, and does nothing. Shortcuts adds the Receive block at the top by itself.

   ![Choosing Added files for the shortcut input](images/folder-routing-added-files.png)

5. Click Run (▶) once. macOS asks whether Shortcuts may access files in your Downloads folder; click Allow. The run adds nothing, since no file was added. Without this access the automation still fires but passes no files, so nothing happens and nothing says why. Full Disk Access isn't needed.

   ![macOS asking whether Shortcuts may access the Downloads folder](images/folder-routing-downloads-prompt.png)

The finished shortcut:

![The finished shortcut: a folder trigger on Downloads and Run Shell Script](images/folder-routing-shortcut.png)

It runs without asking each time a file lands in the folder, and skips anything that isn't a `.torrent` file. It can read the Keychain password without a prompt because the item was created by the same `security` tool the script uses to read it. Shortcuts won't watch a folder on an external drive.

On macOS 26 the steps differ (folder automations are on the Automation tab) and aren't covered here.

### Hazel (works on many versions of macOS, the author's has used it for year for this)

Not tested. Create a rule on the folder with the condition "Extension is torrent" and the action Run shell script:

```sh
/opt/homebrew/bin/uv run --script "$HOME/bin/route-torrent/route-torrent.py" "$1"
```

## Notes

- Pass file names to other programs as separate arguments. Never build a shell command string from them: a downloaded file's name can contain quotes and commands.
- Magnet links carry no file list, so these rules don't apply to them.
