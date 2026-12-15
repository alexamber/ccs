# CCS

CCS brings your Claude Code and Codex sessions into one macOS picker. Press
**Option-Space** to pick up a conversation where you left off, whether its
Terminal tab is still open or you closed it yesterday. The optional floating
unicorn lets you see which session needs you while you work in another app.

## Common uses

- **Resume yesterday’s work.** Search by topic or project folder and press **Return** to focus the existing Terminal tab or reopen a saved session.
- **Switch between running sessions.** Hold **Option**, tap **Tab** to cycle through active tabs, then release **Option** to jump to the selected one.
- **Answer a waiting session.** Enable **Settings → Floating unicorn → Show unicorn**. The firefly marks unread updates. Right-click the unicorn to see **Needs attention** at the top, then select the session.
- **Find a report when you forget which chat it came from.** Type part of its filename in the picker. The file results show matching documents and their project folders. Select a file and press **Return** to open it.
- **Start fresh.** In the picker, press **Shift-Return** to start a new conversation in the selected session’s folder, or **⌘N** to start in a new dated folder.

Requires macOS 14 or later, Terminal.app, and at least one installed command,
`claude` or `codex`. The native app and the `ccs` terminal picker share the same session history.

## Install

Download the [signed, notarized universal DMG](https://github.com/alexamber/ccs/releases/download/v1.7.0/CCS-1.7.0-macos-universal.dmg),
drag CCS into Applications, and open it. Choose **Install Command-Line Tool** in
the CCS menu to install the terminal picker too. Both Apple Silicon and Intel
executables are included.

Starting with the 1.3.4 release, CCS checks for signed updates automatically.
The CCS menu includes **Check for Updates…** and **Automatically Check for Updates**.
If you have 1.3.3 or earlier, install an updater-enabled release once through the
DMG or Homebrew. Updating the app also updates its bundled CLI.

Or install both the app and CLI with Homebrew:

```sh
brew tap alexamber/ccs https://github.com/alexamber/ccs.git
brew install --cask alexamber/ccs/ccs
```

If the old formula is installed, uninstall it with
`brew uninstall --formula alexamber/ccs/ccs` before installing the cask.

To build from this checkout, with Xcode 15 or newer installed:

```sh
bash scripts/build-app.sh --development
bash scripts/install-native.sh
open ~/Applications/CCS.app
```

This builds a universal Apple Silicon/Intel app plus a DMG and ZIP in `dist/`.
Development artifacts are ad-hoc signed and are not notarized public downloads.
The local installer installs `~/Applications/CCS.app` and links `~/.local/bin/ccs`.
It backs up an existing app and command before replacing them. If needed, add
`export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`.

## Use

Press **Option-Space** to open the native picker. Type to search, use the arrow
keys to select, and press Enter to focus, attach, or resume a session. Click to
select a row or double-click to open it.

| Shortcut | Action |
| --- | --- |
| Option-Tab / Option-Shift-Tab | Cycle active Terminal sessions; release Option to focus |
| Option-Space while open, or Cmd-N | New dated session using the remembered provider |
| Cmd-Shift-N | Choose the provider for new sessions |
| Cmd-1 / Cmd-2 / Cmd-3 | All / Claude / Codex filter |
| Shift-Enter | Start clean using the selected row’s provider and folder |
| Tab / Shift-Tab | Move between controls |
| Control-Tab | Toggle Recent / Folders |
| Cmd-T | Manage the selected session’s topic |
| Space in the file list | Preview the selected file |
| Cmd-Left / Cmd-Right | Change the date range |
| Cmd-R | Refresh |
| Escape | Close, or cancel the large-session dialog |
| Cmd-comma | Settings |
| Cmd-/ or Shortcuts | Show all picker shortcuts |

The popup opens on the screen containing the pointer, follows system appearance,
and refreshes every five seconds while visible. Click outside or press Escape to
dismiss the picker or menu. CCS stays in the menu bar;
launch at login is optional and off by default. Quit CCS to release its shortcut.
If Hammerspoon still has the old CCS shortcut, remove its `require("ccs").start()`
line and reload Hammerspoon, or choose another shortcut in CCS Settings.

macOS requests Automation permission when CCS first controls Terminal. Allow it
in System Settings → Privacy & Security → Automation. Browsing does not require
Terminal automation. Missing commands are reported before creating a dated folder.
Claude resume is disabled when its live status cannot be verified.

## Terminal session labels

Opening or focusing a session through CCS sets its native Terminal tab title to
the saved session topic. Untitled sessions use the folder name; new and fresh
sessions start with the folder name. Titles update on the next CCS open/focus
action, which also replaces any title you set by hand. Naming failures do not
block a successful launch or focus. Browsing, exports, and picker refreshes do
not rename tabs.

Enable Settings → **Floating unicorn → Show unicorn** for persistent access to
active work. Choose **Small**, **Medium** (default), or **Large** beside **Show unicorn**.
The unicorn and its notification firefly scale together. While Terminal is focused, hover over the compact icon to reveal the
selected session's name; moving away collapses it. Tab switches and desktop changes
do not announce names automatically. Click the icon or name to open files for that
identified Terminal session, with its folder, provider, and status. With Google Chrome
in front, click the unicorn to find sessions for the selected local file or localhost
page. A small thought bubble pulses while CCS looks. Matches open a compact list;
an empty lookup briefly shows a minus above the unicorn. Allow Chrome Automation
access when macOS asks. **Open in Terminal** focuses
a verified tab and **Closed sessions** resumes saved work. **Serving this page**
identifies an open session through the listener’s process ancestry, even at `/`.
Local file URLs and recognized Python static-server routes match full report paths.
For other local servers, filename hits are labeled **Possible match**. The expanded selector
takes keyboard focus; clicking away, Escape, or opening a file collapses it.
Moving the pointer away does not close a file selector opened by clicking.
For Terminal files, Chrome report matches, and the right-click session switcher, the
unicorn expands into a card. Click the unicorn again or press Escape to collapse it. The file list fits up to five rows, scrolling for more. The small bubble
remains available across apps and, by default, all desktops. Turn off **Show on
every desktop** to keep it on one Space. Drag the unicorn to move it; CCS remembers
its position and keeps it within a connected display. A monochrome unicorn also
identifies CCS in the menu bar.
**Open session picker…** opens its files in the full picker. The unicorn is off by default and requires CCS to remain
running in the menu bar. It uses the existing Terminal Automation permission;
Accessibility permission is not needed.

Right-click the unicorn (or Control-click), from any app, for active Terminal sessions, ordered
by **Needs attention or unread completion** (purple), **Draft** (ringed dot),
**Working** (yellow), **Ready** (green), and **Status unavailable**, newest
activity first within each group. Claude recency combines known history timestamps
with observed live-state changes. Selecting a row validates and focuses its tab;
it never starts a replacement session. Compact rows show colored status dots and
text labels, with up to twelve sessions visible and scrolling for the rest. Recent
snapshots appear immediately while a fresh read runs; quick reopenings reuse the
same read. Start typing in **Filter active sessions** to match names, folders,
providers, or status words such as “working” or “input.” Down moves into the list;
Return opens the selected session. Escape clears a filter first, then closes the
menu. Filtering preserves the status/recency order. Once you navigate or move into
the list, refreshes update statuses in
place. Use the refresh control to apply a changed order or show newly found rows.

Optional updates use a read-only Codex daemon event connection and managed Claude
hooks. They remain active across apps and desktops. Events update confirmed
sessions without waiting for the full status scan. Five-second status checks remain
as recovery when events are unavailable; these can take longer if a provider is
slow. Neither path enumerates history or scans report folders. Codex reads only
metadata and the latest turn's ID/status, excluding message and tool contents.

Each event appears in a separate speech bubble pointing at the unicorn, with the
event and session name. Each bubble shows for five seconds and pauses while hovered.
A short grasshopper chirp plays once per delivered update. To mute it, turn off
**Settings → Floating unicorn → Play notification sound**.
Pending attention requests appear before queued completions, in arrival order within each group. Clicking the speech bubble opens that session; the icon
keeps its normal behavior. Opening a menu, dragging, or browsing files pauses delivery
instead of dropping notices. Visiting an identified session in foreground Terminal
for one second acknowledges its updates and skips queued notices for it, however you
switched there. Resolved waiting notices are removed; later completions remain.
Opening the active-session list alone does not acknowledge anything. A firefly with
a bright yellow tail perches on the unicorn launcher's lower-left rim while updates are unread.
Right-click the unicorn to review them. Attention status remains until the provider resolves it,
even after its notification has been read.

**Finished working** reports a completed turn or an observed working-to-idle
transition when turn metadata is unavailable. It does not guarantee task success.
Startup and unchanged states stay quiet. Unknown or unconfirmed tabs cannot
produce reliable conversation-specific notifications or acknowledgments.

Settings independently control attention and completion updates, the text bubble,
the sound, and the wiggle. Reduce Motion suppresses the wiggle. Turning off both update types
mutes alerts and clears queued notices while live status continues to update.
Turning alerts back on does not replay changes observed while muted. Disable the
unicorn to stop automatic status checks and event listening.
CCS adds only its own command hooks to Claude's settings and removes those hooks
when the Claude provider or the unicorn is disabled, preserving other hooks and
settings. Hook payloads contain only session identity, folder, event, and time;
they never forward messages or tool inputs. Existing Claude sessions may need to
reload hook configuration. CCS presents these alerts locally without requesting
macOS notification permission.

While enabled, CCS checks the selected tab about every quarter-second only while
Terminal is frontmost. It reuses session metadata for up to ten seconds, with
a fresh process check on each tab/topic change and a metadata refresh on a miss.
Unmatched tabs are retried at five-second intervals while Terminal is frontmost.
Unknown or ambiguous tabs produce no popup. Claude sessions can be started outside
CCS. Codex labels require a recognized interactive client and exactly one live
conversation matching its folder and native tab title. If the client was launched
with `resume ID`, that ID must agree too; launch arguments alone are not proof of
the current conversation. Sessions selected through `codex resume` without an ID
use the same title and folder checks. Renamed tabs, conflicting IDs, unsupported launch options,
or unavailable metadata can prevent a label. Switching quickly can skip intermediate
tabs. Popups never rename tabs or open a session.

**Option-Tab** opens the same Active sessions menu as right-clicking the unicorn.
Hold Option and tap Tab to advance through the visible rows. Add Shift to go
backward, release Option to focus the highlighted tab, or press Escape to cancel.
From Terminal, the first press advances from the current tab. In an already-open
menu it advances from the highlighted row and respects the search filter.
If the unicorn is hidden, the menu opens from the CCS menu bar icon.

The menu groups sessions by activity and keeps their order stable while you cycle.
The status dot shows activity. Below the session name, Uni shows the topic and folder path, or just the path for an unfiled session. Type a topic name to filter the list.
Recognized Codex clients with unconfirmed conversations appear as **Codex tab** followed by the terminal tab title when available.
Selecting one focuses the existing client and preserves its title. CCS verifies
the selected tab before focusing it. Option-Space opens the full picker with files.

When the full picker or Active sessions list is visible, CCS checks the visible
prompt area of confirmed Apple Terminal tabs. A thin ring in the activity dot’s color means the
rendered prompt looks nonempty. Prompt suggestions and custom terminal layouts
can affect detection. The helper returns tab matches and discards the screen
text. Type **draft** in the Active sessions filter to find marked rows.

## Nearby reports and documents

The picker opens on **All sessions**, with topics on the left, conversations in the center and files on the right. One search field searches all three. Select a topic to browse its sessions across dates and its shared files. Press Return on an exact topic name to open it. Leaving the topic restores the prior search. The **New session** button and ⌘N start a conversation in the current scope. Pressing the picker hotkey twice still starts a quick dated session.

Click a file to select it. Press Space or click its eye for Quick Look. Left and Right inside the preview step through the displayed results. Escape returns to the last inspected file. Double-click or press Return in the list to open a file externally. The folder icon opens Finder, and the scope switch beside the file heading changes between a session’s own files and topic or search results.

Cross-folder results include all session dates and respect the provider filter.
From a session row, Left focuses Topics and Right focuses Files. In Topics, Up and Down immediately show the highlighted topic’s sessions and files. Right moves focus into the session list. When only files match, Down enters them and Return opens
the selected file. ⌘F returns to the main search. Selecting another session
restores its folder’s files and keeps the session query.
Use ⌘R to refresh discovery. Document contents are not searched.

The same query finds sessions that referenced a document. Type a partial path
such as `reports/quarter`, a filename fragment such as `quarter`, or paste a
local file URL. Ordinary session results appear first. Additional matching
sessions appear below them across all dates for the selected providers. Each
matching row shows the operation and path. Hover to see additional paths.
Return on a session focuses or resumes the conversation. Right enters the file
list, where Return opens the selected document.

CCS reads saved Claude transcripts and Codex turn history on demand. It records
successful file operations and path mentions, including references to files
that have since moved or disappeared. Scripts that omit their output paths
can leave no searchable evidence. The first search progressively checks history.
Unchanged sessions reuse a local path-and-operation cache in
`~/.cache/ccs/report-references-v1/`. The footer reports incomplete reads.

Cross-folder discovery runs only during an explicit search, one folder at a time,
and stops when the picker closes or its scope changes. Typing reuses discovered
metadata. Existing protected-folder and scan limits still apply; skipped/limited
folders are indicated. Each search holds at most 10,000 discovered files and shows
up to 200 matches, with a notice when results are limited.

Files are discovered automatically in the session folder and two levels of
subfolders. HTML, PDF, Markdown, text, Office documents, and CSV are supported.
Recent files, report-like names, and files opened through CCS rank higher.
Sessions in the same folder share the list; it does not claim which session wrote
a file. Updates to a report keep the same path and open its latest contents.

Discovery skips hidden folders, symlinks, app packages, common source/build/cache
folders, and housekeeping files such as README and AGENTS. Scans are bounded and
run only when a file list is requested or visible; the visible list refreshes
about every five seconds. CCS reads file metadata, not document contents. Opening
history is stored locally in `~/.cache/ccs/artifact-usage-v1.json`. Folder discovery stays within the session folder.

Automatic discovery does not scan the home directory or its parent directories,
privacy-protected folders (Desktop, Documents, Downloads, Library, Pictures, Music,
Movies), system folders, or external/network volumes. These roots are rejected
before enumeration; protected subdirectories are skipped before metadata reads.
This avoids discovery-triggered access prompts for these known locations; custom
mounts and other macOS-protected locations may still require permission. Reports in ordinary
project folders, such as `~/git` and `~/ccs-sessions`, remain available.

Terminal's profile controls whether process names accompany a custom title.
To display just the title, turn off **Show other items when there is a custom
title** under Terminal → Settings → Profiles → Tab.

## Session topics

Click the tag on a session row or press **⌘T** to find or create a topic in the attached chooser. When the session has a recorded write to an artifact in exactly one topic, **File in [topic]** offers one-click filing. CCS ignores file mentions, reads and edits to the shared topic brief when suggesting a topic. The footer offers **Undo** after filing. The tag on an assigned session offers **Remove from topic** or **Undo filing**. In Uni’s expanded card, click the tag button beside the folder path or press **⌘T** to open the chooser. A suggested topic appears first when available. For a filed session, the same button shows the topic name and offers actions to open it or undo filing.

Click a topic in the **Topics** column or its name on a session row to browse its conversations across dates and its files. **Shift-Return** starts a fresh chat inside the topic. **Esc** returns to the previous search.

New topics default to `~/ccs-topics/<name>/`. Choose **Settings → Sessions → Topics folder** to select a parent folder. CCS discovers its immediate visible directories on refresh. Browsing leaves those folders untouched. Starting or filing a session there adds any missing topic instruction files and brief. Only the chosen root supplies topics. A session in a topic folder or any of its subfolders belongs to that topic automatically, unless you explicitly remove it. Explicit filings connect sessions working elsewhere. A dedicated dated workspace created by this version of CCS moves into the topic, with its files and folder name intact. Repository conversations, shared workspaces and older unmarked folders join in place. CCS remembers the provider and conversation ID. The original conversation remains available for resume. **Undo filing** reverses an explicit assignment and can move a dedicated workspace back.

The topic starts with a short `BRIEF.md`. Put settled decisions, conventions and paths to shared outputs there. Fresh topic sessions start beside it. The filing command returns the brief, CCS-launched Claude quick sessions have a prompt hook, and live Codex filing supplies the brief through the shared server. A previously open Claude session launched outside CCS can read it with `ccs topic context`.

```sh
ccs topic join "Field notes"                 # from the current agent conversation
ccs topic show "Field notes"
ccs topic start "Field notes" codex
ccs topic undo claude:SESSION_ID
```

CCS installs the Topics skill for Claude Code and Codex on first launch and refreshes it when the updated app opens. Installing the CLI, opening the terminal picker, or starting a dated chat with the CLI also syncs the skill. You can ask “file this conversation under Field notes.” CCS preserves local edits. Run `ccs topic install-skill` for a manual check or repair. The picker selection or the chat request authorizes the filing. Busy sessions wait for the turn to finish. For a live Claude move CCS needs an identifiable empty prompt in Apple Terminal. A draft, a provider trust prompt or another terminal can delay completion. Codex live moves require a reachable shared app-server with directory-update support. Physical moves use a same-volume rename. The picker reports pending filings and errors.

## Choose providers

On first launch CCS detects commands on your shell PATH. A Codex-only installation
starts in Codex mode; a Claude-only installation starts in Claude mode. With both
installed, both are enabled. Settings → **Providers** lets you enable Claude,
Codex, or both. Explicit choices are saved and are not changed when another tool
is installed later. Restart CCS after changing shell PATH.

With one provider enabled, the provider filter is hidden and new sessions use
that provider. With both enabled, the picker has an **All / Claude / Codex**
filter and a **New: Claude / Codex** selector. Filtering the list does not change
the new-session provider. The selector and Settings → **New sessions** share the
same preference. Shift-Enter always uses the selected row’s provider.

Two distinct Option-Space presses register immediately, including rapid taps.
Holding the shortcut suppresses auto-repeat. Further presses are ignored while a
new-session launch is already pending.

Codex history uses the local app-server metadata API. Main CLI/editor/app-server
conversations appear; archived chats and subagents are hidden. Search covers the
title, folder and opening prompt. Unknown prompt counts and dollar totals are
omitted. Integration was verified with Codex CLI 0.167.0.

When available, CCS reads live status from the existing local Codex daemon. If it
can only read saved metadata, rows show unknown live status. Enter focuses a
matched live Terminal tab or resumes a conversation confirmed as saved. An idle
conversation may stay loaded after its tab closes: CCS can reopen it after a
successful tab scan finds neither a matching tab nor an unidentified Codex client.
Working conversations, ambiguous tabs, and failed status checks still block an
automatic reopen. Use Option-Tab for an unconfirmed open client, or
resume it directly in Codex. A new view does not submit a prompt. Codex desktop-window focus
is outside this release. CCS never resumes threads or starts model turns merely
to list history. See the [official app-server documentation](https://learn.chatgpt.com/docs/app-server).

In the native picker, colored dots require a confirmed open Terminal tab. A hollow
circle means no tab was confirmed; a question mark means tab status is unavailable.
Native session indicators use yellow for working and purple for a session that needs
attention. A completion observed by the activity monitor also stays purple until
you view that session for one second. A ready session then shows green. The open unicorn session menu receives status changes as they arrive,
without moving rows while you are interacting with it.
The picker checks tabs during its five-second refresh while open, and checks
again when opening a conversation. Codex’s loaded status alone never turns a
native picker row green.

Choose **Settings → Picker → Default terminal** to select the terminal for new
windows from the app or CLI. **Automatic** uses the first installed supported
terminal. CCS currently supports Apple Terminal. Opening an existing session
switches to the terminal pane that owns it.

## Terminal CLI

A download includes the CLI inside the app. Choose **Install Command-Line Tool**
in CCS's menu to install it into `~/.local/bin`. Homebrew installations link the
command into Homebrew's `bin` directory.

```sh
ccs                    # terminal folder tree, last 7 days
ccs --recent           # newest first
ccs --days 0           # all saved sessions
ccs --watch            # stay open; refresh every 5 seconds
ccs --watch 10 --recent
ccs --days 30 --list    # plain text
ccs --json             # compatible Claude-only JSON
ccs --provider all --json    # combined JSON with provider and qualified key
ccs --provider codex         # Codex terminal picker
ccs --provider claude --list # one-command override of saved providers
ccs --gui              # show the native popup
ccs --new              # remembered provider, new dated folder
ccs --provider codex --new   # one Codex launch; keeps your app preferences
ccs --activate ID      # focus, attach, or resume
ccs --activate ID --fresh
ccs --activate codex:ID # provider-qualified ID avoids ambiguity
```

| Terminal key | Action |
| --- | --- |
| Up / Down, Page Up / Page Down, Home / End | Select a session |
| Enter | Focus, attach, or resume |
| Ctrl-O | Start clean in the selected folder |
| Ctrl-T | New dated session with the displayed new-session provider |
| Ctrl-F | Cycle provider filter |
| Ctrl-B | Change the remembered new-session provider |
| Tab | Toggle folders / recent |
| Left / Right | Change date range |
| Type / Backspace / Escape | Search / delete / clear |
| Ctrl-R / Ctrl-C | Refresh / quit |

`--provider` overrides saved providers for terminal queries and launches without
changing app preferences. With `--gui`, it selects the popup’s saved filter; that
provider must be enabled in Settings → Providers. Bare
`--json` keeps its original Claude-only fields, including explicit nulls and no
provider field. Combined JSON adds `provider` and `key` (`codex:ID` / `claude:ID`);
unavailable Codex counts and costs are null. An ID shared by both providers must
be qualified when activating it. Incomplete history exports fail explicitly.

Green means idle, orange means another live status, a hollow circle means saved,
and a question mark means live status is unavailable. For Codex, saved status
describes the connected daemon, not every possible client. Closed Claude sessions with at
least 20 prompts or $20 recorded cost offer **Start clean here** or **Resume**.
Recorded cost is saved metadata, not a subscription bill or a price prediction.
Explicit CLI actions do not show that confirmation dialog.

## New sessions and settings

New sessions use folders such as `~/ccs-sessions/2026-11-08-1`. The counter is
locked across concurrent launches and retains its high-water mark after cleanup.
Choose another base folder in Settings, or override it in your shell:

```sh
export CCS_NEW_DIR=~/mind/ccs
```

Restart CCS after changing shell settings. CCS reads PATH, `CCS_NEW_DIR`, and
`CODEX_HOME` from your login shell at startup. Settings are shared with the CLI in
`~/.config/ccs/settings.json`.

When Claude or Codex exits, the bundled CLI removes the folder only if it is empty, no
saved session names it, and no process is using it. Another launch also checks
abandoned folders older than five minutes. Cleanup keeps symlinks, other folder
names, nonempty folders, saved-session folders, and folders whose safety cannot
be verified. Cleanup checks saved folders from both providers, including archived
Codex chats and subagents, even when hidden from the picker. If a required history
source is unavailable, folders are kept. Cleanup uses a fresh process snapshot;
macOS cannot atomically prevent an unrelated process entering a folder between
that check and removal. Disable cleanup in Settings if you need to retain all folders.

Claude transcripts remain under `~/.claude/projects`; Codex retains its own data
under `CODEX_HOME` (normally `~/.codex`). The Claude metadata cache in
`~/.cache/ccs/index-v1.json` contains titles, recaps, and prompt excerpts, with
private file permissions. It may be deleted to rebuild it. Session data is not
uploaded by CCS.

## Distribution

The alternative source Homebrew formula builds the native app and CLI locally:

```sh
brew tap alexamber/ccs https://github.com/alexamber/ccs.git
brew install --HEAD alexamber/ccs/ccs
```

The source formula requires Xcode. The release cask installs both the app and CLI
from the signed universal DMG without a compiler dependency. Its checksum is
generated from the notarized artifact.

See [release and signing instructions](docs/releasing.md) and the
[architecture guide](docs/architecture.md). CCS uses direct distribution to retain
Terminal integration and process-aware cleanup. There is an optional HTTPS
tip-link slot in the build; no payment page
or paid features are configured.

## Development

```sh
swift test
bash scripts/build-app.sh --development
python3 scripts/check-native.py build/CCS.app/Contents/MacOS/ccs
```

The developer-only smoke script checks the packaged CLI, installation, cleanup
with a real process, and terminal interaction. Python is used only for this test
harness. The retired Python/Hammerspoon implementation and sandbox experiment
are available in Git history.

[MIT license](LICENSE).
