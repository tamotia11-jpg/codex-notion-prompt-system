# Codex Notion Prompt System

Use Notion as a mobile prompt queue for local Codex runs.

This project lets you write a prompt in a Notion database row, set its status to `pending`, and have a local bridge run Codex CLI against that prompt. The result is written back into Notion. Optional routed prompts can also write durable files into an Obsidian-style vault or another local notes folder.

The default event path is:

```text
Notion webhook -> local webhook receiver -> codex-notion.cmd -Once -> Codex CLI
```

## What You Get

- A Notion database as a mobile Codex inbox.
- One-shot, polling, and webhook-triggered execution modes.
- A local webhook receiver for Notion events.
- An optional LocalTunnel supervisor for public HTTPS webhook delivery.
- A narrow local MCP server for Codex to inspect and update the chat database.
- A Codex plugin package (`.codex-plugin/plugin.json`, `.mcp.json`, and `skills/`) so agents can install, understand, and operate the repo.
- A legacy Codex skill package (`SKILL.md` and `agents/openai.yaml`) for environments that still consume repo-root skills.
- A privacy-first storage model: normal chats stay in Notion, while durable files are written only when explicitly routed.

## Safety Model

This project is designed so that public source can stay generic and private runtime data stays local.

Do not commit:

- `.env`
- `config.json`
- `.logs`
- `.state`
- webhook verification tokens
- local vault content
- personal workspace instructions

The bridge keeps prompt copies, outlines, logs, transcripts, and timestamped run files under `.state\notion-runs`. It does not put those scratch artifacts in your vault.

## Requirements

- Windows PowerShell.
- Node.js on `PATH`.
- npm or npx on `PATH` if you use the included LocalTunnel launcher.
- Codex CLI on `PATH`.
- A Notion integration token.
- A Notion parent page shared with that integration.
- A child Notion database for prompt rows.
- Optional: an Obsidian vault, or any local notes/output folder.

## Quick Start

Clone the repo:

```powershell
git clone https://github.com/tamotia11-jpg/codex-notion-prompt-system.git
cd codex-notion-prompt-system
```

Copy the example config:

```powershell
Copy-Item .\config.example.json .\config.json
```

Create an ignored local `.env` file:

```powershell
Copy-Item .\.env.example .\.env
notepad .\.env
```

Edit `.env`:

```text
NOTION_TOKEN=replace-with-your-notion-token
```

Edit `config.json`:

```powershell
notepad .\config.json
```

Run the doctor:

```powershell
.\codex-notion.cmd -Doctor
```

Create a Notion chat row, write a prompt in the row page body, set `Status` to `pending`, then run:

```powershell
.\codex-notion.cmd -Once
```

If that succeeds, choose either polling or webhook mode below.

## Codex Plugin Package

This repository can be used as a local Codex plugin. The plugin package is intentionally thin: it points Codex at the same bridge scripts, docs, skill instructions, and local MCP launcher that the normal checkout uses.

Plugin files:

| File | Purpose |
| --- | --- |
| `.codex-plugin/plugin.json` | Plugin manifest and Codex UI metadata |
| `.mcp.json` | Registers the local `notion_prompt` MCP server launcher |
| `skills/codex-notion-prompt-system/SKILL.md` | Plugin-scoped operating skill |
| `SKILL.md` | Legacy repo-root skill for non-plugin installs |

The plugin does not bundle secrets or local runtime state. You still need to create ignored local files such as `.env` and `config.json`, and the environment that launches Codex must provide `NOTION_TOKEN` before the MCP server or bridge can access Notion.

## Notion Setup

Create a Notion integration in Notion, copy its internal integration token, and share your parent Notion page with that integration.

Create a parent page, for example:

```text
Codex Notion Prompt System
```

Inside it, create a child database, for example:

```text
Codex Chats
```

Use these database properties:

| Property | Type | Values or purpose |
| --- | --- | --- |
| `Name` | Title | Chat title |
| `Status` | Select | `pending`, `outlining`, `running`, `done`, `error` |
| `Mode` | Select | `full`, `quick`, `file-heavy` |
| `Summary` | Text | Short bridge-written summary |
| `Output` | Text | Strict final bridge output |
| `Obsidian Path` | Text | Optional explicit vault output path |
| `Last Run` | Date | Last bridge execution timestamp |

Recommended view:

- Name: `Pending`
- Filter: `Status` is `pending`
- Sort: created time ascending

## Config

`config.json` is local-only and ignored by Git. Start from `config.example.json`.

```json
{
  "notion": {
    "parentPageId": "replace-with-your-notion-parent-page-id",
    "databaseId": "replace-with-your-codex-chats-database-id",
    "dataSourceId": "replace-with-your-codex-chats-data-source-id",
    "notionVersion": "2022-06-28"
  },
  "vaultRoot": "C:\\Users\\you\\Documents\\Obsidian Vault",
  "workspaceRoot": "C:\\Users\\you\\Projects\\codex-notion-prompt-system",
  "scratchRoot": "C:\\Users\\you\\Projects\\codex-notion-prompt-system\\.state\\notion-runs",
  "pollSeconds": 60,
  "maxTasksPerPoll": 1,
  "notionResultMaxChars": 6000,
  "webhook": {
    "port": 8787
  },
  "codex": {
    "command": "codex",
    "model": "",
    "autoReview": false,
    "outlineSandbox": "",
    "reviewSandbox": "",
    "sandbox": "workspace-write",
    "approvalPolicy": "never"
  }
}
```

Important fields:

- `notion.parentPageId`: ID of the parent page shared with your Notion integration.
- `notion.databaseId`: ID of the `Codex Chats` database.
- `notion.dataSourceId`: Notion data source ID for newer data source query APIs.
- `vaultRoot`: local folder where explicitly routed durable files may be written.
- `workspaceRoot`: local checkout path for this repo.
- `scratchRoot`: local scratch folder for prompts, logs, outlines, and raw run output.
- `codex.command`: usually `codex`; use an absolute path only in your private `config.json`.
- `codex.model`: optional Codex CLI model override.
- `codex.autoReview`: when true, run `codex exec review --uncommitted` after a Codex run creates git changes.
- `codex.outlineSandbox`: optional sandbox override for outline runs.
- `codex.reviewSandbox`: optional sandbox override for auto review runs.
- `codex.sandbox`: sandbox mode for final Codex runs.

## Notion IDs

Notion page and database IDs are usually embedded in Notion URLs. Copy the long UUID-like value from the page or database URL and remove punctuation only if your local setup expects bare IDs.

If you are unsure about `dataSourceId`, you can first try the same value as `databaseId`. The bridge tries the database query endpoint first and falls back to the data source query endpoint when available.

## Tokens

For a temporary shell:

```powershell
$env:NOTION_TOKEN = "replace-with-your-notion-token"
```

For a persistent user environment variable:

```powershell
[Environment]::SetEnvironmentVariable("NOTION_TOKEN", "replace-with-your-notion-token", "User")
```

For a local project file:

```text
NOTION_TOKEN=replace-with-your-notion-token
```

The `.env` approach is often easiest for a local-only bridge. Keep `.env` ignored.

## Running Manually

Check setup:

```powershell
.\codex-notion.cmd -Doctor
```

Process pending rows once:

```powershell
.\codex-notion.cmd -Once
```

Watch by polling:

```powershell
.\codex-notion.cmd
```

Use manual mode first. It is the easiest way to verify Notion access, Codex CLI access, vault paths, and the database schema before introducing webhooks.

## Event-Driven Webhook Mode

Notion cannot call `localhost` directly, so webhook mode needs a public HTTPS URL that forwards to the local receiver.

The local receiver listens at:

```text
http://127.0.0.1:8787/notion-webhook
```

