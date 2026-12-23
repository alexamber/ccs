# Architecture

CCS has two native executables and one shared engine. Swift Package Manager
defines the build in `Package.swift`; macOS 14 is the minimum supported version.

| Component | Responsibility |
| --- | --- |
| `Sources/CCSCore` | Session indexing, live status, Terminal activation, dated folders, settings, app discovery and CLI installation |
| `Sources/CCSApp` | AppKit workspace, SwiftTerm terminals, file previews, picker, Settings, menu bar and shortcuts |
| `Sources/CCSAskUni` | Selection capture, Ask composer, provider requests, local history and topic exports |
| `Sources/CCSCLI` | Argument parsing, text/JSON commands and terminal picker |
| `Sources/CTerminal` | Small ncurses bridge for terminal input and drawing |
| `macOS` | Bundle metadata, app and CLI entitlements, and icon generator |
| `Tests/CCSCoreTests` | Shared-engine regression and safety tests |
| `Tests/CCSAppTests` | Native focus routing, palette, workspace and foreground responsiveness tests |
| `Tests/CCSAskUniTests` | Capture, request routing, provider protocols, retention and topic exports |
| `scripts/check-native.py` | Developer-only packaged CLI and real PTY integration checks |
| `scripts` | Build, signing, notarization, local installation and cask generation |
| `Casks` / `Formula` | Download installation / optional local source build |

The app uses separate serial queues and service instances for foreground actions
and history refreshes. Each queue owns its RPC connection; UI callbacks return to
the main queue. Abandoned-folder cleanup runs in a separate CLI helper. The CLI calls the same core directly. Both use the same settings
and metadata cache; neither executable depends on Hammerspoon or Python.

A normal workspace launch defers picker history until it is needed. Login and
provider-specific launches can start a refresh immediately. The picker retains
its latest snapshot in memory.
Reopening immediately displays searchable rows while refreshing in the background;
closing the picker does not discard an in-flight result. Provider changes invalidate
older requests. No periodic history refresh runs while hidden, and activation still checks
current session state before opening it. The first load after launch may take longer.

`SessionFilters` owns the provider, date, grouping and open-session controls
for both pickers. Each picker has its own transient state. Provider selection
goes through the shared settings store. `SessionEmptyState` derives a recovery
action from the active restrictions and installed commands. The first launch
can go directly to provider setup without an extra setup window.

Claude session metadata comes from local transcripts. Live status is refreshed
from `claude agents --json`, including immediately before activation. An unknown
live state prevents Claude resume. Existing Terminal tabs are matched by process TTY;
commands are passed as quoted arguments to AppleScript rather than interpolated
into AppleScript source.

## Search and Ask Uni

`Popup` owns the shared AppKit panel. `UniController` hosts the SwiftUI
composer and Ask settings. The Search shortcut snapshots a local terminal
selection before focus changes and defers external selection reads until Ask.
A launcher click can check for selected text while showing Search. An explicit
Ask can use the optional Google Docs Copy fallback. Region capture uses
ScreenCaptureKit and local text recognition.

`Workspace` uses the same `UniPlan` for the composer’s destination label and
submission. In Auto, `InstructionIntent` recognizes a small set of bounded
edits, translations and summaries. The instruction controls routing. The
selection is reference material. Uncertain requests, HTML output and explicit
web searches go to Workspace. Routing runs locally before any provider call.

Quick asks and requests marked Temporary run inline with restricted tools
and provider session persistence disabled. `Archive` keeps owner-only snapshots
and local briefs under `~/Library/Application Support/Ask Uni`. Quick asks
expire after seven days by default. Temporary conversations stay in memory
until explicitly saved.

For workspace requests, `TerminalAsk` carries the provider, instruction,
selection and any screenshot to the app. `ReportSessionStore` starts a normal
interactive Claude or Codex terminal in the background. The provider owns the turn,
tool permissions, approvals and transcript from the start. The regular CCS
session list and activity notifications track it. A first workspace request
from a quick conversation includes its earlier text. Later turns continue
in the same terminal.

CCS keeps user content out of command arguments. Claude reads the request
from a private file. CCS supplies context directly to new Codex threads and
can use a private file when resuming older requests. Staged text and screenshots
live in the private session folder for the terminal’s lifetime. The provider
may retain them in its own transcript.

`PaletteHistorySearch` combines provider sessions with a snapshot of local
Ask history, moving large searches off the main thread. A workspace Ask
records the request and a link to the native session. `PaletteRow` merges
results by provider and session ID. Opening the link focuses or resumes
that same conversation. `UniSessionVisibility` still recognizes the
`.ccs-asks-only` marker on older saved Asks.

## Embedded sessions

