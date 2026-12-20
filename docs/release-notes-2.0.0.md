# CCS 2.0.0

## Reissued as build 31

Use **Check for Updates** in CCS to install this build over previous builds of 2.0.0, 2.0.1 or 2.1.0. Homebrew may see the same version or a lower one. The in-app updater compares build numbers. Save drafts and pending comments first.

- **Full-screen responsiveness.** CCS now requests a sustained refresh rate to reduce typing and scrolling delays on adaptive high-refresh screens. This applies only while the full-screen workspace is active.

## Also in build 30

- **Full-screen typing.** When macOS delays a frame, CCS includes the latest terminal output in the first available frame. Typing also skips a redundant cursor redraw.
- **Adaptive displays.** The terminal requests up to 120 Hz while drawing in full screen. Terminal drawing pauses between updates.
- **Uni and Colors.** The prompt style stays visible when Codex redraws the input on a line previously used for wrapped text.

## Also in build 29

- With a CCS terminal active, **Option-Space** opens **All sessions** on the right. **⌘K** uses the same pane. A wide workspace keeps the terminal visible alongside it. If you have a file open, the file stays in place. Press **⌘K** again to return to the prompt.
- Full-screen terminals keep Metal active when available. CCS still requests a higher refresh rate during interaction on adaptive displays.
- Click **+ New topic** in the sidebar or the session’s topic chooser. **Create & Attach** files the current conversation. **Create** makes a separate topic and leaves existing assignments alone. The Option-Space picker also offers **+ New topic**.
- **Settings → Sessions → Input prompt** previews each style and updates open sessions immediately. Uni keeps its proportions beside the cursor. Uni and Colors stay visible on multiline drafts and while selecting output elsewhere.
- Press **⇧⌘O** in either picker to show only open sessions. Provider labels distinguish similar names. The list reuses saved rows when activity changes.
- Press **⇧⌘E** to search files by name or relative path, including inside collapsed folders. **Show in Tree** reveals the result.
- Press **⇧⌘J** to review, edit or exclude comments before sending the next prompt. Unchecked comments stay in the session for later.
- In Settings, **⌘1** through **⌘4** jump to Picker, Sessions, Floating unicorn and Providers. Changes save automatically.

## Also in 2.0
- The Claude footer shows **5h** and **7d** percentages left and spending limits when the provider reports them. Hover to see reset times. An existing user status line keeps working.
- The **Workspace** menu puts navigation in one place. Press **⇧⌘L** to browse the timeline with arrow keys or **⌥⌘T** to manage the current topic. Hover over **+** to see where a new session will start.
- Session restore lets interactive work run between launches. **⇧⌘T** skips missing conversations. Hiding the floating unicorn keeps status checks active for workspace sessions.
- From the picker, a second press of **Option-Space** now follows **New** and **⌘N**. It starts a conversation in the open topic or a dated folder from All sessions.
- Drag files from Finder, Files or Artifacts into the terminal, or copy them in Finder and press **⌘V**. CCS inserts their full paths without submitting the prompt.
- The terminal now colors text as it draws each line. This removes the tinted rectangles and per-command filters that could misalign in full screen. Explicit ANSI colors, links and selections keep their own styling.
- The **⌘K** list uses native scrolling, skips unnecessary updates to reused rows and suspends timeline pointer tracking while open.
- **In Claude** switches to an interactive Claude terminal when CCS can verify the tab. Run `/bg` there and choose **Attach** in CCS to move the conversation into the workspace. **Saved** resumes a conversation from history.

## Getting started

**Option-Space** opens the standalone picker outside the workspace. Open a conversation to work in a CCS terminal with files and reports beside it. To launch in Apple Terminal, choose **Settings → Picker → Default terminal → Apple Terminal**. CCS preserves an existing explicit choice and finds running sessions in both places.

## Work in a conversation

- Press **⌘T** to start a conversation, **⌘W** to close the terminal and **⇧⌘T** to reopen a recently closed one. Closing the window keeps the terminal running. CCS restores saved conversations left open at quit.
- Codex groups commands as it works. To keep individual commands in the terminal, choose **Settings → Sessions → Codex transcript → Scrollback** before opening a session.
- The session dot is yellow while working, green when ready and purple when a session needs attention or finished while you were away.
- Hover at the right edge to preview prompts and replies. Click or drag to jump through the conversation. Turns outside terminal scrollback open inline from local history. This includes all turns when Codex handles scrolling. Use the green dot or **Back to live** to return to the prompt. The list button opens the full timeline.
- Click the topic or filename in the header to toggle its sidebar. Choose a topic to browse it and start new conversations there. To attach the open conversation, use the chain beside a topic or press **⌘Return**.

## Review a file

- Browse folders in **Files**. Read source with syntax highlighting and line numbers. Search with **⌘F** and move between matches with **⌘G** or **⇧⌘G**.
- Select a passage and press **⇧⌘M** to comment. Use the comment list to jump back to a selection or choose what to include with the next prompt. Review the excerpts before sending.

## Before upgrading

Save unsent input and pending comments before quitting. Session restore reopens saved conversations. It cannot restore a live process, unsent input or queued comments. Timeline entries outside terminal scrollback require local provider history. Source previews are read-only.

CCS requires macOS 14 or later and an installed Claude Code or Codex CLI. See the [usage guide](https://github.com/alexamber/ccs/blob/v2.0.0/README.md#workspace-sessions) for keyboard shortcuts and session behavior.
