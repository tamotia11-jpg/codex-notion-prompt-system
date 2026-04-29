# Codex Notion Prompt System

A local bridge for using Notion as a mobile prompt queue for Codex. Notion provides the prompt, status, outline, and final result surface; Codex runs locally; durable files can be written to an Obsidian-style vault only when a prompt is explicitly routed.

The default path is event driven:

```text
Notion webhook -> local receiver -> codex-notion.cmd -Once -> Codex CLI
```

## What It Does

- Reads `pending` rows from a Notion database.
- Converts the Notion page body into markdown.
- Adds a short Codex outline back to the page.
- Runs a fresh `codex exec` session locally.
- Writes the final summary/result back to Notion.
- Keeps normal chats chat-only.
- Writes durable vault output only for routed prompts.
- Stores scratch prompts, logs, and run outputs under `.state\notion-runs`.

## Repository Layout

- `codex-notion.cmd`: main Windows launcher.
- `codex-notion-webhook.cmd`: local webhook receiver launcher.
- `codex-notion-tunnel.cmd`: optional LocalTunnel launcher.
- `codex-notion-daemon.cmd`: starts/stops the webhook receiver and tunnel once.
- `codex-notion-supervisor.cmd`: keeps the event path alive.
- `notion-prompt-mcp.cmd`: local stdio MCP launcher.
- `scripts\codex-notion-bridge.ps1`: primary bridge implementation.
- `scripts\codex-notion-bridge.mjs`: Node fallback/experimental bridge.
- `scripts\notion-webhook-server.mjs`: local Notion webhook receiver.
- `scripts\notion-prompt-mcp-server.mjs`: narrow MCP server for the Notion chat database.
- `SKILL.md`: Codex skill instructions for adapting and operating this repo.

## Prerequisites

- Windows PowerShell.
- Node.js on `PATH`.
- Codex CLI on `PATH`.
- A Notion integration token.
- A Notion page shared with that integration.
- A child Notion database for prompt rows.
- Optional: an Obsidian vault or any local folder you want to use for durable outputs.

## Notion Setup

Create a parent page, then add a child database such as `Codex Chats`.

Recommended database properties:

- `Name`
- `Status`: `pending`, `outlining`, `running`, `done`, `error`
- `Mode`: `full`, `quick`, `file-heavy`
- `Summary`
- `Output`
- `Obsidian Path`
- `Last Run`

Copy the parent page ID, database ID, and data source ID into your local config.

## Local Config

Copy the example config:

```powershell
Copy-Item .\config.example.json .\config.json
```

Then edit `config.json`:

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
    "sandbox": "workspace-write",
    "approvalPolicy": "never"
  }
}
```

Set your Notion token in the environment:

```powershell
$env:NOTION_TOKEN = "replace-with-your-notion-token"
```

To persist it for future shells:

```powershell
[Environment]::SetEnvironmentVariable("NOTION_TOKEN", "replace-with-your-notion-token", "User")
```

You can also create an ignored local `.env` file:

```text
NOTION_TOKEN=replace-with-your-notion-token
```

## Run Manually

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

## Event-Driven Webhook

Start the resident supervisor:

```powershell
.\codex-notion-supervisor.cmd start
```

Check or stop it:

```powershell
.\codex-notion-supervisor.cmd status
.\codex-notion-supervisor.cmd stop
```

The local webhook endpoint is:

```text
http://127.0.0.1:8787/notion-webhook
```

Notion webhooks require a public HTTPS URL. This repo includes an optional LocalTunnel launcher. Choose a unique subdomain before starting it:

```powershell
$env:CODEX_NOTION_TUNNEL_SUBDOMAIN = "your-unique-codex-notion-name"
.\codex-notion-supervisor.cmd start
```

Then subscribe the resulting public webhook URL in Notion:

```text
https://your-unique-codex-notion-name.loca.lt/notion-webhook
```

Use these event types:

- `page.created`
- `page.content_updated`
- `page.properties_updated`
- `data_source.content_updated`

When Notion sends the verification request, the receiver stores the token in `.state\notion-webhook-verification-token.txt` and returns it in the HTTP response. Paste that token into Notion to verify the subscription.

## Prompt Metadata

Put metadata at the top of a Notion chat page when you want durable vault output:

```text
Project: Example Project
Area: Personal AI Systems
Type: experiment
Mode: full
```

Routing:

- `Project: <name>` -> `01 Projects/<name>/AI Outputs/<task_name>/`
- `Area: <name>` -> `02 Areas/<name>/AI Outputs/<task_name>/`
- `Type: experiment` -> `03 Resources/AI Outputs/Experiments/<task_name>/`
- no category -> chat-only; no vault files

The bridge does not store `prompt.md`, `log.txt`, `outline.md`, timestamped run outputs, or transcripts in the vault. Those stay under `.state\notion-runs`.

## Codex Sandbox

By default, spawned Codex runs use `workspace-write`. If Windows sandbox setup fails before shell commands can start, set the local ignored `config.json` value `codex.sandbox` to `danger-full-access`. The bridge then uses Codex CLI's no-sandbox execution flag for both the outline and final run, which allows tools such as PowerShell to launch normally.

## Local MCP

This repo includes a narrow local stdio MCP server so Codex can inspect and update the `Codex Chats` database without a general-purpose Notion plugin.

Install it into Codex:

```powershell
.\install-notion-prompt-mcp.cmd
```

Server launcher:

```powershell
.\notion-prompt-mcp.cmd
```

MCP tools exposed:

- `notion_chat_list_pending`
- `notion_chat_get`
- `notion_chat_set_status`
- `notion_chat_append_section`
- `notion_chat_complete`
- `notion_chat_error`

## Codex Skill

This repository is also packaged as a Codex skill. `SKILL.md` gives Codex concise operating instructions, and `agents/openai.yaml` provides UI metadata.

To use it as a local skill, clone or copy this repository into your Codex skills directory with the folder name `codex-notion-prompt-system`.

## Security Notes

- Do not commit `.env`, `config.json`, `.state`, `.logs`, or webhook verification tokens.
- Keep Notion integration tokens in environment variables or ignored local files.
- Use the least Notion access needed: share only the parent page/database used for this workflow.
- Rotate any token that was pasted into chat, logs, screenshots, or terminals.
- Review staged files before publishing.

## License

MIT