`WorkspaceLaunch` resolves MCP shell exports on the engine queue for new
embedded processes and saved-session resumes. It checks user-scoped
`mcpServers` in Claude’s personal JSON file. For Codex it intersects references
in the personal `config.toml` with enabled local variables reported by
`codex mcp list --json` outside the project. Project files and plugins cannot
add names automatically. Users can authorize extra names per provider.

`MCPShellVariables` asks the login shell in the home directory for the missing
exports. Startup output, config contents and values stay out of logs and
preferences. Only `Prepared.terminalEnvironment` gets these additions. Cleanup,
history, inline Asks and the app’s shared environment receive no additions.
An unavailable configuration or failed lookup leaves the base environment
intact. A live Claude job or shared Codex server already owns its environment.

`ReportDeskRegistry` coordinates windows. `ReportSessionStore` owns the running
clients and reserves provider and session IDs during launch. Closing a window
detaches the view. Ending a session stops its client and records the session
in recently closed history. `WorkspaceSessionHistory` stores identifiers and
focus order across launches. Review comments for stable provider IDs persist
locally and reopen unchecked. Other sessions keep comments in memory.

`WorkspaceSessionCatalog` indexes each history snapshot by provider and
session ID. It groups saved, external and embedded sessions using current
ownership, topic and file references. `ReportSessionPicker` handles presentation
and reuses saved rows across activity changes. The path index in `ReportSearch`
is independent of the query string, so editing the query reuses prior work.

`ReportEmbeddedTerminal` owns a SwiftTerm PTY. The first window attachment
attempts Metal rendering and falls back to Core Graphics. Full-screen changes
preserve that choice.

`WorkspaceHeader` groups Topic, the filename and Session in the title bar.
The filename reveals the document in Files. A separate pane button toggles
the document without changing the sidebar. The
session icon and title share one button. `WorkspacePane` defines the four
commands used by the Workspace menu and keyboard shortcuts.
`ReportDesk` keeps terminal ownership independent of visibility. Its hidden
terminal stays mounted and receives no focus or pasted files. `ReportDivider`
expands a lone document to fill the window. `WorkspaceSessionPane` places
Sessions beside Terminal when their combined area is at least 740 points wide,
and below otherwise. Explicitly opening Sessions keeps it visible across
selections. A quick switch with Option-Space returns to the previous layout.
Switching to another session detaches the previous view.

The [local SwiftTerm package](../Vendor/SwiftTerm/README.md)
classifies changed rows and applies transcript colors when it batches glyphs for
both renderers. The PTY keeps its original attributes. Only the prompt icon and
grid alignment wait for scrolling to settle. At a live
inline prompt, CCS aligns the final occupied row with the footer without changing
the PTY dimensions. Embedded Codex starts in its alternate screen by default
so it can group running commands and fold completed activity. Codex handles
scroll events in that mode. The Scrollback setting selects inline mode instead.
Both choices apply only to new or resumed internal clients.

The milestone strip overlays the live terminal without changing its size.
The hover area extends past the clickable strip. Native scrollbars and
split dividers retain their mouse targets. CCS reuses the marks until output
or layout changes. In the normal buffer it copies unwrapped rows starting
with a prompt or reply marker and jumps directly to a retained row.
In a mouse-tracked alternate screen the provider owns scrolling. CCS estimates
the distance from visible messages and sends a bounded group of wheel reports
in one write. It checks the next viewport and adjusts for overshoot. Dragging
updates a single target. Moving off the strip leaves a click in progress,
while manual input, focus loss and session changes cancel the jump.
See [measurements](workspace-performance.md).

`WorkspaceBrowser` switches between Topics and Files. Files shows the session
directory tree with optional shortcuts above it. `WorkspacePins` stores explicit
pins per topic or unfiled workspace folder in local defaults. It imports kept
files and previous automatic preview exclusions from `workspace.artifacts.v1`
once. Opening a file, reviewing it and discovering assistant links leave the
pin list unchanged. Only a session with no saved choice can get an automatic
output preview from a file both linked and changed in that conversation.
A temporary session inspection keeps its pin scope and preview separate from
the active terminal and its reading history.
`WorkspaceFileSearch` searches visible names immediately, then builds a bounded,
temporary index of names and relative paths on a serial queue. Changing the
root, refreshing or closing the pane invalidates the index. Revealing a
match expands its parent folders in the regular tree.
HTML and Markdown open rendered, with a shared Preview / Source control.
Open as Source routes HTML directly to the text reader without loading WebKit.
The file viewer reads large text in pages. `TopicReadingHistory` stores a relative
document path, display mode, visibility and optional reading position per topic.
The reader compares the saved file metadata with the open descriptor before
restoring a section and character offset. The bookmark holds no document text.
Each running session owns its review
notes. Only checked notes enter the next eligible prompt, via bracketed paste.

