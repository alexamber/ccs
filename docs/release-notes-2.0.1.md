# CCS 2.0.1

## Scrolling through sessions

The **⌘K** list now leaves wheel and trackpad scrolling to AppKit. As rows come into view, CCS positions the labels and buttons directly and draws them together. It also reuses saved rows when a live session changes status.

## Claude sessions

**In Claude** switches to the original interactive terminal when CCS can verify the tab. To move that conversation into CCS, run `/bg` in Claude Code and select it again in **⌘K**. **Attach** opens a background session in CCS. **Saved** resumes a conversation from history.

## Updating

This release replaces 2.1.0 and continues the 2.0 series. Build 25 is newer than both 2.0.0 (23) and 2.1.0 (24). Use **Check for Updates** in CCS, including if you installed 2.1.0 through Homebrew.

Save unsent drafts and pending comments first. CCS restores saved conversations after relaunch. It cannot restore running processes, drafts or queued comments.
