# CCS 2.3.0

## Return to a topic

CCS remembers the last session you used in each topic, the visible panes, the sidebar tab and the divider positions. Returning to a topic can bring back the same conversation after a restart. Sessions you explicitly ended stay closed.

Unchanged HTML reports reopen at the scroll position you left. If the file changed while you were away, it opens at the top.

## Open Sessions with Uni

Click docked Uni or press **⌘K** to toggle the Sessions pane. With no topic selected, the list starts on **All sessions**. Inside a topic it starts on **Related**. You can switch between the two. Floating Uni and **⌥Tab** still open the active sessions menu.

## Recover a draft

When you quit CCS or end an embedded session, CCS can save a fully visible, single-line prompt with the cursor at the end. Reopen that conversation and choose **Recovered draft → Copy Draft** to paste it yourself, or **Discard Draft** to remove it. Either choice clears the saved copy. CCS never submits a recovered prompt.

Drafts require a stable conversation ID. CCS stores them locally as owner-only plaintext in `~/.local/state/ccs/prompt-drafts-v1/`. Wrapped lines, incomplete prompts and external terminals are excluded.

Save unsent input and finish running commands before updating. Draft recovery starts with this version.