## External terminals

Both executables route external terminal operations through `TerminalRegistry`. To support
another macOS terminal, implement `TerminalAdapter` and register it in
`TerminalRegistry.system`. Launch Services discovers installed registered apps by
bundle ID. Registration order determines the automatic launch preference. An
explicit preference is saved by bundle ID. If the chosen terminal is missing,
the launch fails with a message directing the user to Settings.

An adapter provides a complete list of local panes, the selected TTY, the
frontmost pane and its window bounds, and operations to focus a pane or launch a
command. Each snapshot carries its terminal bundle ID, native pane ID and local
TTY. CCS shares one process snapshot across terminals to match conversations.
Option-Tab captures the originating terminal before its chooser takes focus.
Selecting a target revalidates its owner, pane, TTY and conversation or process.
An incomplete inventory blocks automatic resume of an already loaded conversation.

Launch/focus scripts set the selected tab's custom title only when it differs.
The title is a separate argument, and a local AppleScript error handler keeps
cosmetic failures from failing the action. There is no title-ownership cache.

The optional Terminal session popup has a quarter-second timer only while Terminal
is frontmost. A dedicated queue reads the front tab's tty and window bounds with
a bounded AppleScript call. A changed tty or normalized topic title triggers history collection and
process matching on the existing history lane. A full history snapshot can be
reused for ten seconds, with fresh process inspection and a metadata refresh on
a miss. Unmatched tabs retry after five seconds; activity spinners do not trigger
metadata loads. Ambiguous matches are discarded. The last observed tab/topic
survives app deactivation, so returning to the same context restores only the
compact icon. Native Space-change notifications collapse the panel in place.
Tab switches and desktop returns never announce names; only hover reveals them.
Reapplying unchanged popup settings does not reset this identity.
Codex labels require one recognized interactive client on the tty and exactly one
live conversation matching its folder and native title. A launch `resume ID` must
agree with that match; it cannot resolve ambiguous titles or prove current identity.
Remote clients can receive labels only when connected to the local metadata socket.
This remains a conservative heuristic, not a provider-owned tty/thread mapping.
There is at most one tab read and one metadata lookup in flight; generation checks
discard results after a tab/app switch or settings change. A nonactivating
panel stays as a compact persistent unicorn. Hovering it for 120 ms reveals the
name without keyboard focus or file discovery; leaving collapses it immediately.
A click toggles the shared palette. A double-click focuses the first active
session or opens Search if the list is empty. The context menu offers
**Session Files…** for an identified Terminal session. Losing keyboard focus
collapses the file selector. All phases retain the same
saved draggable anchor (initially near the upper-right of the display). A nonblocking 180 ms AppKit animation interpolates
the frame and corner radius; interrupted transitions begin from the current frame.
The unicorn mark remains visible throughout. The expanded selector fits up to five
file rows and scrolls beyond that. PNG assets use SwiftPM resources in development
and are copied into the signed app's Resources directory when packaging. The menu
bar uses a monochrome template; the bubble uses the color artwork. The feature defaults off and
uses the existing Apple-events permission, with no Accessibility observer.

`SessionActivityCoordinator` owns activity delivery, transition tracking, unread
notices, acknowledgement, and the notification timer. Provider adapters remain
separate: Codex events and Claude hooks feed the same event/poll reconciliation
used by five-second recovery reads. AppDelegate connects native UI callbacks;
the coordinator delivers status and finished-state changes to the overview and session picker.
Alert preferences filter delivery without stopping monitoring or resetting its
baseline. Muting clears queued notices, and unmuting does not replay observed
changes. Disabling the unicorn or changing providers invalidates pending reads
and resets notification state. Combined-flow tests exercise this coordination
through the same interface used by AppDelegate, including delayed polling,
muted transitions, direct Terminal acknowledgement, and provider changes. Events
for unidentified tabs request an identity refresh; they never replay over a newer
status snapshot. Once identified, events are delivered immediately and protect
against older in-flight polling results.

`ArtifactIndex` discovers documents from file metadata within the selected folder
and two subdirectory levels, excluding symlinks, hidden files, packages, common
source/build/cache directories, and housekeeping documents. Each scan stops after
2,500 entries or one second between enumeration steps, and retains up to 100 files.
`ArtifactService` serializes discovery and a local usage ledger, with a five-second,
32-folder cache. Discovery reads metadata without a filesystem watcher.
`ArtifactSearch` coordinates progressive cross-folder filename and path
discovery. With content search enabled, queries of at least two non-space
characters can also match text in discovered local documents.
`ArtifactContentIndex` extracts text on a serial queue and caches it in memory.
It skips cloud placeholders, files over 8 MiB and PDFs that disallow copying.
Search covers up to 512 KiB of text per file and the first 80 PDF pages.
Query edits reuse discovered metadata and cached text. Changes to the search
scope and dismissal invalidate pending results. The search is bounded to
10,000 discovered files and 200 displayed matches, with partial-result notices.
The browser preserves row positions once the user interacts with search results.

