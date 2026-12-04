<img src="macos/icon/icon.png" width="128" alt="">

# Claude overlay

A small always-on-top panel that shows what Claude Code is doing right now:

- your plan quotas (5-hour session, week, per model) with time until reset;
- tokens used in the last 5 hours and today;
- every open Claude Code session: project, status, title and last action;
- the subagents each session is running, and what they are doing.

Quotas refresh every 5 minutes (slower when the API rate-limits). Each session has a stop button that
ends its Claude Code process, after a confirmation. At launch, and from the menu, the app pulls this
repository and restarts itself when there is something new (the macOS version rebuilds first).

It reads Claude Code's local files in `~/.claude` (or `$CLAUDE_CONFIG_DIR`). For quotas it calls
`https://api.anthropic.com/api/oauth/usage` with your Claude Code login token. This endpoint is not
documented by Anthropic and may change.

## macOS

Native Swift app, no dependencies (macOS 14+, Xcode command line tools).

```sh
cd macos
./build.sh
open ClaudeOverlay.app
```

The token is read from the macOS keychain: on first launch, allow access to
`Claude Code-credentials`. The ✨ menu bar icon shows/hides the panel, toggles click-through and
collapses it. Drag the panel to move it.

The same menu opens from the `⋯` button in the panel header. It also has:

- **Derniers artifacts**: the 15 artifacts published most recently in the last 30 days, read from
  your local transcripts. Click one to open it in the browser. An artifact deleted on claude.ai
  still shows.
- **Lancer un skill**: your skills, grouped by plugin. Pick one, then choose the repo, optional
  arguments, an optional Linear issue and an optional branch. Claude Code opens in Terminal in that
  repo, on that branch (created if needed), and runs `/plugin:skill <issue> <arguments>`. Tick
  "Pousser la branche" to run `git push -u origin <branch>` when Claude exits; it pushes the commits
  that exist then, it does not commit for you.

To list your Linear issues (assigned to you, started or to do) in that dialog, create a personal
API key (Linear → Settings → Security & access) and store it once:

```sh
security add-generic-password -s claude-overlay-linear -a "$USER" -w
```

Picking an issue adds its identifier to the arguments and fills the branch with Linear's branch
name for it.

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

The token is read from `~/.claude/.credentials.json`.

- **X11**: the panel stays on top and on every workspace. Drag it to move it.
- **Wayland on KDE, Sway, Hyprland…**: the panel uses `gtk-layer-shell` and is pinned to the
  top-right corner. Change the margins with `margin_top` / `margin_right` in
  `~/.config/claude-overlay/config.json`.
- **Wayland on GNOME**: GNOME does not support layer-shell. The panel opens as a normal window;
  keep it on top with Alt+Space → "Always on Top", or run it under XWayland with
  `GDK_BACKEND=x11 python3 linux/claude_overlay.py`.

Right-click the panel to collapse it, refresh quotas or quit.

**Top bar**: when the AppIndicator library is installed, an icon shows the quotas next to it
(`10% · 69%`) and holds the same menu, plus show/hide. Ubuntu shows it out of the box; on stock GNOME,
install the "AppIndicator and KStatusNotifierItem Support" extension. KDE shows the icon and the menu
but not the text: the quotas are in its tooltip.

## Debug

Both versions can print the current state to the terminal:

```sh
macos/ClaudeOverlay.app/Contents/MacOS/ClaudeOverlay --dump
python3 linux/claude_overlay.py --dump
```
