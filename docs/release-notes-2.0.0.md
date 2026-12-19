# CCS 2.0.0

## Reissued as build 27

Use **Check for Updates** in CCS to install this build over previous builds of 2.0.0, 2.0.1 or 2.1.0. Homebrew may see the same version or a lower one. The in-app updater compares build numbers. Save drafts and pending comments first.

- Typing no longer waits for Metal to provide a frame buffer. If Metal repeatedly stalls in full screen, CCS switches that terminal to Core Graphics until you exit full screen. The conversation and colors stay in place.
- Drag files from Finder, Files or Artifacts into the terminal, or copy them in Finder and press **⌘V**. CCS inserts their full paths without submitting the prompt.
- The terminal now colors text as it draws each line. This removes the tinted rectangles and per-command filters that could misalign in full screen. Explicit ANSI colors, links and selections keep their own styling.
- The **⌘K** list uses native scrolling, skips unnecessary updates to reused rows and suspends timeline pointer tracking while open.
- **In Claude** switches to an interactive Claude terminal when CCS can verify the tab. Run `/bg` there and choose **Attach** in CCS to move the conversation into the workspace. **Saved** resumes a conversation from history.

## Getting started

**Option-Space still opens the picker.** Open a conversation to work in a CCS terminal with files and reports beside it. To launch in Apple Terminal, choose **Settings → Picker → Default terminal → Apple Terminal**. CCS preserves an existing explicit choice and finds running sessions in both places.

## Work in a conversation

- Press **⌘T** to start a conversation, **⌘W** to close the terminal and **⇧⌘T** to reopen a recently closed one. Closing the window keeps the terminal running. CCS restores saved conversations left open at quit.
- Codex groups commands as it works. To keep individual commands in the terminal, choose **Settings → Sessions → Codex transcript → Scrollback** before opening a session.
- The session dot is yellow while working, green when ready and purple when a session needs attention or finished while you were away.
- Hover at the right edge to preview prompts and replies. Click or drag to jump through the conversation. Turns outside terminal scrollback open inline from local history. This includes all turns when Codex handles scrolling. Use the green dot or **Back to live** to return to the prompt. The list button opens the full timeline.
- Click the topic or filename in the header to toggle its sidebar. Choose a topic to browse it and start new conversations there. To attach the open conversation, use the chain beside a topic or press **⌘Return**. Type a new topic name to create and attach it in one step.

## Review a file

- Browse folders in **Files**. Read source with syntax highlighting and line numbers. Search with **⌘F** and move between matches with **⌘G** or **⇧⌘G**.
- Select a passage and press **⇧⌘M** to comment. Use the comment list to jump back to a selection or choose what to include with the next prompt. Review the excerpts before sending.

## Before upgrading

Save unsent input and pending comments before quitting. Session restore reopens saved conversations. It cannot restore a live process, unsent input or queued comments. Timeline entries outside terminal scrollback require local provider history. Source previews are read-only.

CCS requires macOS 14 or later and an installed Claude Code or Codex CLI. See the [usage guide](https://github.com/alexamber/ccs/blob/v2.0.0/README.md#workspace-sessions) for keyboard shortcuts and session behavior.
