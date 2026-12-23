# CCS 2.4.3

## MCP credentials in the workspace

If your shell already exports a key named in your personal Claude or Codex MCP configuration, CCS can now supply it automatically when it starts a provider process. This includes workspace Asks and conversations resumed from history.

- **Use shell variables for MCP** is on by default in **Settings → Providers**. Turn it off to stop future imports.
- If a project or plugin still reports a missing variable, choose **Extra names…** and enter its name under Claude or Codex. For example, enter `SERVICE_API_KEY`. Never paste a token. CCS checks the name against your shell before saving it.
- After changing a key, end the affected session and resume it. Attaching to a running Claude job or shared Codex server keeps its original environment.

CCS saves only the extra names. Imported variables are available to that provider and its child processes across projects. Folder trust and tool approvals still apply.

Finish active work and save unfinished prompts before updating. Choose **Check for Updates** in CCS.
