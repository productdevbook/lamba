# Lamba: development notes

Architecture, build steps and implementation details. For what Lamba does, see the [README](../README.md).

Menu bar app that turns the MagSafe 3 charging LED into a status light: manual colors, a Pomodoro timer, and notifications from Claude, scripts and builds.

Requires an Apple silicon Mac with a MagSafe 3 port, macOS 13+.

## Architecture

```
Sources/
  CSMC/          C wrapper for the AppleSMC user client: the LED key (ACLC), fans and temperatures
  LambaCore/     UI-free shared code: LightState, LightPattern, PomodoroTimer, IPC, MCP server
  LambaHelper/   root launchd daemon; the only privileged part
  LambaApp/      menu bar app (AppKit status item + SwiftUI panel in UI/)
  LambaCLI/      `lamba` command line tool; `lamba mcp` is the MCP server
Tests/LambaCoreTests/
Support/         Info.plist, launchd plist, install/uninstall scripts
scripts/         build-app.sh, release.sh (signed + notarized DMG, Sparkle feed), strings.py
```

```
Claude / scripts ──► lamba (CLI, MCP) ──► Lamba.app ──► dev.hamur.lamba.helper (root) ──► SMC
                     ~/Library/Application Support/Lamba/lamba.sock   /var/run/dev.hamur.lamba.helper.sock
```

