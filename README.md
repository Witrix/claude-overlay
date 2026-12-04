<img src="macos/icon/icon.png" width="128" alt="">

# Claude overlay

> This is a personal project, built for my own use and shared as is. It is not meant as a public
> product: there is no support, things may break or change without notice, and the interface is in
> French. It is not affiliated with Anthropic.

A small always-on-top panel that shows what Claude Code is doing right now:

- your plan quotas (5-hour session, week, per model) with time until reset;
- tokens used in the last 5 hours and today;
- every open Claude Code session: project, status, title and last action;
- the subagents each session is running, and what they are doing.

Quotas refresh every 5 minutes (slower when the API rate-limits). Each session has a stop button that
ends its Claude Code process, after a confirmation. At launch, and from the menu (**Vérifier les
mises à jour**), the app checks this repository for a newer release. It shows the release notes and
asks before it installs: nothing is downloaded or run without your confirmation. It then checks the
download's signature, replaces itself and restarts (see [Updates](#updates)).

It reads Claude Code's local files in `~/.claude` (or `$CLAUDE_CONFIG_DIR`). For quotas it calls
`https://api.anthropic.com/api/oauth/usage` with your Claude Code login token. This endpoint is not
documented by Anthropic and may change.

## macOS

Native Swift app, no dependencies (macOS 14+, Apple silicon). Build it from the sources (needs the
Xcode command line tools):

```sh
cd macos
./build.sh
open ClaudeOverlay.app
```

Or download `ClaudeOverlay.zip` from the latest release and unzip it. The app is not notarized, so
macOS blocks a copy downloaded with a browser: clear the quarantine flag once with
`xattr -dr com.apple.quarantine ClaudeOverlay.app`.

The token is read from the macOS keychain: on first launch, allow access to
`Claude Code-credentials`. The ✨ menu bar icon shows/hides the panel, toggles click-through and
collapses it. Drag the panel to move it. Tick **Lancer au démarrage** in that menu to open the app
when you log in (it appears in System Settings → General → Login Items; if macOS asks for approval,
that pane opens).

The same menu opens from the `⋯` button in the panel header. It also has:

- **Derniers artifacts**: the 15 artifacts published most recently in the last 30 days, read from
  your local transcripts. Click one to open it in the browser. An artifact deleted on claude.ai
  still shows.
- **Lancer un skill**: your skills, grouped by plugin. Pick one, then choose the repo, optional
  arguments, an optional Linear issue and an optional branch. Claude Code opens in Terminal in that
  repo, on that branch (created if needed), and runs `/plugin:skill <issue> <arguments>`. With
  "Worktree séparé" ticked (the default), the branch is checked out in its own folder,
  `<repo>-worktrees/<branch>`, so your working copy and the sessions running in it are untouched;
  running the same branch again reuses that folder.
- **Nettoyer les worktrees…**: opens a terminal that lists the worktrees of your recent repos and
  removes, after a y/N confirmation, those whose branch is merged (its remote branch is deleted, or
  it is pushed and contained in the default branch). Worktrees with local changes and branches
  never pushed are kept, and the branches themselves are never deleted. Same script by hand:
  `./clean-worktrees.sh [--yes] <repo>...`. Tick
  "Pousser la branche" to run `git push -u origin <branch>` when Claude exits; it pushes the commits
  that exist then, it does not commit for you.

### Linear issues in the skill dialog

The skill dialog can list your Linear issues, so you can run a skill on one without typing its
identifier. It needs a Linear personal API key, stored in the macOS keychain.

Set it up once:

1. In Linear, open Settings → Security & access → Personal API keys and create a key. It starts
   with `lin_api_`. Read access is enough.
2. Store it in the keychain. The command asks for the key: paste it and press Enter (nothing is
   displayed while you paste).

   ```sh
   security add-generic-password -s claude-overlay-linear -a "$USER" -w
   ```

3. Wait a minute: the overlay reads the key again every 60 seconds, no restart needed. To check
   right away, run the app with `--dump` (see Debug): it prints `linear: N issues` and the list, or
   `linear: unavailable` when the key is missing or rejected.

Use it:

1. Open the menu → **Lancer un skill** and pick a skill.
2. In the second dropdown, pick an issue. It lists up to 40 issues assigned to you that are started
   or to do, the most recently updated first.
3. The branch field fills with a name built from the issue: `fix/eng-124-crash-on-save` when the
   issue has a bug or fix label, or "bug" / "fix" in its title, and `feat/eng-123-share-video…`
   otherwise. Change it, or empty it to stay on the current branch.
4. Click **Lancer**. The issue identifier goes in front of your arguments: the skill runs as
   `/plugin:skill ENG-123 <arguments>`.

To change the key, run the same command with `-U`. To remove it:

```sh
security add-generic-password -U -s claude-overlay-linear -a "$USER" -w
security delete-generic-password -s claude-overlay-linear
```

