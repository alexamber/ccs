# CCS

CCS brings Claude Code and Codex together on macOS. Press **Option-Space**
to search conversations, topics and files. Press **Return** to focus an open
session or resume a saved one.

Select text and press **Option-Shift-Space** to ask a question in Uni.
Review the attachment, add an instruction and press **Return** to send it.
Uni answers short text tasks in the palette. Other questions start a regular
Claude or Codex session in the CCS workspace.

Read [what’s new in CCS 2.6](docs/release-notes-2.6.0.md).
Choose **Check for Updates** in CCS to upgrade.

## Common uses

- **Resume yesterday’s work.** Search by topic or project folder and press **Return** to focus the existing workspace or Apple Terminal tab, or reopen a saved session.
- **Switch between running sessions.** Hold **Option**, tap **Tab** to cycle through active sessions, then release **Option** to jump to the selected one.
- **Answer a waiting session.** Press **Option-Tab** to see **Needs attention** at the top. With **Settings → Floating unicorn → Show unicorn** enabled, the firefly marks unread updates.
- **Investigate a message.** Select it in Slack, press **Option-Shift-Space**, add a question and press **Return**. Use **Shift-Option-4** for a screenshot.
- **Find a report when you forget which chat it came from.** Press **Option-Space** and type `file:` followed by part of the filename or a phrase from the report. Select a file and press **Return** to open it.
- **Start fresh.** Press **⌘N** in the palette for a new question. For a full session in a dated folder, press **Option-Space** twice. Press **Shift-Return** on a session to reuse its folder and provider.

Requires macOS 14 or later, Terminal.app, and at least one installed command,
`claude` or `codex`. The native app and the `ccs` terminal picker share provider session history. The palette also includes local Uni history.

## Install