- **Helper** (`/Library/PrivilegedHelperTools/dev.hamur.lamba.helper`) is the only part with root rights (a launchd daemon, not setuid). See [Root helper](#root-helper).
- **App** owns all logic (patterns, flash overlays, Pomodoro) and serves a user-only socket (0600, peer UID checked).
- **CLI** talks to the app. If the app is not running, `lamba set` falls back to the helper directly.

## Root helper

It accepts four requests and nothing else:

| Request | What it does as root |
|---|---|
| `get` | reads the LED key `ACLC` |
| `set <whitelisted state>` | writes `ACLC` |
| `sleep(disabled:)` | runs `/usr/bin/pmset -a disablesleep 1` or `0` (the only command it runs) |
| `fans(level:)` | writes the SMC keys `Ftst`, `F<n>Md` and `F<n>Tg`; `nil` writes `F<n>Md = 0`, `Ftst = 0` |

Held fans go back to macOS when the app asks, when the process that asked exits (quit, crash, force
quit), when the helper gets `SIGTERM`, when a hold fails, and when the helper starts.

Who may ask:

- Only root or the user logged in at the console (peer UID).
- A helper signed with a Team ID also checks the caller's code signature, identified by its audit
  token: the app (`dev.hamur.lamba`) may send everything, the CLI (`dev.hamur.lamba.cli`) only
  `set`, and anyone allowed above may `get`. Root is not checked.
- An ad-hoc built helper has no Team ID and checks the UID only. A signed helper rejects an ad-hoc
  app: after switching to a local build, reinstall the helper from Settings.
- The check reads the caller's binary from disk. Keep the app in `/Applications`: macOS privacy
  protection may keep a daemon from reading it in folders such as Downloads or Documents.

The app's socket takes every request from local processes of the same user, but only agent reports
and permission prompts from `ssh` (other machines).

## Build

```sh
swift test
./scripts/build-app.sh                                   # ad-hoc signed, for local use
SIGN_IDENTITY="Developer ID Application: …" ./scripts/build-app.sh   # release
open build/Lamba.app
```

On first launch a welcome window explains the one-time admin password prompt. It installs the helper,
its launchd plist and `/usr/local/bin/lamba`. Macs without a MagSafe LED get an explanation that there
is no light (Pomodoro/statistics keep working) and then a one-time offer to install the same helper,
needed for Never sleep, fans and the `lamba` command. Once installed it is reinstalled after updates,
until it is uninstalled in Lamba.

## AppleScript and processes

Never wait for AppleScript or a child process on the main thread where SwiftUI may be updating a
view (a `body`, `onAppear`, a `@StateObject`'s `init`). The wait spins the run loop, layout
re-enters itself and AttributeGraph aborts the app. Run AppleScript with `OSAScript` on a background
queue and publish the result on the main queue (`Microphone`, `SystemAppearance`, `SystemSleep`).

## CLI

```sh
lamba set green|orange|off|system|orange-blink-slow|orange-blink-fast
lamba set orange --for 25m        # 90s, 25m, 2h; a bare number is minutes (1 s to 24 h)
lamba run [--after SECONDS] [--vibrate] -- make build   # flash by exit status
lamba flash green --times 3
lamba alternate
lamba pomodoro start --work 50 --break 10   # lengths left out come from Settings
lamba pomodoro pause|resume|skip|stop
lamba shelf add <file>...         # park files on the Dock shelf
lamba status
lamba vibrate --times 3            # trackpad haptics, felt through the case (also with the lid closed)
lamba report --days 30            # focus statistics; add --csv for a daily table
```

- **`run`** (`RunCommand`, `LambaCLI/Run.swift`): the command is spawned with `posix_spawnp` (no shell)
  in the terminal's foreground process group and keeps stdio; `lamba` exits with its status (128 + n
  for a signal) and passes on `SIGTERM` and `SIGHUP`. Nothing is announced after Ctrl-C, and it stays
  silent when Lamba is not running.
- **Timed light** (`set --for`, `minutes` of MCP `set_light`; `LightHold`): the app returns to the mode
  from before the first timed set, or hands the LED back to a Pomodoro that was driving it. Choosing a
  light or starting a Pomodoro cancels it; a flash does not. It is not saved across launches, and there
  is no helper fallback: the app must be running.

## Claude

**Claude Code (MCP):** `claude mcp add lamba -- /usr/local/bin/lamba mcp`

**Claude Desktop:** add to `mcpServers` in `claude_desktop_config.json`:
```json
"lamba": { "command": "/usr/local/bin/lamba", "args": ["mcp"] }
```

MCP tools: `set_light` (optional `minutes`), `flash_light`, `pomodoro`, `vibrate`, `get_report`, `get_status`.

Haptics use the private MultitouchSupport `MTActuator` API (works without a finger on the trackpad and
with the lid closed) and fall back to the public `NSHapticFeedbackManager` if that API disappears.

## Pomodoro

The state machine and its rules are in `LambaCore` (`Pomodoro`, `PomodoroAutoPause`, `PomodoroRestore`)
and unit-tested; `PomodoroController` applies them.

- **Away:** `PresenceMonitor` forwards sleep, display sleep and screen lock (the distributed
  notifications `com.apple.screenIsLocked` / `screenIsUnlocked` are undocumented; sleep still works
  without them). Focus pauses, breaks run on. Back within 15 minutes, it resumes.
- **Restore:** the timer is saved in UserDefaults on every change and every 30 s. A running one saved
  up to 15 minutes ago carries on, a paused one up to 12 hours; older ones only log their focus time.
  Stop discards it. It comes back once the helper is ready.
- **Waiting:** with "Start breaks/focus automatically" off, a phase that follows a finished one stays
  paused until resumed (`lamba pomodoro resume` too). A skip starts at once.
- **Settings over IPC:** `lamba pomodoro start` and the MCP tool send `pomodoroStart` with only the
  lengths given; the app fills in the rest.

## Statistics

The app keeps a local activity log (`~/Library/Application Support/Lamba/activity.jsonl`, 400-day retention):
Pomodoro focus time, light modes, charger state and notification flashes. Nothing leaves the Mac.
Settings › Statistics shows KPIs, a daily focus chart and usage breakdowns, with CSV export.
The aggregation lives in `LambaCore/Activity` and is unit-tested.

- **Daily goal** (`dailyGoalSessions`, off by default): completed focus sessions per day (`DailyGoal`).
  The panel shows today's count and Statistics the days in a row that met it, judged by the current
  goal. `AppModel` caches both and re-reads the log when something is logged, the day changes or the
  goal does. The session that reaches it flashes green once more, after the phase flash.

**Claude Code hooks** (`~/.claude/settings.json`): flash green when Claude finishes, orange when it needs you:
```json
{
  "hooks": {
    "Stop": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/lamba flash green --times 3" }] }],
    "Notification": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/lamba flash orange --times 5" }] }]
  }
}
```

## Dock

Settings → Dock turns on the Lamba Dock: a replacement for the macOS Dock with pinned apps
(imported from the macOS Dock), running apps, hover magnification, drag-and-drop onto apps and
the Trash, and a Lamba tile (LED + Pomodoro ring; click to start/pause, right-click for lights).
"Hide the macOS Dock" saves the system Dock's `autohide` / `autohide-delay`, sets a very long
reveal delay and restores the originals when turned off or when Lamba quits (also after a crash,
on next launch). Limitation: the Lamba Dock cannot reserve screen space, so maximized windows can
extend under it.

### Islands style (v3) and contexts

Settings → Dock → Style "Islands": separate floating islands — time/LED/battery, Claude (one icon),
live items (permission, meeting, music), the current context's apps (window-count bars, hover names,
window list via Accessibility), and shelf + quick toggles + Trash.

