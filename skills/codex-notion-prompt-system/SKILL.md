---
name: codex-notion-prompt-system
description: Set up, adapt, troubleshoot, and operate a local Notion-to-Codex prompt bridge that uses Notion as a mobile chat queue, runs Codex CLI locally, optionally writes durable output to an Obsidian-style vault, and exposes a narrow local MCP server. Use when Codex needs to help install this repository, configure Notion IDs and tokens, wire webhooks/tunnels, package the workflow, or explain/modify the bridge source.
---

# Codex Notion Prompt System

Use this skill for the bridge in this repository. The project turns a Notion database into a mobile prompt queue for local Codex CLI runs.

## Core Workflow

1. Read `README.md` for the human setup path and `config.example.json` for the required local settings.
2. Keep secrets out of source control. `NOTION_TOKEN`, webhook verification tokens, logs, state, and local `config.json` files must stay ignored.
3. Treat Notion as input/status only: chat page body in, status/outline/result back out.
4. Treat Obsidian or another vault as curated durable storage. Save files there only when the prompt is explicitly routed with `Project:`, `Area:`, `Type: experiment`, or an existing `Obsidian Path`.
5. Keep scratch artifacts under `.state/notion-runs`; do not route prompts, logs, transcripts, or timestamped run files into durable notes.

## Source Map

- `scripts/codex-notion-bridge.ps1`: main Windows/PowerShell bridge used by `codex-notion.cmd`.
- `scripts/codex-notion-bridge.mjs`: Node fallback/experimental bridge.
- `scripts/notion-webhook-server.mjs`: local webhook receiver that triggers `codex-notion.cmd -Once`.
- `scripts/localtunnel-supervisor.ps1`: optional LocalTunnel process supervisor.
- `scripts/notion-prompt-mcp-server.mjs`: narrow stdio MCP server for the Codex Chats database.
- `scripts/install-notion-prompt-mcp.ps1`: registers the local MCP launcher with Codex.

## Configuration Rules

- Copy `config.example.json` to `config.json` and replace all placeholders.
- Set `vaultRoot` to the user's durable notes/output folder.
- Set `workspaceRoot` to the local checkout of this repository.
- Prefer `codex.command: "codex"` when Codex CLI is on PATH; use an absolute path only in the user's ignored `config.json`.
- If spawned Codex runs fail before PowerShell starts with a Windows sandbox setup error, set the ignored local `config.json` `codex.sandbox` value to `danger-full-access`; the outline run inherits that setting.
- Set `codex.autoReview: true` when Notion-triggered code changes should be followed by `codex exec review --uncommitted`; use `codex.reviewSandbox` only when review runs need a different sandbox mode.
- Set `CODEX_NOTION_TUNNEL_SUBDOMAIN` before launching the tunnel when a stable LocalTunnel subdomain is desired.

## Plugin Notes

- This repository is packaged as a Codex plugin through `.codex-plugin/plugin.json`.
- The plugin exposes this skill from `skills/codex-notion-prompt-system/SKILL.md`.
- The plugin MCP config points `notion_prompt` at `notion-prompt-mcp.cmd`; the user still needs `NOTION_TOKEN` in the launching environment.
- The plugin package does not include private local files such as `.env`, `config.json`, `.logs`, `.state`, or personal workspace instructions.

## Notion Database Contract

Expect a Notion database named something like `Codex Chats` with these properties:

- `Name`
- `Status`: `pending`, `outlining`, `running`, `done`, `error`
- `Mode`: `full`, `quick`, `file-heavy`
- `Summary`
- `Output`
- `Obsidian Path`
- `Last Run`

## Validation

After edits, run:

```powershell
.\codex-notion.cmd -Doctor
```

For syntax-only checks that do not call Notion:

```powershell
node --check scripts\notion-webhook-server.mjs
node --check scripts\notion-prompt-mcp-server.mjs
node --check scripts\codex-notion-bridge.mjs
```

Before publishing, inspect `git status --ignored` and confirm only source, docs, examples, skill metadata, and plugin metadata are staged.