The key is only sent to `https://api.linear.app/graphql`.

Other behaviours:

- **Click a session** to bring its app to the front. VS Code opens the window of the session's
  folder; Terminal and other apps are raised, not the exact tab.
- **Quota notifications**: a notification with a sound when a quota crosses 80 %, then 95 %. macOS
  shows them under "Script Editor"; allow its notifications in System Settings if none appear.

## Linux

Python 3 + GTK 3.

```sh
# Debian / Ubuntu
sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-gtklayershell-0.1 gir1.2-ayatanaappindicator3-0.1
# Fedora
sudo dnf install python3-gobject gtk3 gtk-layer-shell libayatana-appindicator-gtk3
# Arch
sudo pacman -S python-gobject gtk3 gtk-layer-shell libayatana-appindicator

python3 linux/claude_overlay.py
```

Run it from a clone, or from `claude-overlay-linux.tar.gz` of the latest release, which holds the
script and `clean-worktrees.sh`.

The token is read from `~/.claude/.credentials.json`.

- **X11**: the panel stays on top and on every workspace. Drag it to move it.
- **Wayland on KDE, Sway, Hyprland…**: the panel uses `gtk-layer-shell` and is pinned to the
  top-right corner. Change the margins with `margin_top` / `margin_right` in
  `~/.config/claude-overlay/config.json`.
- **Wayland on GNOME**: GNOME does not support layer-shell. The panel opens as a normal window;
  keep it on top with Alt+Space → "Always on Top", or run it under XWayland with
  `GDK_BACKEND=x11 python3 linux/claude_overlay.py`.

Right-click the panel to collapse it, refresh quotas or quit. Tick **Lancer au démarrage** in that
menu to start the overlay when you log in: it writes `~/.config/autostart/claude-overlay.desktop`,
which runs this script with the same Python; untick it to remove the file. The menu also has **Derniers
artifacts** and **Lancer un skill**, which work as on macOS (see above), with these differences:

- the skill opens in the first terminal found (`x-terminal-emulator`, `gnome-terminal`, `konsole`,
  `xfce4-terminal`, `kitty`, `alacritty`, `foot`, `xterm`). To pick another one, set `terminal` in
  `~/.config/claude-overlay/config.json` to the command that runs a program, e.g.
  `"terminal": "wezterm start --"`;
- the Linear key goes in the same file, `"linear_api_key": "lin_api_…"`, or in the
  `LINEAR_API_KEY` environment variable.

**Top bar**: when the AppIndicator library is installed, an icon shows the quotas next to it
(`10% · 69%`) and holds the same menu, plus show/hide. Ubuntu shows it out of the box; on stock GNOME,
install the "AppIndicator and KStatusNotifierItem Support" extension. KDE shows the icon and the menu
but not the text: the quotas are in its tooltip.

## Updates

Every push to `main` that changes `macos/`, `linux/` or `clean-worktrees.sh` runs
`.github/workflows/release.yml`. It picks the next version, builds the macOS app, packs the Linux
script, signs both archives and publishes them as a GitHub release `vX.Y.Z` with generated notes.
The release creates the tag: no version is committed to the repository.

`release/next-version.sh` picks the version from the commits since the last tag. It raises the
patch number when every commit starts with `fix:` or with a type that adds no feature (`chore:`,
`docs:`, `ci:`, `test:`, `refactor:`, `style:`, `perf:`, `build:`), and the minor number otherwise.
Merge commits are ignored. For any other version, such as a new major, run the workflow by hand
from the Actions tab and type the version.

The app compares its version with the latest release and, after you confirm, downloads the archive
for its platform. It installs it only when the archive's Ed25519 signature matches the public key
built into the app and the archive holds the announced version. The macOS app replaces its own
bundle, wherever it is. The Linux script replaces itself and `clean-worktrees.sh`, so in a clone
those two files change in your working copy.

A build from the sources has the version `dev`: it does not check at launch, and the menu item
offers the latest release.

While this repository is private, the release API needs a GitHub token. When the anonymous request
is refused, the app asks git for the credential it stores for `https://github.com`
(`git credential fill`) and sends it to `api.github.com` only. Without one, the update fails with a
message.

To publish releases from a fork, create your own key pair with `swift release/sign.swift keygen`,
put the public key in `updatePublicKey` (`macos/main.swift`) and `UPDATE_PUBLIC_KEY`
(`linux/claude_overlay.py`), set `updateRepo` / `UPDATE_REPO`, and save the private key as the
`RELEASE_SIGNING_KEY` Actions secret. `release/package.sh 1.2.3` builds the same files locally in
`dist/`.

## Debug

Both versions can print the current state to the terminal:

```sh
macos/ClaudeOverlay.app/Contents/MacOS/ClaudeOverlay --dump
python3 linux/claude_overlay.py --dump
```