**Contexts** (Settings → Contexts; `LambaCore/DockContexts.swift`, `LambaApp/Contexts/`): each has its
apps, rules (time range, display, Wi-Fi, front app, mirroring; first match wins, a hand pick lasts
until the rules' answer changes) and a look applied on switch: wallpaper (built-in or file),
light/dark (Apple Events), Dock tint, LED flash, a Shortcuts shortcut (e.g. Focus), apps to
open/hide. Lamba saves the user's own wallpaper/appearance before first changing them and restores
them when a context leaves the field unset. Wi-Fi rules ask for Location access (macOS 14+ needs it
to read the network name). Quick toggles: Do Not Disturb (via chosen shortcuts — no public Focus
API), keep awake, dark mode, microphone.

Every Dock style shows the current context's apps. Only Islands has a context chip, so elsewhere a
pin, unpin or move made on the Dock goes to all contexts while they hold the same apps.

### Strip and islands: shared tiles

- **Windows:** both show window counts under apps and list the windows on hover (two or more;
  titles need Accessibility). `WindowListHover` holds the hover logic.
- **Shelf** (`ShelfList`): the newest 20 files, kept for drag-out, AirDrop and copying paths. Files
  arrive by dropping them on the right-hand tiles (the other half of the drop converts), with
  "Add to shelf" on a recent download, or with `lamba shelf add` (request `shelf`, absolute paths,
  local callers only). `AppDelegate` owns the one `ShelfModel`.
- **Clipboard pins** (`ClipboardList`): up to 10, on top of the 20 recent copies; they survive
  Clear, not quitting or turning the tile or the Dock off (nothing is written to disk).

### Live capsules (strip style)

Appear only while something is happening:

- **Claude** — `lamba agent working|waiting|done [--hook]`, sent by Claude Code hooks
  (Settings → Integrations → Install adds them to `~/.claude/settings.json`, keeping a backup).
  "Waiting" flashes orange, "done" flashes green; stale sessions expire after 30 minutes.
  `PreToolUse` → `lamba agent tool --hook` shows what Claude is doing ("Editing · Dock.swift").
  `PermissionRequest` → `lamba agent permission --hook` puts **Allow / Deny** in the Dock; the CLI
  waits (up to ~10 min) and prints Claude Code's decision JSON. Right-click → "Ask in terminal",
  a timeout, or Lamba not running all fall back to the normal terminal prompt.
  While a prompt is pending or a session is waiting, the orange flash repeats every 2 minutes
  (`agentReminderMinutes`: off, 1, 2, 5), at most 3 times (`ReminderPolicy`). The count starts over
  once nothing waits.
- **Meeting** — the next calendar event within 10 minutes (EventKit, asks for Calendar access);
  click joins the Zoom/Meet/Teams link. A minute before the start the LED flashes and the trackpad vibrates.
- **Music** — Spotify or Music, from the notifications they broadcast (no permission needed to read);
  click plays/pauses, right-click skips. Controls use Apple Events (macOS asks once per app).

**Claude is a single icon** (no text): spinning while working, a pulsing hand when it needs you,
a check right after a turn ends. Click it for every machine (this Mac and each SSH host, with its
connection state) and its sessions — running first, finished (last 30 min) dimmed. Click a session
to open its Terminal/iTerm2 tab (selected by tty via Apple Events).

**Other machines over SSH:** `lamba ssh-setup <host>` copies `Support/lamba-hook` (Python 3, no
dependencies) to `~/.lamba/` on the host, adds it to the host's Claude Code hooks, and registers the
host with a `# Lamba: <host> /tmp/lamba-<user>.sock` line in `~/.ssh/config`. Lamba keeps a
background `ssh -N -R <remote socket>:<Lamba socket> <host>` per registered host (with backoff), so
sessions in Warp's SSH, tmux or Zellij all reach it; interactive `ssh` sessions don't forward and
can't take the socket over. Clicking a remote session finds your interactive `ssh <host>` (via
`ps`) and opens its app/tab. The host's sshd needs `StreamLocalBindUnlink yes` so reconnects can
replace a stale socket. Claude Code reads hooks at startup: running sessions need a restart (or /hooks).
The hook only talks to a socket owned by its own user; run `ssh-setup` again to update the script on
hosts set up earlier. The previous `~/.ssh/config` is kept as `config.lamba-backup`.

