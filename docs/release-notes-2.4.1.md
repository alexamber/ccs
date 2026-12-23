# CCS 2.4.1

## Follow an Ask in the workspace

Investigations and analyses appear in **Sessions** as they start. CCS keeps your current window in focus. Simple edits stay in **Asks** unless they need tools or input.

- Choose **Open in workspace** (⌘Return) during a request to follow progress, answer a question, approve a tool or stop the same job. Closing the view leaves it running.
- For Claude research, **Auto** allows specific Slack, Jira and GitHub reads, including searches of private channels you can access. CCS adds no write permissions. Choose **Settings → Ask → Tools → Claude permissions → Manual** to use only your existing rules.

## Continue in the terminal

When a step requires the full terminal, choose **Continue in Codex** or **Continue in Claude**. You can also press **Option-Space**, type `ask:`, select the request and press **Return**.

- **Codex** can keep a pending prompt live when connected to its shared local server. Answer the prompt in the terminal.
- **Claude and standalone Codex** reopen the saved conversation. If the prompt expired, review the last action and type `continue` if needed.

Switching to the workspace keeps your provider. CCS won’t resend the request or approve an action for you.

## Other fixes

- Closing a terminal refreshes Sessions after the client exits. Claude background sessions show **Attach** when available. In an attached terminal, **⌘W** detaches and leaves Claude running.
- New Ask transcripts show your question and quoted selection or screenshot text in a more readable format.
- **Stop** and confirmed **Quit** give the shared Codex server time to interrupt a running Ask. Check the last action before retrying, since a tool may already have completed it.

Finish active work and save unfinished prompts before updating. Choose **Check for Updates** in CCS.