Start the resident supervisor:

```powershell
.\codex-notion-supervisor.cmd start
```

Check or stop it:

```powershell
.\codex-notion-supervisor.cmd status
.\codex-notion-supervisor.cmd stop
```

Choose a LocalTunnel subdomain before starting the tunnel:

```powershell
$env:CODEX_NOTION_TUNNEL_SUBDOMAIN = "your-unique-codex-notion-name"
.\codex-notion-supervisor.cmd start
```

Use this public webhook URL in Notion:

```text
https://your-unique-codex-notion-name.loca.lt/notion-webhook
```

Subscribe to these Notion event types:

- `page.created`
- `page.content_updated`
- `page.properties_updated`
- `data_source.content_updated`

When Notion sends a verification request, the receiver stores the token at:

```text
.state\notion-webhook-verification-token.txt
```

The receiver also returns that token in the HTTP response. Paste it into Notion to verify the subscription.

## Windows Login Auto-Start

Install the resident supervisor as a Windows Startup shortcut:

```powershell
.\install-codex-notion-autostart.cmd
```

Remove the Startup shortcut:

```powershell
.\uninstall-codex-notion-autostart.cmd
```

This uses the user Startup folder. It does not create a Scheduled Task.

## Prompt Metadata

Put metadata at the top of a Notion chat page when you want durable vault output:

```text
Project: Example Project
Area: Personal AI Systems
Type: experiment
Mode: full
```

Routing rules:

- `Project: <name>` -> `01 Projects\<name>\AI Outputs\<task_name>\`
- `Area: <name>` -> `02 Areas\<name>\AI Outputs\<task_name>\`
- `Type: experiment` -> `03 Resources\AI Outputs\Experiments\<task_name>\`
- no category -> chat-only; no vault files
- existing `Obsidian Path` -> use that path after validating it is inside `vaultRoot`

Normal chats should stay chat-only. Use routing only when you actually want durable files or durable knowledge in your vault.

## Output Contract

The bridge writes a strict result into the Notion `Output` property:

```text
Summary:
...

Files:
...

