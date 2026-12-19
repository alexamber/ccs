# CCS 2.1.0

## Smoother scrolling in the session list

Open **⌘K** in a workspace to switch conversations. CCS reuses saved rows when a live session changes status. While you scroll, it collects background updates and applies them when the gesture ends.

In a full-screen test with 5,000 synthetic Claude sessions, the 95th percentile time for a scroll step fell from 110 ms to 9.4 ms on one Apple Silicon Mac. See the [benchmark and test conditions](https://github.com/alexamber/ccs/blob/v2.1.0/docs/workspace-performance.md#full-screen-session-picker).

## Clearer Claude session labels

- **In Claude** means the conversation is open in an interactive Claude Code session. Select it to switch to the original terminal when CCS can verify the tab.
- **Attach** opens a background Claude session inside CCS.
- **Saved** resumes a conversation from history.

To continue an interactive session in CCS, run `/bg` at the original Claude Code prompt, then select the conversation again in **⌘K**.

## Before updating

Save unsent drafts and pending comments. CCS restores saved conversations after relaunch. It cannot restore running processes, drafts or queued comments.