Signed builds get `Support/Lamba.entitlements` (Apple Events, Calendars) for the hardened runtime.

## Languages

English, Turkish and German. Translations live in `scripts/strings.py`, which `build-app.sh` turns into
`Support/Localization/*.lproj/Localizable.strings`. Users can override the language in Settings › General.

## Uninstall

```sh
sudo /path/to/Lamba.app/Contents/Resources/uninstall.sh && rm -rf /path/to/Lamba.app
```

This also switches "never sleep" off (`pmset -a disablesleep 0`). Uninstalling from Settings removes
the `/usr/local/bin/lamba agent …` hooks from `~/.claude/settings.json` (with a backup). The script
and `brew uninstall` don't: remove them by hand. The cask also switches "never sleep" off when brew
upgrades or reinstalls.

## Releasing

Updates use [Sparkle](https://sparkle-project.org). Downloads and the feed are GitHub releases of
this repo. Installed copies read `releases/latest/download/appcast.xml` once a day; every update is verified with the
EdDSA public key in `Support/Info.plist` (`SUPublicEDKey`). The private key is in the maintainer's
login keychain under the account `lamba`. Back it up, without it no update can ever be shipped:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account lamba -x lamba-sparkle.key
```

**From this Mac:**

```sh
xcrun notarytool store-credentials lamba     # once: saves the notary credentials as a profile
APPLE_TEAM_ID=QPH96J479A NOTARY_PROFILE=lamba PUBLISH=1 ./scripts/release.sh 1.0.0
git commit -am "Release 1.0.0" && git tag v1.0.0 && git push --follow-tags
```

`release.sh` sets the version (Info.plist and `LambaVersion.current`), runs the tests, builds and
signs everything inside out (Sparkle, helper, CLI, app) with the hardened runtime, notarizes and
staples the app, builds a DMG (create-dmg when installed), notarizes it, adds it to the published
appcast and signs the feed. With `PUBLISH=1` it creates GitHub release `v<version>` with
`Lamba-<version>.dmg`, `Lamba.dmg` (the download link always points at the latest one) and
`appcast.xml`. `--no-notarize` stops after a signed DMG.
Release notes in `release-notes/<version>.html` are shown in the update window.

**From GitHub Actions:** push a `v*` tag (or run *Release* by hand). Repository secrets:

| Secret | What |
|---|---|
| `MACOS_CERTIFICATE`, `MACOS_CERTIFICATE_PASSWORD` | Developer ID Application certificate as base64 `.p12`, and its password |
| `KEYCHAIN_PASSWORD` | any string, for the temporary keychain |
| `APPLE_TEAM_ID` | `QPH96J479A` |
| `ASC_KEY_P8`, `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect API key for notarization |
| `SPARKLE_PRIVATE_KEY` | contents of the exported `lamba-sparkle.key` |
| `HOMEBREW_TAP_DEPLOY_KEY` | write-enabled deploy key of `productdevbook/homebrew-tap` (the one PortKiller uses); the release updates `Casks/lamba.rb` |

The helper lives outside the app (`/Library/PrivilegedHelperTools`), so an update that changes the
app <-> helper protocol must bump `LambaVersion.helperProtocol`; the updated app then reinstalls the
helper with one password prompt. The `lamba` command is a symlink into the app and follows updates.

## Before selling

- [x] Bundle id `dev.hamur.lamba` (helper `dev.hamur.lamba.helper`); never use "MagSafe" in the name
- [x] Developer ID signing, notarization and automatic updates (`scripts/release.sh`, Sparkle)
- [ ] Move helper install to `SMAppService.daemon`
- [x] Verify the caller's code signature in the helper, not only its UID
- [ ] Licensing (see ova's `License/` for a license key + trial setup)
- [ ] Test on each MagSafe 3 model and after macOS updates (`ACLC` is undocumented)