Download the [signed, notarized universal DMG](https://github.com/alexamber/ccs/releases/download/v2.6.0/CCS-2.6.0-macos-universal.dmg),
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

To build from this checkout, with Xcode 26 or newer installed:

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

Press **Option-Space** to toggle Search. Press it twice quickly to start and
focus a new dated session, even when browsing a topic. **⌘K** in
the workspace still opens the **Sessions** pane.

Click the floating unicorn, its docked icon or the CCS menu bar icon to open
Search. When CCS detects highlighted text, **Ask about selection** opens a
draft with that text attached. Click either icon again to close the palette.
Double-click either icon to focus the first active session in the **⌥Tab**
list. If the list is empty, CCS opens Search.
Right-click or Control-click the floating unicorn for **Ask**, **Search** and **Look**.
Click a bubble or hold the right button, drag to a bubble and release.
Drag away and release to cancel. Use the arrow keys and Return to choose an action from the keyboard.
The eye (**Look**) lets you select a screen area to attach to a question.
Press Escape to dismiss the bubbles. Right-click Uni again while the bubbles
are open or Option-right-click Uni for the full menu, including **Settings…**.
The docked icon and the CCS menu bar icon keep their standard menus. The menu bar also offers **New Dated Session**.

- **All** searches chats, topics and files across dates and enabled providers. Choose a filter or type a prefix such as `chat: rollout`, `ask: timeouts`, `topic: mobile` or `file: launch plan`. Choose **All** to remove a filter while keeping your search words.
- **Asks** shows quick answers and links to sessions started from Uni. Type `ask:` to browse or add words to match questions, selected text and local answers. Press **Return** to reopen the answer or continue in the same workspace session.
- **Chats** searches local Uni history alongside indexed Claude and Codex sessions. A linked provider session appears once.
- **Topics** finds topic names. Press **Return** on a topic to browse its conversations and files.
- **Files** searches known topic and session folders. Press **Space** on a file to preview it.
- **Ask** or **Option-Shift-Space** copies the current search text into a question for review. Typing in Search never sends a question.
- **Browse** or **⌘B** expands the list to show separate topic and file panes, dates and provider filters. Choose **Collapse** or press **⌘B** again to return to the compact list.

New and resumed provider sessions open in CCS by default. To use Terminal.app,
choose **Settings → Picker → Default terminal → Apple Terminal**.
Running sessions keep their original terminal. Requests sent to **Workspace**
from Ask use the embedded CCS terminal.

| Shortcut | Action |
| --- | --- |
| Option-Space | Toggle Search or return to it from Ask |
| Option-Space twice quickly | Start and focus a new dated session |
| Option-Shift-Space | Ask about selected text or the current search |
| Cmd-K in Ask | Return to Search |
| Cmd-K in the workspace | Toggle the Sessions pane |
| Shift-Option-4 | Draw a screen area to attach to a question |
| Option-Tab / Option-Shift-Tab | Cycle active sessions and release Option to focus |
| Cmd-N | Start a new question in the palette |
| Cmd-B | Show or hide topics, files and filters |
| Cmd-Enter from an answer | Open the full provider session or review a local transcript |
| Cmd-Shift-N | Choose the provider for new sessions |
| Cmd-1 / Cmd-2 / Cmd-3 | All / Claude / Codex filter |
| Shift-Enter | Start clean using the selected row’s provider and folder |
| Tab / Shift-Tab | Move between controls |
| Control-Tab | Toggle Recent / Folders |
| Cmd-Shift-O | Toggle Open only in the picker or workspace session list |
| Cmd-T | Manage the selected session’s topic |
| Space in the file list | Preview the selected file |
| Cmd-Left / Cmd-Right | Change the date range |
| Cmd-R | Refresh |
| Escape | Close Search, Ask or Active Sessions. An open preview, editor or dialog closes first |
| Cmd-comma | Settings |
| Cmd-/ or Shortcuts | Show all picker shortcuts |

The palette opens on the screen containing the pointer and follows system
appearance. Click outside to dismiss it. CCS stays in the menu bar.
Launch at login is optional and off by default. Quit CCS to release its shortcuts.
If Hammerspoon still has the old CCS shortcut, remove its `require("ccs").start()`
line and reload Hammerspoon, or choose another shortcut in CCS Settings.

macOS requests Automation permission when CCS first controls Terminal. Allow it
in System Settings → Privacy & Security → Automation. Browsing does not require
Terminal automation. Missing commands are reported before creating a dated folder.
Claude resume is disabled when its live status cannot be verified.

## Ask Uni

Ask Uni is part of CCS. Sign in to your chosen CLI before sending your first
request. CCS follows the new-session provider by default. Change it in
**Settings → Ask → Provider** or choose a provider for a new question.

### Where the answer appears

Check the label beside the provider before you send. With **Destination → Auto**,
CCS picks a destination locally from your instruction.

- **Quick ask** answers in the popup for short edits, translations and summaries. Select a message and choose **Proofread**, **Translate** (to English) or **Summarize**. “Make it shorter” also works as a follow-up.
- **Workspace ↗** starts a regular Claude or Codex session in the background. The popup closes. Find the session in **Sessions** (⌘K in the workspace), **Active Sessions** (⌥Tab) or **Asks**. Continue there for the full result, follow-ups and any approvals.

For example, “Find my Slack action items from the last three days” goes straight
to Workspace. So do **Investigate**, **Draft reply**, HTML requests and anything
CCS can’t identify as a short text task. A workspace follow-up to a quick ask
includes the earlier text. Reattach any images you still need.

Open the provider menu (for example **Codex · Auto**) to set reasoning
effort, output format, public web access or destination. Choose **Workspace**
to start a session even for a short edit. **Temporary** keeps the conversation
in memory and requests a nonpersistent provider run. Change defaults in
**Settings → Ask**.

### Attach context

Press **Option-Shift-Space** to attach selected text or start a blank question.
Drag across text in the focused CCS terminal, then press the shortcut.
CCS attaches the highlighted cells without copying them to the clipboard.
If you open Search first with **Option-Space**, the field stays empty. Choose
**Ask about selection** to use the highlighted cells with your query.
In a terminal that handles mouse input, use **Control-drag** to send a drag
to the running program. Other apps can share text through Accessibility.
The card above the input holds the reference text. Press **Return** for an
explanation or type an instruction. Click the card to review the text or choose
**Use as question** to move it into the empty question field. If the selection is
unavailable, **⇧⌘V** attaches copied text. **⌘V** pastes into the field.

**Google Docs in Chrome** can show a highlight inside a canvas while the
focused control reports no selected text. In that case Ask offers **Copy
from Docs** when it can identify the open document. This uses Chrome’s
Copy command, with the document still active. If the editor or browser
doesn’t expose the selection, press **⌘C** in Docs, open Ask and press
**⇧⌘V**. Follow the document owner’s sharing restrictions.

Automatic Copy is off by default. You can enable it in **Settings → Ask →
Google Docs in Chrome**. Using this fallback lets CCS read the prior
clipboard to restore it. Clipboard managers and Universal Clipboard may
retain the copied text. CCS skips protected or oversized clipboard items
and checks that the original document is still active. It never uses an
unchanged clipboard as an automatic attachment. Opening Search with
**⌥Space** does not trigger Copy. Ask lets you review the attachment before
submission. Sending includes the text in the provider request and saves it
in local history unless you choose **Temporary**.

For a screenshot, press **Shift-Option-4** and draw a rectangle. In Ask,
**⌘I** attaches a UTF-8 text file, Markdown, CSV, JSON, PNG, JPEG or HEIC
image. Add an instruction such as “Draft a reply” or “Make a short HTML brief.”
Use **Shift-Return** for a new line and **Return** to send.

CCS uses Accessibility to read selections in other apps and Screen Recording
to capture a region. Pasting and selecting text in the embedded terminal
work without either permission.

If a switch is on but **Recheck** still shows **Enable**, quit and reopen CCS after saving your work. If the problem persists after switching builds, remove the old CCS entry from the affected list in **System Settings → Privacy & Security**. Use **+** to add the exact app shown by **Show app in Finder**, then enable it. Local builds appear as **CCS Dev** and have separate permissions.

### Continue or stop

Press **Esc** to hide Ask or **⌘K** to return to Search. Work continues
when you close the popup. Type `ask:` to find previous requests. Opening a
result leaves a new capture in its own draft. To move it into a compatible
conversation, highlight the row and choose **Attach selection** (⌘Return)
when available. Review the draft and press **Return** to send.

For an inline answer, use **⇧⌘C** to copy the summary, **⌘O** to open a local
HTML brief or **⌘Return** to review the transcript. Opening a brief or transcript
saves a quick ask. Choose **Keep** before opening a temporary answer as a brief.
Hover over the usage line for available timing, token and cost details.
**Stop** cancels an inline request.

For a workspace session, yellow means working and green means ready. A purple
check marks a result that arrived while you were away. A purple exclamation
mark means the session needs attention. Open it to answer the provider or
stop the task using its usual controls. Check any actions already taken before
retrying. Manage workspace alerts in **Settings → Floating unicorn**.

### Tools and privacy

Set up Slack, Jira, GitHub or other tools in your chosen CLI. Workspace
requests use the provider’s regular permissions and trust checks. A new
session starts in its own Ask folder, so project-specific connections may
be unavailable. The provider may ask you to approve a tool or run it under
an existing rule. Ask for a draft if you only want text.

**⌘G** toggles public web access for the current request. **Auto** lets the
provider decide when to search. **Off** asks the provider to avoid public
searches and uses its built-in restrictions where supported. Other tools
can still use the network. Quick and Temporary asks use restricted tools.

The selected provider receives your submitted question and attachments.
Quick asks stay in local history for seven days by default. Choose **Keep**
or pin one to save it. **Save to topic** can link the whole thread or export
an answer, finding or HTML brief without changing the topic brief.

Uni stores owner-only plaintext history under
`~/Library/Application Support/Ask Uni`. For workspace requests, this includes
the request and a link to the session. CCS may stage request text and images
in private files while the terminal runs. Provider transcripts can retain
these contents. Removing a local Ask leaves provider records and separately
exported files intact. Provider data policies also apply to Quick and
Temporary requests.

## Terminal session labels

When CCS opens or focuses an Apple Terminal tab, it sets the tab title to
the saved session topic. Untitled sessions use the folder name; new and fresh
sessions start with the folder name. Titles update on the next CCS open/focus
action, which also replaces any title you set by hand. Naming failures do not
block a successful launch or focus. Browsing, exports, and picker refreshes do
not rename tabs.

Enable Settings → **Floating unicorn → Show unicorn** for persistent access to
active work. Choose **Small**, **Medium** (default), or **Large** beside **Show unicorn**.
While a CCS workspace is active, the unicorn docks at the right end of its toolbar.
Click it once for Search and again to close. Double-click to focus the top active session.
The current session title sits beside the unicorn. Use **⌘K** in the workspace to toggle its
**Sessions** pane. When Sessions is the only pane, the shortcut focuses search.
The unread indicator stays visible until you review the updates. Switching
away from the workspace restores the floating icon at its saved position.

The unicorn and its notification firefly scale together. While Terminal is focused, hover over the compact icon to reveal the
selected session’s name. Moving away collapses it. Tab switches and desktop changes
do not announce names automatically. Option-right-click the floating icon and choose
**Session Files…** for the identified Terminal session, with its folder,
provider and status. With Google Chrome in front, Option-right-click the unicorn
and choose **Find Sessions for Chrome Tab** for a local file or localhost
page. A small thought bubble pulses while CCS looks. Matches open a compact list.
An empty lookup briefly shows a minus above the unicorn. Allow Chrome Automation
access when macOS asks. **Open in Terminal** focuses
a verified tab and **Closed sessions** resumes saved work. **Serving this page**
identifies an open session through the listener’s process ancestry, even at `/`.
Local file URLs and recognized Python static-server routes match full report paths.
For other local servers, filename hits are labeled **Possible match**. The expanded selector
takes keyboard focus. Clicking away, pressing Escape or opening a file collapses it.
Moving the pointer away does not close a file selector opened by clicking.
For Terminal files, Chrome report matches, and the active session switcher, the
unicorn expands into a card. Press Escape to collapse it. The file list fits up to five rows, scrolling for more. The small bubble
remains available across apps and, by default, all desktops. Turn off **Show on
every desktop** to keep it on one Space. Drag the unicorn to move it. CCS remembers
its position and keeps it within a connected display. A monochrome unicorn also
identifies CCS in the menu bar.
**Open session picker…** opens the session’s files in the full picker.
The unicorn is off by default and requires CCS to remain running in the menu
bar. Terminal session labels use Terminal Automation permission. Reading a
text selection for Ask uses Accessibility.

Press **Option-Tab** for active sessions, ordered
by **Needs attention** (purple exclamation mark), **Finished while away**
(purple checkmark), **Draft** (ringed dot),
**Working** (yellow), **Ready** (green), and **Status unavailable**, newest
activity first within each group. Claude recency combines known history timestamps
with observed live-state changes. Selecting a row validates and focuses its tab;
it never starts a replacement session. Compact rows show colored status dots and
text labels, with up to twelve sessions visible and scrolling for the rest. Recent
snapshots appear immediately while a fresh read runs; quick reopenings reuse the
same read. Start typing in **Filter active sessions** to match names, folders,
providers, or status words such as “working” or “input.” Down moves into the list;
Return opens the selected session. Escape closes the menu even when a filter is active. Filtering preserves the status/recency order. Once you navigate or move into
the list, refreshes update statuses in
place. Use the refresh control to apply a changed order or show newly found rows.

Optional updates use a read-only Codex daemon event connection and managed Claude
hooks. They remain active across apps and desktops. Events update confirmed
sessions without waiting for the full status scan. Five-second status checks remain
as recovery when events are unavailable; these can take longer if a provider is
slow. Neither path enumerates history or scans report folders. Codex reads only
metadata and the latest turn's ID/status, excluding message and tool contents.

Embedded terminals participate in the same alerts, even while their workspace is closed. Programs can also send a terminal notice with OSC 9 or OSC 777. The attention setting controls these notices. Clicking one brings its embedded terminal forward.

Each event appears in a separate speech bubble pointing at the unicorn, with the
event and session name. Each bubble shows for five seconds and pauses while hovered.
A short grasshopper chirp plays once per delivered update. To mute it, turn off
**Settings → Floating unicorn → Play notification sound**.
Pending attention requests appear before queued completions, in arrival order within each group. Clicking the speech bubble opens that session; the icon
keeps its normal behavior. Opening a menu, dragging, or browsing files pauses delivery
instead of dropping notices. Viewing an identified session in Apple Terminal or the CCS workspace
for one second acknowledges its updates and skips queued notices for it, however you
switched there. Resolved waiting notices are removed; later completions remain.
Opening the active-session list alone does not acknowledge anything. A firefly with
a bright yellow tail perches on the unicorn launcher's lower-left rim while updates are unread.
Press **Option-Tab** to review active sessions across topics. Attention status remains until the provider resolves it,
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

**Option-Tab** opens Active sessions even when the unicorn is docked or hidden.
Hold Option and tap Tab to advance through the visible rows. Add Shift to go
backward, release Option to focus the highlighted tab, or press Escape to cancel.
From Terminal, the first press advances from the current tab. In an already-open
menu it advances from the highlighted row and respects the search filter.
If the unicorn is hidden, the menu opens from the CCS menu bar icon.

The menu groups sessions by activity and keeps their order stable while you cycle.
The status dot shows activity. Below the session name, Uni shows the topic and folder path, or just the path for an unfiled session. Type a topic name to filter the list.
Recognized Codex clients with unconfirmed conversations appear as **Codex tab** followed by the terminal tab title when available.
Selecting one focuses the existing client and preserves its title. CCS verifies
the selected tab before focusing it. For files, open the palette and choose **Browse**.

When the full picker or Active sessions list is visible, CCS checks the visible
prompt area of confirmed Apple Terminal tabs. A thin ring in the activity dot’s color means the
rendered prompt looks nonempty. Prompt suggestions and custom terminal layouts
can affect detection. The helper returns tab matches and discards the screen
text. Type **draft** in the Active sessions filter to find marked rows.

## Nearby reports and documents

Choose **Browse** or press **⌘B** in the palette to show topics on the left,
conversations in the center and files on the right. One search field searches
all three. Select a topic to browse its sessions across dates and its shared
files. When a search exactly matches a topic, **↵ Browse topic** appears.
Press Return to browse it or ↓ to select the first matching conversation.
Both session pickers list older search matches under **Earlier**. The provider
and **Open only** filters still apply. Leaving the topic restores the prior
search. The **New session** button starts a conversation in the open topic,
or a new dated folder from **All sessions**.

Click a file to select it. Press Space or click its eye for Quick Look. Left and Right inside the preview step through the displayed results. Escape returns to the last inspected file. Double-click or press Return in the list to open the file. Supported files open in the CCS workspace. HTML reports are interactive. Text, Markdown, and CSV open in a selectable read-only viewer. HTML and Markdown open in **Preview**. Use **Source** at the bottom of the document to read the underlying text. Large text files scroll continuously. ⌘F searches the document, and ⌘G or ⇧⌘G moves between matches. PDFs use PDFKit and office documents use Quick Look. The folder icon opens Finder, and the scope switch beside the file heading changes between a session’s own files and topic or search results.

Choose **Open Workspace** in the CCS menu to return to the last workspace you used, even in full screen on another desktop. If no workspace is open, CCS opens the session chooser. While a workspace is open, CCS also appears in the Dock and shows its app menus when focused. Click the Dock icon to return to the last workspace. Closing the last workspace returns CCS to menu-bar-only mode.

### Workspace panes

Click the **topic**, **filename** or **session** in the header to open Topics, Files or Sessions. Click the same name again to close its list. Topics and Files share the left sidebar. Clicking the filename reveals the open document in Files. Sessions can stay open alongside either list. If Sessions is the only main pane, clicking its name focuses search.

Click the **pane icon** beside the filename or press **⌘0** to hide or restore the document at the same place. The left half of the icon is filled when the document is visible. Hiding the only visible document brings back the attached terminal or the Sessions list. If no file is selected, click **Files** to choose one.

Right-click a name for actions such as showing Files, hiding the document or starting a session. The **Workspace** menu and shortcuts control all four panes.

| Pane | Shortcut | What stays available |
| --- | --- | --- |
| Sidebar | ⌘B | Switch between Topics and Files at the top of the sidebar. |
| Document | ⌘0 | Keep the current document and selection while the pane is hidden. |
| Terminal | ⌘J | Keep the session running with its current input and queued comments. |
| Sessions | ⌘K | Keep the list and search open while you switch conversations. |

All four can stay open. Sessions starts in a 320-point column beside Terminal or a short panel below it when space is tight. Drag the divider to choose a width or height. CCS keeps these sizes separately through session changes and pane toggles. Double-click the divider to restore the default for the current layout. Hide Terminal and Sessions to give the document the full reading area. CCS keeps at least one of Document, Terminal or Sessions visible. Choose a session to enable Terminal.

Drag the right edge of the **Files** or **Topics** sidebar to resize it. Both tabs use the same width until you close the workspace. Double-click the divider to restore the default.

Click a sidebar tab to switch lists. Click the active tab or press **⌘F** in the sidebar to select its search field. Each tab remembers its search and scroll position. Clicking the filename in the header clears the Files filter so you can see the open document. Changing workspace or session clears those searches. **⌘B** hides the sidebar or reopens its last tab. Use ↑, ↓ and Return to choose a result. Escape clears a search first, then closes the sidebar.

In **Topics**, click **+** beside the folder path to enter a name. If your search has no matches, you can also choose the creation row directly. **Create & Attach** files the open conversation. If the conversation already has a topic or there’s no session to attach, **Create** makes a separate topic and leaves existing assignments alone. Escape cancels the form.

Click an existing topic to browse it. To attach the open conversation, click the link beside the topic or select it and press **⌘Return**. CCS returns focus to the same terminal. Use **…** on the assigned topic to remove it or undo filing. Click the folder above the list to open it in Finder. Choose **… → Refresh Topics** to discover newly added folders.

The **Workspace** menu lists session switching, topic and file shortcuts. Use **⌥⌘T** in the terminal to file the current conversation, or click the topic name and choose a topic in the sidebar. To change an assignment, undo or remove the current one first. The chooser explains when a dedicated workspace folder may move.

**No topic** opens an unfiled workspace. Right-click the filename and choose **Clear Document** to forget the selection. Hiding the Document pane with ⌘0 keeps the file selected. Click **+** in Sessions or press **⌘T** or **⌘N** to start a conversation in the selected topic. Without a topic, CCS creates a dated folder even when a document is open. To start in a dated folder from any topic, press **Option-Space** twice or choose the dated session command from the menu bar icon’s context menu. **⇧Return** on a session row reuses that session’s folder and provider. Hover over **+** to check the destination and provider. The previous terminal keeps running in the background.

### Pin files

Right-click a file in **Files** or the filename in the header and choose **Pin**. The first pin adds a **Pinned** section above the folder tree. New pins appear first. Choose **Show in Tree** on a pin to reveal the file in its folder. **Unpin** removes the shortcut and leaves the file and document pane alone.

Pins belong to the topic, so sessions linked to the same topic share them even when their working folders differ. Unfiled workspaces use the workspace folder. Pins stay local to this Mac. Files you previously chose to **Keep as Artifact** carry over. Opening or commenting on a file and receiving a link from an assistant leave your pins unchanged.

### Navigate the terminal

For voice input in a supported embedded session such as Codex, start voice
mode and allow microphone access for CCS when macOS asks. Review that choice
in **System Settings → Privacy & Security → Microphone**. CCS does not
request microphone access on launch.

Move near the terminal’s right edge to reveal the milestone strip. The scrollbar and pane divider stay available for dragging. Blue marks show prompts and purple marks show replies. Hover to preview, then click or drag to scroll the conversation in place. The green dot returns to the latest output.

In **Settings → Sessions → Codex transcript**, choose how new and reopened CCS terminals display commands. The choice leaves Apple Terminal and your Codex configuration unchanged.

- **Fold commands** (default) lets Codex group commands and manage scrolling. CCS previews messages from the local transcript and adjusts the size of each scroll step to the distance. Move away after clicking to read the conversation. Typing or scrolling manually stops the jump. Wrapped or repeated text can make a jump approximate.
- **Scrollback** keeps the inline transcript and jumps directly to rows in the live terminal and its 1,500 lines of scrollback. Older saved messages stay out of the strip.

Scrolling over the active terminal gives it keyboard focus. Trackpad scrolling follows macOS distance and momentum in whole terminal rows. In mouse mode, the terminal app decides how far each wheel notch moves. Typing while reading older output brings the live prompt back into view.

### Browse code and attach comments

Press **⇧⌘E** to toggle **Files**, or choose it in the sidebar. **Files** starts in the current session’s working folder, including when its topic is elsewhere. It follows verified local directory changes reported by the terminal. The root and expanded folders update as files appear, move or disappear. The tree includes hidden files and generated directories. Links and packages appear as single entries.

Click the path above the tree to browse another directory without changing the terminal’s working directory. Use **… → Return to Session Folder** to go back. Switching sessions also resets this choice, even when both sessions share a folder. **… → Refresh Files** reloads the listing manually. Expand folders with a click or use the arrow keys and Return. With focus in the sidebar, ⌘F selects its search field. The highlighted row is the target of Return and ⌘C.

Search by name or relative path to find files inside collapsed folders. Use **Show in Tree** or **Esc** on a result to reveal its location. CCS searches names locally, checks common dependency and build directories last, and displays up to 200 matches. It never follows links or searches inside packages. Large trees can show partial results after 30,000 entries, 32 folder levels or about four seconds. You can still browse folders directly.

Right-click a document in Search, Files or the workspace title bar and choose **Open in [app]**. CCS uses the macOS default for that file. For example, an HTML file shows **Open in Google Chrome** when Chrome is its default. Clicking the document still opens its CCS preview.

Select a file or folder in **Files** and press **⌘C** to copy it. Use **⌘V** in Finder or another app that accepts files. Right-click a row or the document name for **Copy**, **Copy Filename** (or **Copy Folder Name**), **Copy Path** and **Reveal in Finder**. Filename and path commands copy plain text.

Drag files or folders from Finder or **Files** into the terminal to insert their full paths. You can also copy files in Finder and press **⌘V** in the terminal. CCS quotes paths with spaces or shell punctuation and leaves the prompt unsent. Plain text pastes as usual.

The viewer is read-only. Plain text and source views show line numbers. Wrapped lines keep their original number. Source files use syntax highlighting for Java, Go, JavaScript, TypeScript, Python, Bash, Swift, Rust, C, C++, SQL and other common languages. Highlighting uses local patterns and may miss syntax across page boundaries.

HTML and Markdown open rendered. Use **Preview** and **Source** at the bottom right to switch views. HTML previews can run scripts. To read HTML without running it, right-click the file in **Files** and choose **Open as Source**.

The visible document checks for updates about once a second. Text and Markdown refresh when idle and keep your reading position. A selection, a live scroll or Find pauses replacement. **Review changes** compares the current version with the previous text held in memory. For a pending update you can choose **Keep Reading** or **Reload**. Comparisons are limited to 1,000 lines in a single reader page. PDFs and Quick Look also refresh. HTML previews track the page and up to 32 direct local scripts, stylesheets and images in its directory. A focused form field or text selection delays a page reload.

1. With an internal session open, select text in a rendered HTML report, Markdown, plain text or source code. Click **Comment** beside the selection or press **⇧⌘M**. HTML comments work on selectable text in the main page. Form fields, embedded frames, PDF and Quick Look previews are excluded.
2. Type a comment and press Return or click **Add to next prompt**. Focus returns to the terminal. Press **⇧⌘J** or click the comment count below the terminal to review selections, edit or remove comments, or uncheck any you want to keep for later. The line markers dim for unchecked comments.
3. Click a comment marker beside a line number to review that comment. Click a comment’s filename to reopen the file and select the original passage. Rendered HTML comments reopen in the preview. If the page changed, CCS tries to find the quote again.
4. Type your next prompt. On plain **Return**, CCS pastes the checked file paths, locations, excerpts and comments into the prompt before forwarding the key. It leaves the clipboard alone. Review excerpts for sensitive content before sending.

CCS recognizes the standard **›** and **❯** prompts with bracketed paste enabled. Modified Return, slash commands and unrecognized prompts leave comments queued. The counter shows selected and total comments. Sent comments leave the queue when handed to the terminal. Unsent comments stay with the running session when its window closes.

For conversations with a stable provider ID, CCS saves queued comments, file paths and selected text as local JSON in `~/.local/state/ccs/review-comments-v1/`. The directory and files are owner-only. Reopening the conversation restores comments **unchecked**. Press **⇧⌘J** and check the comments you want to send. Sending or deleting a comment removes it from the saved queue. The queue is limited to 4 MiB per conversation. If saving fails, the terminal footer shows a warning. Sessions without a stable ID keep comments in memory only.

### Workspace sessions

CCS uses one workspace window across all displays and Spaces. Opening the workspace again brings it forward, including from full screen or the Dock. Choosing another file or conversation reuses that window.

**Option-Space** opens the same palette inside and outside the workspace.
Use **⌘K** in the workspace to keep Sessions open as you work. Escape in
Sessions clears search and **Open only** before closing the pane.

CCS automatically reopens saved Codex and Claude conversations that were still open when you quit. Your last focused session appears first. The others start in the background and are available through the palette. At login, CCS restores sessions in the background without opening a window. Close a terminal with ⌘W to leave it out of the next restart. Closing only its window keeps it on the list. In a workspace, press ⇧⌘T to reopen the most recently closed conversation. Repeat to go back through the last 20 closed conversations. CCS skips unavailable conversations and keeps them in the list for later. CCS keeps this list separate across restarts.

CCS remembers provider and conversation IDs locally. When you quit or end an embedded session, CCS can save one unfinished prompt line for that conversation. The line must be fully visible with the cursor at the end. Wrapped or ambiguous prompts, external terminals, scrollback and running shell processes are excluded. Drafts are stored as owner-only plaintext in `~/.local/state/ccs/prompt-drafts-v1/`. The next time you open that conversation, choose **Recovered draft → Copy Draft** to put it on the clipboard, or **Discard Draft** to remove it. Both actions clear the saved copy. CCS never types or sends it automatically. A session needs a stable provider ID and an available provider to resume.

The session chooser uses the picker’s date, provider and folder filters. In a narrow pane, **Filters** also holds the provider choice for new sessions. While choosing a session, ⌃Tab switches grouping, ⌘← and ⌘→ change dates, and ⌘1 through ⌘3 select All, Claude or Codex. Search includes file references across dates.

With no topic selected, **⌘K** in the workspace opens **All sessions**. Within a topic it opens **Related**. You can switch scopes manually.

Type part of a filename or path in **⌘K** to see **Files · all dates** alongside sessions. **Related** searches the current topic and its linked session folders, or just the current folder without a topic. **All sessions** searches known topic folders and session folders for the selected providers. A file can match even when no session mentions it. Click a file or select it with the arrow keys and press Return to open it. **Open only** hides standalone file results.

Click **…** or right-click a session to choose **Browse Session Files** or manage its topic (⌥⌘T). ⇧Return starts fresh in the selected folder and ⇧⌘N chooses the provider for new sessions.

**Browse Session Files** lets you inspect another session’s files without switching terminals. The folder heading shows which session you’re browsing. A temporary preview keeps the active session’s document choice intact. Use **… → Return to Active Session** above the tree to browse the active folder again.

**Related** shows conversations connected to the topic or open file, including sessions linked from other folders. With **Recent** selected and an empty search, conversations that created, edited or wrote the open file appear first within the date range. File activity comes from matching the full path in session history. New results keep your selection on the same conversation. Selecting the current topic in the sidebar opens this list. After assignment, the chooser reports whether CCS moved the folder, linked the session in place or is waiting to finish. **All sessions** includes saved conversations across topics. The session icon and list use yellow for working, green for ready and purple for attention or a completion while away. A pencil marks unsent input in an embedded prompt. It appears blue at rest and yellow while the agent works. Search for **draft** to find those sessions. Uni and the full picker show drafts with a ring. The list distinguishes attention with an exclamation mark and completion with a checkmark. A gray outline marks a saved conversation. A conversation still loaded on the server after its terminal closes appears gray. Each group shows the most recently touched first. Selecting an embedded session brings its terminal here.

When switching conversations, CCS restores the file you explicitly chose in that session and remembers whether you hid or cleared it. It keeps up to 200 session choices locally. With no saved choice, CCS looks for a document linked in an assistant reply and confirmed by a successful file change in that conversation. Recent replies come first. In **Related**, the visible document takes priority if it meets both conditions in the destination session. Reads, mentions and project instructions such as AGENTS.md, CLAUDE.md and BRIEF.md do not count as outputs. If there is no match the terminal opens on its own. Use **Files** to choose a file manually.

The Topics sidebar shows the last document you opened in each topic. You can filter by that filename. Returning to a topic restores its last open session if still available, pane visibility, sidebar tab and divider positions across restarts. Explicitly closed sessions stay closed. Across visits, CCS remembers the last document, its visibility and display mode for up to 100 topics. It restores only files in the topic folder’s current scan. Unchanged text, Markdown, HTML and source files reopen at the passage you were reading. A changed file opens at the top.

Click a pane and press ⌘+ or ⌘− to zoom it. CCS remembers terminal and preview zoom separately. Drag either divider to resize the panes. Double-click to reset the split. Hiding Sessions restores your previous document width. ⌘O opens a file, and ⌘1 through ⌘9 open the first nine pins in order when focus is outside the session list.

To stop a session, right-click its name in the title bar and choose **End Session…**. With the terminal focused, ⌘W ends that session. CCS asks first if the session is busy, needs attention, has unknown status, has unsent input or has queued review comments. Saved history remains available. With the sidebar, document or Sessions focused, ⌘W hides that pane when another main pane can stay open. Otherwise it closes the workspace. ⇧⌘W and the red window button always close the window and keep its remaining terminals available through the palette. Quitting CCS asks for confirmation if embedded terminals are running.

The terminal footer shows the last reported context usage and unexpired account limits when available. Hover over it for the measurement time and token count. A context percentage measures the most recent request against the model window. It does not include lifetime token totals. Claude sessions can show tokens and prompt counts without a known context capacity.

For Claude sessions started or resumed in CCS, the footer also shows remaining five-hour, weekly and spending allowances when Claude supplies them. Hover for reset times. These readings come from [Claude Code’s status line](https://code.claude.com/docs/en/statusline#rate-limit-usage). They can be absent until the first response or unavailable for your account. CCS never estimates allowances from tokens.

CCS passes a status command to that launch only. An existing user status command still receives the original input. Only quota numbers and reset times pass to CCS over local notifications. CCS leaves the settings file untouched and skips integration for project-specific status lines, disabled hooks, unsupported settings and already-running external clients.

Choose **Settings → Sessions → Internal terminal → Background** to set a color for all CCS terminals. Changes save automatically and apply to open sessions. Click **Done** to close Colors. **Reset** restores charcoal (`#232323`).

**Input prompt** styles the active `›`, `»` or `❯` arrow in the internal terminal. Choose **Plain**, **Colors** or **Uni** (default). Settings previews each choice next to the control and applies it to open sessions immediately. A small left margin lets Uni keep its proportions even when the cursor immediately follows the arrow. Selecting the arrow reveals the underlying character. Changing the marker keeps the terminal width, cursor position and copied text intact.

The palette and the Option-Tab switcher both list Apple Terminal and embedded sessions. Selecting a verified Apple Terminal session focuses its tab. Selecting an embedded session raises its workspace, including after its window was closed. A saved conversation can resume directly in a terminal-only workspace.

In the workspace session list (**⌘K**), **In Claude** means an interactive Claude Code session already owns the conversation. Selecting it switches to its terminal when CCS can verify the tab. To continue in CCS, run `/bg` in the original Claude Code prompt and select the session again. **Attach** connects to a Claude background session. With that terminal focused, **⌘W** detaches. The background session stays available and a green dot means it is ready. To end the background session, use `/stop` in the attached Claude prompt. A saved session resumes from history. See [Claude Code’s guide to background sessions](https://code.claude.com/docs/en/agent-view).

Cross-folder results include all session dates and respect the provider filter.
From a session row, Left focuses Topics and Right focuses Files. In Topics, Up and Down immediately show the highlighted topic’s sessions and files. Right moves focus into the session list. When only files match, Down enters them and Return opens
the selected file. ⌘F returns to the main search. Selecting another session
restores its folder’s files and keeps the session query.
Use ⌘R to refresh discovery.

The palette checks filenames and paths first. With two or more non-space
characters, it also searches inside local text, Markdown, HTML, CSV, RTF and
PDF files. In the compact list, **Content** marks hits with a matching excerpt.
Search terms can span the path and the document. For example, `file: Q3 churn`
can find a report in a Q3 folder that mentions churn.

**Settings → Picker → Search file contents** is on by default. Turn it off to
search only names and paths. The text index stays in memory on this Mac.
CCS skips cloud placeholders and files over 8 MiB for content search. It checks
up to 512 KiB of extracted text per file and the first 80 pages of a PDF.

Use **All** or **Chats** to find sessions that referenced a document. Type a partial path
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
`~/.cache/ccs/report-references-v4/`. The footer reports incomplete reads.

Cross-folder discovery runs only during an explicit search, one folder at a time,
and stops when the picker closes or its scope changes. Typing reuses discovered
metadata. CCS considers up to 100 files per folder and 10,000 across all
folders. It shows up to 200 matches and flags limited searches.

Files are discovered automatically in the session folder and two levels of
subfolders. HTML, PDF, Markdown, text, Office documents, and CSV are supported.
Recent files, report-like names, and files opened through CCS rank higher.
Sessions in the same folder share the list; it does not claim which session wrote
a file. Updates to a report keep the same path and open its latest contents.

Discovery skips hidden folders, symlinks, app packages, common source/build/cache
folders, and housekeeping files such as README and AGENTS. Scans are bounded and
run only when a file list is requested or visible; the visible list refreshes
about every five seconds. Discovery itself reads file metadata. Opening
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

To create a topic on its own, choose **Browse** in the palette and click **+ New topic** beside **Topics**. Enter a name and choose **Create**. In a narrow Browse view, choose **New topic** from the topics menu.

In the palette, click the tag on a session row or press **⌘T** to find or create a topic in the attached chooser. When the session has a recorded write to an artifact in exactly one topic, **File in [topic]** offers one-click filing. CCS ignores file mentions, reads and edits to the shared topic brief when suggesting a topic. The footer offers **Undo** after filing. The tag on an assigned session offers **Remove from topic** or **Undo filing**. In Uni’s expanded card, click the tag button beside the folder path or press **⌘T** to open the chooser. A suggested topic appears first when available. For a filed session, the same button shows the topic name and offers actions to open it or undo filing.

Click a topic in the **Topics** column or its name on a session row to browse its conversations across dates and its files. **Shift-Return** starts a fresh chat inside the topic. Click **×** beside the topic name to return to the previous search.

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
filter and a provider selector beside **New session**. Filtering the list does not change
the new-session provider. The selector and **Settings → Providers → New sessions** share the
same preference. Shift-Enter always uses the selected row’s provider.

Holding the palette shortcut suppresses auto-repeat. Further presses are ignored
while a new-session launch is already pending.

### MCP credentials in the workspace

If your shell already exports an API key referenced by your personal Claude
or Codex MCP configuration, start a new session as usual. **Settings → Providers
→ Use shell variables for MCP** is on by default. This also works for Asks
that start workspace sessions.

If a project or plugin still reports a missing variable, choose **Extra names…**
and enter the variable name under the right provider, for example `SERVICE_API_KEY`.
Use commas or spaces to separate names. Never paste the key itself. CCS checks
that new names are exported before saving. Then end the affected session and
resume it. Reattaching to a running Claude job or shared Codex server keeps
that process’s original environment.

These variables are available to the provider and its child processes across
projects. CCS saves only the extra names. Turning the switch off stops further
imports. It leaves the environment CCS already inherited unchanged. Provider
sign-in, folder trust and tool approvals still apply.

### View Codex agents

Choose **Agents** next to the conversation title in the workspace. For a saved
parent, open **Sessions** (⌘K), click **…** on its row and choose **View Agents…**.
This works without starting the parent. Select an agent to read its messages,
command previews and changed file paths. Turn off **Follow** to read earlier
activity while new entries arrive.

The list groups nested agents with their parent. Expand **History** to revisit
finished work. Agents stay read-only after completion. They have no input box,
resume action or separate entry in Sessions or the active switcher.

CCS reads the local Codex thread index and saved transcripts without starting
a turn. Native subagents carry a parent ID. For standalone `codex exec` workers,
CCS checks the inherited `CODEX_THREAD_ID` and the process holding the thread’s
writer lock while CCS is running and Codex is enabled. It stores only the two
IDs in `~/.config/ccs/agent-parents/`. A short run can finish before detection.
Unlinked workers, internal helpers and archived threads stay hidden. Changes to
the local Codex storage format can affect discovery.

### Provider history

Codex history uses the local app-server metadata API. Main CLI/editor/app-server
conversations appear; archived chats and subagents are hidden. Search covers the
title, folder and opening prompt. Unknown prompt counts and dollar totals are
omitted. Integration was verified with Codex CLI 0.167.0.

When available, CCS reads live status from the existing local Codex daemon. If it
can only read saved metadata, rows show unknown live status. Enter focuses an
open CCS session or matched Terminal tab, or resumes a saved conversation. An idle
conversation may stay loaded after its tab closes: CCS can reopen it after a
successful tab scan finds neither a matching tab nor an unidentified Codex client.
Working conversations, ambiguous tabs, and failed status checks still block an
automatic reopen. Use Option-Tab for an unconfirmed open client, or
resume it directly in Codex. A new view does not submit a prompt. Codex desktop-window focus
is outside this release. CCS never resumes threads or starts model turns merely
to list history. See the [official app-server documentation](https://learn.chatgpt.com/docs/app-server).

In the native picker, colored dots require a running CCS terminal or a confirmed
Apple Terminal tab. A hollow circle means neither was confirmed. A question mark
means tab status is unavailable.
Native session indicators use yellow for working and purple for a session that needs
attention. A completion observed by the activity monitor also stays purple until
you view that session for one second. A ready session then shows green. The open unicorn session menu receives status changes as they arrive,
without moving rows while you are interacting with it.
The picker checks tabs during its five-second refresh while open, and checks
again when opening a conversation. Codex’s loaded status alone never turns a
native picker row green.

**Settings → Picker → Default terminal** applies to new, fresh and resumed
sessions from the native picker. **CCS (internal)**
is the default for new installations and the former **Automatic** setting.
An explicit **Apple Terminal** choice is preserved. Both remain discoverable
in the palette and Option-Tab. Work started inside a workspace uses its
internal terminal. The standalone CLI continues to use an external terminal.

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

Open Settings with **⌘,** and use **⌘1** through **⌘5** to switch between **Picker**, **Sessions**, **Floating unicorn**, **Providers** and **Ask**. Changes save automatically. When CCS finds no provider or history on first launch, **Open Providers** takes you straight to setup.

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
private file permissions. Delete it to rebuild the index. Browsing history
uses local data. When you submit an [Ask](#ask-uni), CCS sends the question
and attached context to the selected provider through Claude Code, the
Codex CLI or its local app-server.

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

Run `bash scripts/dev.sh plan` to see which checks cover the working tree, then `bash scripts/dev.sh` to run them. The [testing rules](docs/testing.md) explain when to use a narrower filter or a real desktop.

For terminal UI changes, run `bash scripts/dev.sh timeline` to build and check just the timeline, keyboard focus and transcript display. Use `bash scripts/dev.sh rerun` for repeated checks. It reuses the test binary if no project inputs are newer. Set `CCS_TEST_REPORT_CODEX=$(command -v codex)` on either command to include an isolated offline Codex resume.

Use `bash scripts/dev.sh test --filter TestClassName` for other targeted tests. To try the UI, `bash scripts/dev.sh app` packages the host’s debug build at `build/dev/CCS.app` without creating a disk image. Set `CCS_DEVELOPMENT_APP_PATH` to a separate destination if that copy is running.

Run `bash scripts/dev.sh bg` to check core logic and non-windowed workspace features in the background. Use `bash scripts/dev.sh status` for the result. Run `bash scripts/dev.sh check` to wait for the same checks in the current shell. On an unlocked Mac, use `bash scripts/dev.sh screen` for full-screen and Spaces checks or `bash scripts/dev.sh desktop` for the complete release suite. Run `bash scripts/dev.sh benchmark` separately to measure typing and scrolling.

See the [automated release workflow](docs/releasing.md#automated-release) for signed updates. For a development package, run the following checks.

```sh
swift test
bash scripts/build-app.sh --development
python3 scripts/check-native.py build/CCS.app/Contents/MacOS/ccs
```

The developer-only smoke script checks the packaged CLI, installation, cleanup
with a real process, and terminal interaction. Python runs developer checks and release automation. The app and CLI are native. The retired Python/Hammerspoon implementation and sandbox experiment
are available in Git history.

[MIT license](LICENSE).
