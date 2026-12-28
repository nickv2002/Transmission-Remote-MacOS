# Releasing

Release builds are signed with the **Developer ID Application: Nicholas Vance
(3D9SMH4RWM)** identity, notarized, and published as a notarized `.zip` to
GitHub Releases at `nickv2002/transgui`.

Versioning is CalVer with a daily build counter: `YYYY.MM.DD.N`, e.g.
`2026.06.19.1` for the first release cut on June 19 2026, `2026.06.19.2` for a
second the same day. `scripts/next_version.sh` computes this automatically by
scanning existing `vYYYY.MM.DD.*` git tags — no manual version argument needed.

## One-time setup

Not scriptable — requires interactive Apple/GitHub auth. Do this once per machine.

1. **App Store Connect API key** for notarization: App Store Connect → Users
   and Access → Integrations → Keys → generate a key with the "Developer"
   role, download the `.p8` (Apple only lets you download it once). Store the
   `.p8` file and its Issuer ID in 1Password as an item named
   **"App Store Connect API Key File"** in the **Private** vault
   (`nickfam.1password.com` account), with:
   - the `.p8` attached as a file (its filename, e.g. `AuthKey_XXXXXXXXXX.p8`,
     encodes the Key ID — `scripts/notarize.sh` parses it from there)
   - a text field named `issuer id` holding the Issuer ID UUID

   `scripts/notary_key.sh` pulls the key **live** from 1Password via the `op`
   CLI on every run — it is never stored in the macOS keychain or written to
   the repo. A release fetches it first, so approve the 1Password prompt as
   soon as you start one. The key only ever touches disk inside a `0700` temp
   directory that's deleted when the release (or a standalone
   `scripts/notarize.sh`) exits, success or failure.

2. Confirm the Developer ID Application certificate is in your login keychain:

   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

3. Confirm `gh` is authenticated: `gh auth status`.
4. Confirm `op` (1Password CLI) is signed in: `op account list`.

## Cutting a release

```sh
./scripts/release.sh
```

This does, in order:

1. Checks you're on `main` with a clean working tree, then fetches the
   notarization key from 1Password (`scripts/notary_key.sh`).
2. Computes the next version (`scripts/next_version.sh`) and writes it into
   `project.yml` (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`).
3. Builds and exports a signed Release `.app` (`scripts/build_release.sh`:
   `xcodegen generate` → `xcodebuild archive` → `xcodebuild -exportArchive`
   with `scripts/ExportOptions.plist`, method `developer-id`).
4. Notarizes, staples, and zips it (`scripts/notarize.sh`) into
   `dist/Transmission Remote-<version>.zip`.
5. Generates changelog notes from `git log <prev-tag>..HEAD`
   (`scripts/changelog.sh`), prepending a section to `CHANGELOG.md`.
6. Commits the version bump + changelog + appcast (`appcast.xml` for versions up to
   2026.12.27.1, `docs/appcast.xml` for later ones), tags `v<version>`, pushes both.
7. Publishes a GitHub Release with the notarized zip attached
   (`gh release create`).
8. Updates the shared Homebrew tap (`scripts/update_tap.sh`): renders
   `packaging/homebrew/transmission-remote.rb` with the new version and the
   zip's SHA-256 into `../homebrew-tap/Casks/` (cloned if missing), runs
   `brew style`, commits and pushes `nickv2002/homebrew-tap`. A failure only
   prints a warning, since the release is already public; rerun
   `scripts/update_tap.sh <version> --push` (omit `--push` to commit locally).
9. Installs the notarized `.app` into `/Applications`
   (`scripts/install_local.sh`), quitting a running instance first if needed.

If any stage up to the commit fails, nothing is committed, tagged or pushed. To
re-run `./scripts/release.sh`, first make the tree clean again:

```sh
git restore --staged --worktree project.yml CHANGELOG.md appcast.xml docs/appcast.xml
```

The release commit is signed through 1Password, which may have locked during the
build. If the commit fails, the script posts a notification and retries for a
about ten minutes or more; unlock 1Password and approve the prompt. If it gives
up, the zip in `dist/` is already notarized, so instead of starting over you can
commit by hand (`git commit -m "Release <version>"`) and run the commands that
follow the retry loop in `scripts/release.sh`.

## Re-running a failed stage

Each script is independently callable — useful if a later stage fails and you
don't want to rebuild from scratch:

```sh
scripts/next_version.sh                  # print the version that would be used
scripts/build_release.sh                 # archive + export only
scripts/notarize.sh <version>             # notarize/staple/zip an existing export
scripts/changelog.sh <version> [prev-tag] # regenerate changelog notes only
scripts/update_tap.sh <version> [--push]  # re-render the Homebrew cask in the tap
scripts/install_local.sh                  # install the notarized build to /Applications
```

A failure **after** the commit (tag, push, GitHub release) is different: check `git log`,
`git tag` and the GitHub releases, and finish the remaining steps by hand.

## Verifying a downloaded build

```sh
xcrun stapler validate "Transmission Remote.app"
spctl --assess --type execute --verbose "Transmission Remote.app"
```

Both should report success/accepted with no Gatekeeper warning.