Status:
done
```

For visible page history, the bridge also appends sections to the Notion page body:

- `Codex Outline - ... UTC`
- `Codex Result - ... UTC`
- `Codex Error - ... UTC`

## Codex Sandbox

By default, spawned Codex runs use:

```json
"sandbox": "workspace-write"
```

If Windows sandbox setup fails before PowerShell can start, set this in your private `config.json`:

```json
"sandbox": "danger-full-access"
```

The bridge then uses Codex CLI's no-sandbox execution flag for spawned runs. Use this only when you understand that it allows the spawned Codex process to operate without sandbox restrictions.

You can also set only outline runs differently:

```json
"outlineSandbox": "workspace-write"
```

## Auto Review

Set this in your private `config.json` to review code changes automatically after a Notion-triggered run:

```json
"autoReview": true
```

When enabled, the bridge checks `git status --porcelain` after the final Codex pass. If there are reviewable changes, it runs `codex exec review --uncommitted`, writes `review.md` under the run scratch folder, and includes the review in the Notion result. If there are no git changes, the review pass is skipped.

You can also set only review runs differently:

```json
"reviewSandbox": "danger-full-access"
```

## Local MCP Server

This repo includes a narrow stdio MCP server so Codex can inspect and update only this Notion chat database.

Install it into Codex:

```powershell
.\install-notion-prompt-mcp.cmd
```

Run the server launcher directly:

```powershell
.\notion-prompt-mcp.cmd
```

Exposed tools:

- `notion_chat_list_pending`
- `notion_chat_get`
- `notion_chat_set_status`
- `notion_chat_append_section`
- `notion_chat_complete`
- `notion_chat_error`

The MCP server still requires `NOTION_TOKEN` in the environment used to launch Codex.

## Codex Skill Package

This repository is packaged as a Codex skill.

Skill files:

- `SKILL.md`
- `agents/openai.yaml`

To install as a local skill, clone or copy this repo into your Codex skills directory using this folder name:

```text
codex-notion-prompt-system
```

Then ask Codex to use:

```text
$codex-notion-prompt-system
```

The skill tells Codex how to configure, operate, troubleshoot, and adapt this bridge without loading every source file into context.

## File Map

Top-level launchers:

- `codex-notion.cmd`: main bridge launcher.
- `codex-notion-webhook.cmd`: webhook receiver launcher.
- `codex-notion-tunnel.cmd`: LocalTunnel supervisor launcher.
- `codex-notion-daemon.cmd`: start, stop, status, restart for webhook plus tunnel.
- `codex-notion-supervisor.cmd`: resident supervisor around the daemon.
- `notion-prompt-mcp.cmd`: local MCP launcher.

Scripts:

- `scripts\codex-notion-bridge.ps1`: primary bridge implementation.
- `scripts\codex-notion-bridge.mjs`: Node fallback and reference implementation.
- `scripts\notion-webhook-server.mjs`: local Notion webhook receiver.
- `scripts\notion-prompt-mcp-server.mjs`: local stdio MCP server.
- `scripts\localtunnel-supervisor.ps1`: LocalTunnel child process supervisor.
- `scripts\codex-notion-daemon.ps1`: manages webhook and tunnel services.
- `scripts\codex-notion-supervisor.ps1`: resident daemon supervisor.
- `scripts\env.ps1`: loads local `.env`.
- `scripts\install-notion-prompt-mcp.ps1`: registers MCP with Codex.
- `scripts\install-codex-notion-autostart.ps1`: installs or removes Windows Startup shortcut.

## Troubleshooting

Run the doctor first:

```powershell
.\codex-notion.cmd -Doctor
```

Common issues:

- `NOTION_TOKEN is required`: set `NOTION_TOKEN` in `.env` or your environment.
- `Notion parent page access` fails: share the parent page with your integration.
- `Notion chat database access` fails: check `databaseId`, `dataSourceId`, and database sharing.
- No rows are processed: confirm the row `Status` is exactly `pending`.
- Codex command not found: install Codex CLI or set `codex.command` to the absolute command path in `config.json`.
- Node not found: install Node.js and ensure `node` is on `PATH`.
- Public webhook fails: verify the local receiver is running, the tunnel is running, and Notion uses the `/notion-webhook` URL.
- LocalTunnel URL changes: set `CODEX_NOTION_TUNNEL_SUBDOMAIN` or use a more durable tunnel provider.
- Windows sandbox setup fails: try `codex.sandbox = "danger-full-access"` in local `config.json`.

Useful status commands:

```powershell
.\codex-notion-supervisor.cmd status
.\codex-notion-daemon.cmd status
```

Useful health URLs:

```text
http://127.0.0.1:8787/health
https://your-unique-codex-notion-name.loca.lt/health
```

Logs live under:

```text
.logs\
```

Scratch runs live under:

```text
.state\notion-runs\
```

## Updating

Pull the latest source:

```powershell
git pull
```

Keep your private files:

- `config.json`
- `.env`
- `.state`
- `.logs`

Those files are ignored and should survive source updates.

## Uninstall

Stop the supervisor:

```powershell
.\codex-notion-supervisor.cmd stop
```

Remove Windows login auto-start:

```powershell
.\uninstall-codex-notion-autostart.cmd
```

Remove the local MCP registration:

```powershell
codex mcp remove notion-prompt
```

Delete the local repo folder if you no longer need it.

## Security Notes

- Keep `NOTION_TOKEN` out of Git.
- Use the least Notion access needed.
- Share only the parent page/database used for this workflow with your integration.
- Rotate any token pasted into chat, screenshots, logs, or terminals.
- Review staged files before publishing.
- Treat `danger-full-access` as a convenience for trusted local machines, not as the default for unknown code.

## License

MIT