`ArtifactBrowser` shares the list and default-app opening behavior between the
picker sidebar and expanded bubble selector. Selection loads are debounced and
generation-checked; hidden views cancel pending results. Expanded selectors refresh
every five seconds; collapsing or hiding stops that timer. Successful opens update a
bounded local usage ledger, which gives frequently used reports a ranking boost.
Home roots and their ancestors, privacy-protected user folders, system roots,
and mounted/network volumes are rejected before enumeration. The same check runs
after canonicalization; enumeration does not prefetch resource metadata, and
protected child names are skipped before requesting their properties. A readability
check alone is not sufficient to prevent macOS folder-access prompts.

Option-Tab and Option-Shift-Tab have distinct Carbon hotkey IDs. They navigate
the `SessionOverview` popover. The unicorn’s double-click action uses the
same active-session ordering. An on-demand activity refresh also works when the unicorn is disabled.
Before opening the popover, CCS captures the foreground terminal. A dedicated
queue reads its selected TTY and the snapshot maps that TTY to a row, including
alternate viewers of the same conversation. The menu accumulates key presses
until the origin and rows are ready. A gesture in an open menu starts from its
highlight and preserves its filter. Dismissal invalidates pending callbacks.

The menu skips unavailable rows and checks for Option release every 25 ms during
a gesture. On focus, the terminal adapter revalidates the pane and the service
checks the current process and conversation. Apple Terminal inventories include
window IDs so a confirmed target can be addressed by window and TTY using Apple
events. A completed switch requires Terminal to be active, its target window to
be visible, and its front tab to have the expected TTY. During a Space change
the adapter can recheck the session identity and raise its window once more.
A moved tab can be rediscovered in a fresh inventory. The full picker
also retains confirmed pane references and checks live Codex identities before
using them. It falls back to its normal activation flow for stale references.

Unconfirmed interactive Codex clients are represented by tty and PID, without
conversation metadata. Focusing these rows checks that the same recognized process
still owns the tty, preserves the native title, and requires no metadata connection.
Confirmed Codex targets also recheck their process identity before focus.
The regular picker refuses to open an additional viewer for an unmatched live
conversation or unknown live state; only authoritatively saved history can resume.
Confirmed conversations are deduplicated by provider and ID. Unconfirmed clients
remain separate because their conversation identity is unknown.

Codex history comes from read-only `thread/list` and `thread/read` requests.
`CodexRPCConnection` uses WebSocket framing over the existing daemon’s local Unix
socket, with an owned JSONL metadata process as a fallback. It opens no listening
TCP port. The fallback cannot establish global live state. Metadata reads never
call thread/resume, start turns, or approve server requests. Frames, waits and
pagination are bounded; incomplete metadata cannot authorize folder cleanup.

Session selection uses provider-qualified keys. Existing Claude JSON remains
compatible; explicit combined exports include provider identity and nulls for
unavailable Codex statistics. Settings auto-detect providers until the first
successful setup, then retain explicit enabled-provider and new-provider choices.
The app observes preference changes through distributed notifications. Open terminal
pickers reload saved preferences once a second; an explicit `--provider` keeps its
query scope while new-session preferences continue to update.

New folders use a cross-process lock and a persistent daily high-water counter.
Cleanup requires an empty, correctly named, nonsymlink folder, a complete saved
session index (including cached completeness), and a fresh process working-directory
check after metadata reads. Final identity, age and emptiness checks run under a
nonblocking allocation lock. Unknown state
keeps the folder. Physical paths handle macOS filesystem aliases consistently.

`AppInstallation` centralizes bundle discovery and product metadata;
`CLIInstaller` owns backup, installation and PATH status. Settings and the local
installer use the same implementation. `macOS/Info.plist` is the version source.

`TransientUIDismissal` closes the picker and status menu on outside clicks and
application switches. Outside clicks retain their normal delivery and focus.
Native menu tracking and modal confirmation sheets retain AppKit's behavior.
The Carbon shortcut tracks press/release events rather than suppressing quick
presses with a timer; held-key repeats do not launch repeated sessions.

Releases use Developer ID signing, hardened runtime, notarization and stapling.
Both executables have the Apple events entitlement. Only the app has the audio
input entitlement for voice sessions in embedded terminals. Direct distribution retains the Terminal/process
integration tested during the App Store feasibility investigation. The retired
Python/Hammerspoon implementation and sandbox probe are preserved in Git history.
