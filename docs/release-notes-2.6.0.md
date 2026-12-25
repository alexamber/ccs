# CCS 2.6.0

## Follow Codex agents from their parent conversation

Choose **Agents** in the workspace to see delegated work and read progress as it arrives. For a saved conversation, open **Sessions** (⌘K) and choose **… → View Agents…**. You can inspect the work without reopening the parent.

- Select an agent to read messages, command previews and file changes. Turn off **Follow** to keep your reading position.
- Nested agents stay with their parent. Expand **History** to review finished runs.
- Agents stay read-only throughout. They never become separate sessions or switcher entries.

CCS reads native parent links from local Codex history. It can also link CLI workers when it observes a running worker with a parent thread ID. Workers that finish before detection or have no verified link stay hidden.

Save unfinished prompts before updating. Right-click the CCS menu bar icon and choose **Check for Updates…**.
