import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import process from "node:process";

const DEFAULT_CONFIG = {
  notion: {
    parentPageId: "",
    databaseId: "",
    dataSourceId: "",
    notionVersion: "2022-06-28"
  },
  vaultRoot: "",
  workspaceRoot: process.cwd(),
  scratchRoot: "",
  pollSeconds: 60,
  maxTasksPerPoll: 1,
  notionResultMaxChars: 6000,
  codex: {
    command: "codex",
    model: "",
    autoReview: false,
    outlineSandbox: "",
    reviewSandbox: "",
    sandbox: "workspace-write",
    approvalPolicy: "never"
  }
};

const args = parseArgs(process.argv.slice(2));
const config = await loadConfig(args.config);
const once = Boolean(args.once);
const command = args.command || (once ? "once" : "watch");

main().catch((error) => {
  console.error(error?.stack || error?.message || String(error));
  process.exitCode = 1;
});

async function main() {
  if (command === "help") {
    printHelp();
    return;
  }

  if (command === "doctor") {
    const ok = await runDoctor();
    if (!ok) process.exitCode = 1;
    return;
  }

  if (!["once", "watch"].includes(command)) {
    throw new Error(`Unknown command: ${command}`);
  }

  if (!getNotionToken()) {
    throw new Error("NOTION_TOKEN is required. Share the Notion parent page with the integration before running.");
  }

  await assertDirectory(config.vaultRoot, "vaultRoot");
  await assertDirectory(config.workspaceRoot, "workspaceRoot");

  if (command === "once") {
    await pollOnce();
    return;
  }

  console.log(`Watching Notion database ${config.notion.databaseId}. Polling every ${config.pollSeconds}s.`);
  while (true) {
    await pollOnce();
    await sleep(config.pollSeconds * 1000);
  }
}

async function runDoctor() {
  const checks = [];
  const add = (ok, label, detail = "") => {
    checks.push({ ok, label, detail });
    const mark = ok ? "OK " : "ERR";
    console.log(`[${mark}] ${label}${detail ? ` - ${detail}` : ""}`);
  };

  add(true, "Node.js", process.version);

  add(await directoryExists(config.workspaceRoot), "workspaceRoot", config.workspaceRoot);
  add(await directoryExists(config.vaultRoot), "vaultRoot", config.vaultRoot);
  add(Boolean(config.notion.parentPageId), "Notion parent page ID", config.notion.parentPageId || "missing");
  add(Boolean(config.notion.databaseId), "Notion database ID", config.notion.databaseId || "missing");
  add(Boolean(config.notion.dataSourceId), "Notion data source ID", config.notion.dataSourceId || "missing");

  const codexVersion = await spawnCapture(config.codex.command || "codex", ["--version"], config.workspaceRoot)
    .then((result) => result.code === 0 ? (result.stdout || result.stderr).trim() : "")
    .catch(() => "");
  add(Boolean(codexVersion), "Codex CLI", codexVersion || "not found on PATH");

  if (!getNotionToken()) {
    add(false, "NOTION_TOKEN", "not set");
  } else {
    add(true, "NOTION_TOKEN", "set");
    try {
      const page = await notion("GET", `/pages/${config.notion.parentPageId}`);
      add(Boolean(page.id), "Notion parent page access", page.id || "no id returned");
    } catch (error) {
      add(false, "Notion parent page access", shortError(error));
    }

    try {
      await queryPendingPages();
      add(true, "Notion chat database access", config.notion.databaseId);
    } catch (error) {
      add(false, "Notion chat database access", shortError(error));
    }
  }

  const ok = checks.every((check) => check.ok);
  console.log(ok ? "Doctor passed." : "Doctor found setup issues.");
  return ok;
}

async function pollOnce() {
  const pages = await queryPendingPages();
  if (!pages.length) {
    console.log(`[${new Date().toISOString()}] No pending Codex chats.`);
    return;
  }

  for (const page of pages) {
    await processChatPage(page);
  }
}

async function processChatPage(page) {
  const pageId = page.id;
  const title = readTitle(page) || "Untitled Codex Chat";
  const startedAt = new Date();
  let outputDir = "";
  let logFile = "";

  try {
    await updatePageProperties(pageId, {
      Status: selectValue("outlining"),
      "Last Run": dateValue(startedAt)
    });

    const pageMarkdown = await getPageMarkdown(pageId);
    const metadata = parseMetadata(pageMarkdown);
    const mode = chooseMode(page, metadata, pageMarkdown);
    outputDir = await chooseOutputDir(page, title, pageMarkdown, metadata);
    const hasObsidianOutput = Boolean(outputDir);
    const runDir = await chooseRunDir(title, startedAt);
    const outputTarget = hasObsidianOutput ? outputDir : "chat-only; no Obsidian output directory";
    logFile = path.join(runDir, "log.txt");

    await fs.mkdir(path.join(runDir, "runs"), { recursive: true });
    await writeText(path.join(runDir, "prompt.md"), pageMarkdown);
    await appendLog(logFile, `Started ${startedAt.toISOString()}`);
    await appendLog(logFile, `Notion page: ${pageId}`);
    await appendLog(logFile, `Mode: ${mode}`);
    await appendLog(logFile, `Scratch directory: ${runDir}`);
    await appendLog(logFile, `Output target: ${outputTarget}`);

    const runStamp = timestampForPath(startedAt);
    const outlineFile = path.join(runDir, "outline.md");
    const runOutlineFile = path.join(runDir, "runs", `${runStamp}-outline.md`);

    const outlinePrompt = buildOutlinePrompt({ title, pageMarkdown, outputTarget, mode });
    const outline = await runCodex(outlinePrompt, runOutlineFile, logFile, {
      sandbox: outlineSandboxForRun(),
      allowVaultWrite: false
    });
    await writeText(outlineFile, outline);
    await appendSection(pageId, `Codex Outline - ${humanStamp(startedAt)}`, outline);

    await updatePageProperties(pageId, {
      Status: selectValue("running"),
      "Obsidian Path": richTextValue(hasObsidianOutput ? toDisplayPath(outputDir) : ""),
      Summary: richTextValue(firstLines(outline, 3))
    });

    const finalFile = path.join(runDir, "output.md");
    const runFinalFile = path.join(runDir, "runs", `${runStamp}-output.md`);
    const executionPrompt = buildExecutionPrompt({
      title,
      pageMarkdown,
      outputDir,
      mode,
      metadata,
      outline,
      hasObsidianOutput
    });

    const finalMessage = await runCodex(executionPrompt, runFinalFile, logFile, {
      sandbox: config.codex.sandbox,
      allowVaultWrite: hasObsidianOutput
    });
    await writeText(finalFile, finalMessage);

    let reviewMessage = "";
    if (codexAutoReviewEnabled()) {
      if (await hasReviewableChanges(logFile)) {
        const reviewFile = path.join(runDir, "review.md");
        const runReviewFile = path.join(runDir, "runs", `${runStamp}-review.md`);
        const reviewPrompt = buildAutoReviewPrompt({ title, pageMarkdown });
        try {
          reviewMessage = await runCodexReview(reviewPrompt, runReviewFile, logFile, {
            sandbox: reviewSandboxForRun()
          });
          await writeText(reviewFile, reviewMessage);
        } catch (error) {
          reviewMessage = `Auto review failed: ${error?.message || String(error)}`;
          await appendLog(logFile, `WARNING ${reviewMessage}`);
        }
      } else {
        await appendLog(logFile, "Auto review skipped: no reviewable git changes.");
      }
    }

    const summary = summarizeFinal(finalMessage);
    const filesForNotion = hasObsidianOutput
      ? toDisplayPath(outputDir)
      : "No Obsidian output. Chat-only result is in this Notion page.";
    const notionOutput = strictNotionOutput({
      summary,
      files: filesForNotion,
      status: "done"
    });
    const visibleMessage = reviewMessage
      ? `${finalMessage}\n\nCodex auto review:\n${reviewMessage}`
      : finalMessage;
    const visibleResult = `${notionOutput}\n\nCodex message:\n${limitText(visibleMessage, config.notionResultMaxChars)}`;

    await appendSection(pageId, `Codex Result - ${humanStamp(new Date())}`, visibleResult);
    await updatePageProperties(pageId, {
      Status: selectValue("done"),
      Summary: richTextValue(summary),
      Output: richTextValue(notionOutput),
      "Obsidian Path": richTextValue(hasObsidianOutput ? toDisplayPath(outputDir) : ""),
      "Last Run": dateValue(new Date())
    });

    await appendLog(logFile, `Done ${new Date().toISOString()}`);
    console.log(`Done: ${title} -> ${outputTarget}`);
  } catch (error) {
    const message = error?.message || String(error);
    console.error(`Error processing ${title}: ${message}`);

    if (logFile) {
      await appendLog(logFile, `ERROR ${new Date().toISOString()}: ${message}`).catch(() => {});
    }

  const notionOutput = strictNotionOutput({
    summary: limitText(message, 700),
    files: outputDir ? toDisplayPath(outputDir) : "No Obsidian output directory created.",
    status: "error"
  });

    await appendSection(pageId, `Codex Error - ${humanStamp(new Date())}`, notionOutput).catch(() => {});
    await updatePageProperties(pageId, {
      Status: selectValue("error"),
      Summary: richTextValue(limitText(message, 700)),
      Output: richTextValue(notionOutput),
      ...(outputDir ? { "Obsidian Path": richTextValue(toDisplayPath(outputDir)) } : {}),
      "Last Run": dateValue(new Date())
    }).catch(() => {});
  }
}

function buildOutlinePrompt({ title, pageMarkdown, outputTarget, mode }) {
  return [
    "You are preparing a concise execution outline for a Notion-sourced Codex chat.",
    "Do not make file edits. Do not run commands unless absolutely necessary to understand the prompt.",
    "Return only these sections: Understanding, Plan, Outputs, Assumptions.",
    "Keep it under 20 lines.",
    "",
    `Chat title: ${title}`,
    `Mode: ${mode}`,
    `Output target: ${outputTarget}`,
    "",
    "Notion page content:",
    pageMarkdown
  ].join("\n");
}

function buildExecutionPrompt({ title, pageMarkdown, outputDir, mode, metadata, outline, hasObsidianOutput }) {
  const outputRule = hasObsidianOutput
    ? "An explicit Obsidian output directory was requested. Save only durable user-requested deliverables there. If the prompt establishes durable context, sort it into the normal existing project, area, or resource note and mark only that specific entry with *ACQUIRED FROM NOTION*. Do not create a central Notion-acquired context note. Do not save prompt.md, outline.md, log.txt, timestamped run files, transcripts, or bridge scratch artifacts there."
    : "No Obsidian output directory was requested. Treat this like a normal Codex chat: answer the prompt, but do not create or update Obsidian notes/files for this chat.";
  const outputTarget = hasObsidianOutput ? outputDir : "chat-only; no Obsidian output directory";

  return [
    "You are executing a prompt that came from the user's Notion mobile prompt page.",
    "",
    "System boundaries:",
    "- Notion is only the input/status surface. Do not create Notion pages or store durable knowledge in Notion.",
    "- Obsidian is a curated memory/output system, not a transcript or scratch dump.",
    `- ${outputRule}`,
    "- Avoid destructive commands.",
    "- Keep your final response concise because it will be copied back into Notion.",
    "",
    `Chat title: ${title}`,
    `Mode: ${mode}`,
    `Project metadata: ${metadata.project || "none"}`,
    `Area metadata: ${metadata.area || "none"}`,
    `Type metadata: ${metadata.type || "none"}`,
    `Output target: ${outputTarget}`,
    "",
    "Execution outline already shown to the user in Notion:",
    outline,
    "",
    "Notion page content to treat as the user prompt/conversation:",
    pageMarkdown
  ].join("\n");
}

function buildAutoReviewPrompt({ title, pageMarkdown }) {
  return [
    "This is an automatic review pass for a Codex run triggered from Notion.",
    "Review the uncommitted changes in the current repository.",
    "Prioritize bugs, regressions, security issues, data loss, and missing tests.",
    "If there are no findings, say that clearly and keep the response concise.",
    "",
    `Original Notion chat title: ${title}`,
    "",
    "Original Notion prompt:",
    pageMarkdown
  ].join("\n");
}

async function runCodex(prompt, outputLastMessageFile, logFile, options = {}) {
  const codex = config.codex || {};
  const command = codex.command || "codex";
  const runArgs = [
    "exec",
    "-C",
    config.workspaceRoot
  ];

  if (options.allowVaultWrite) {
    runArgs.push("--add-dir", config.vaultRoot);
  }

  pushSandboxArgs(runArgs, options.sandbox || codex.sandbox || "workspace-write");
  runArgs.push("--output-last-message", outputLastMessageFile);

  if (codex.model) {
    runArgs.push("--model", codex.model);
  }

  runArgs.push("-");
  await appendLog(logFile, `codex ${runArgs.join(" ")}`);

  const { stdout, stderr, code } = await spawnWithInput(command, runArgs, prompt, config.workspaceRoot);
  await appendLog(logFile, stdout);
  await appendLog(logFile, stderr);

  if (code !== 0) {
    throw new Error(`codex exited with code ${code}: ${limitText(stderr || stdout, 2000)}`);
  }

  try {
    return (await fs.readFile(outputLastMessageFile, "utf8")).trim();
  } catch {
    return stdout.trim();
  }
}

async function runCodexReview(prompt, outputLastMessageFile, logFile, options = {}) {
  const codex = config.codex || {};
  const command = codex.command || "codex";
  const runArgs = ["exec", "review", "--uncommitted"];

  pushSandboxArgs(runArgs, options.sandbox || codex.sandbox || "workspace-write");
  runArgs.push("--output-last-message", outputLastMessageFile);

  if (codex.model) {
    runArgs.push("--model", codex.model);
  }

  runArgs.push("-");
  await appendLog(logFile, `codex ${runArgs.join(" ")}`);

  const { stdout, stderr, code } = await spawnWithInput(command, runArgs, prompt, config.workspaceRoot);
  await appendLog(logFile, stdout);
  await appendLog(logFile, stderr);

  if (code !== 0) {
    throw new Error(`codex review exited with code ${code}: ${limitText(stderr || stdout, 2000)}`);
  }

  try {
    return (await fs.readFile(outputLastMessageFile, "utf8")).trim();
  } catch {
    return stdout.trim();
  }
}

function pushSandboxArgs(runArgs, sandbox) {
  if (sandbox === "danger-full-access") {
    runArgs.push("--dangerously-bypass-approvals-and-sandbox");
  } else if (sandbox === "full-auto") {
    runArgs.push("--full-auto");
  } else {
    runArgs.push("--sandbox", sandbox);
  }
}

function spawnWithInput(command, runArgs, input, cwd) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, runArgs, spawnOptions(command, cwd, ["pipe", "pipe", "pipe"]));
    let stdout = "";
    let stderr = "";

    child.stdout.on("data", (chunk) => {
      const text = chunk.toString();
      stdout += text;
      process.stdout.write(text);
    });
    child.stderr.on("data", (chunk) => {
      const text = chunk.toString();
      stderr += text;
      process.stderr.write(text);
    });
    child.on("error", reject);
    child.on("close", (code) => resolve({ stdout, stderr, code }));
    child.stdin.write(input);
    child.stdin.end();
  });
}

function spawnCapture(command, runArgs, cwd) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, runArgs, spawnOptions(command, cwd, ["ignore", "pipe", "pipe"]));
    let stdout = "";
    let stderr = "";

    child.stdout.on("data", (chunk) => {
      stdout += chunk.toString();
    });
    child.stderr.on("data", (chunk) => {
      stderr += chunk.toString();
    });
    child.on("error", reject);
    child.on("close", (code) => resolve({ stdout, stderr, code }));
  });
}

async function hasReviewableChanges(logFile) {
  try {
    const result = await spawnCapture("git", ["-C", config.workspaceRoot, "status", "--porcelain"], config.workspaceRoot);
    if (result.code !== 0) {
      await appendLog(logFile, `Auto review skipped: git status failed: ${(result.stderr || result.stdout).trim()}`);
      return false;
    }
    return Boolean(result.stdout.trim());
  } catch (error) {
    await appendLog(logFile, `Auto review skipped: git was not available: ${error?.message || String(error)}`);
    return false;
  }
}

async function queryPendingPages() {
  const body = {
    filter: {
      property: "Status",
      select: { equals: "pending" }
    },
    sorts: [{ timestamp: "created_time", direction: "ascending" }],
    page_size: config.maxTasksPerPoll
  };

  try {
    const result = await notion("POST", `/databases/${config.notion.databaseId}/query`, body);
    return result.results || [];
  } catch (error) {
    if (error.status !== 404 || !config.notion.dataSourceId) {
      throw error;
    }

    const result = await notion("POST", `/data_sources/${config.notion.dataSourceId}/query`, body);
    return result.results || [];
  }
}

async function getPageMarkdown(pageId) {
  const blocks = await getBlockChildren(pageId);
  const lines = [];
  for (const block of blocks) {
    lines.push(await blockToMarkdown(block, 0));
  }
  return lines.filter(Boolean).join("\n").trim();
}

async function getBlockChildren(blockId) {
  const results = [];
  let cursor = undefined;

  do {
    const query = cursor ? `?page_size=100&start_cursor=${encodeURIComponent(cursor)}` : "?page_size=100";
    const response = await notion("GET", `/blocks/${blockId}/children${query}`);
    results.push(...(response.results || []));
    cursor = response.has_more ? response.next_cursor : undefined;
  } while (cursor);

  return results;
}

async function blockToMarkdown(block, depth) {
  const indent = "  ".repeat(depth);
  const data = block[block.type] || {};
  const text = richTextToPlain(data.rich_text || []);
  let current = "";

  switch (block.type) {
    case "paragraph":
      current = text ? `${indent}${text}` : "";
      break;
    case "heading_1":
      current = `${indent}# ${text}`;
      break;
    case "heading_2":
      current = `${indent}## ${text}`;
      break;
    case "heading_3":
      current = `${indent}### ${text}`;
      break;
    case "bulleted_list_item":
      current = `${indent}- ${text}`;
      break;
    case "numbered_list_item":
      current = `${indent}1. ${text}`;
      break;
    case "to_do":
      current = `${indent}- [${data.checked ? "x" : " "}] ${text}`;
      break;
    case "quote":
      current = `${indent}> ${text}`;
      break;
    case "code":
      current = `${indent}\`\`\`${data.language || ""}\n${text}\n${indent}\`\`\``;
      break;
    case "callout":
      current = `${indent}${text}`;
      break;
    case "child_page":
      current = `${indent}# ${data.title || "Child page"}`;
      break;
    case "child_database":
      current = `${indent}[database: ${data.title || "Untitled database"}]`;
      break;
    case "divider":
      current = `${indent}---`;
      break;
    default:
      current = text ? `${indent}${text}` : "";
      break;
  }

  if (block.has_children && block.type !== "child_database") {
    const children = await getBlockChildren(block.id);
    const childMarkdown = [];
    for (const child of children) {
      childMarkdown.push(await blockToMarkdown(child, depth + 1));
    }
    return [current, ...childMarkdown].filter(Boolean).join("\n");
  }

  return current;
}

async function appendSection(pageId, title, body) {
  const children = [
    {
      object: "block",
      type: "heading_2",
      heading_2: { rich_text: [{ type: "text", text: { content: limitText(title, 1800) } }] }
    },
    ...textToParagraphBlocks(body)
  ];

  for (const chunk of chunkArray(children, 90)) {
    await notion("PATCH", `/blocks/${pageId}/children`, { children: chunk });
  }
}

function textToParagraphBlocks(text) {
  const paragraphs = String(text || "").split(/\n{2,}/).map((part) => part.trim()).filter(Boolean);
  const blocks = [];

  for (const paragraph of paragraphs) {
    for (const chunk of chunkText(paragraph, 1800)) {
      blocks.push({
        object: "block",
        type: "paragraph",
        paragraph: {
          rich_text: [{ type: "text", text: { content: chunk } }]
        }
      });
    }
  }

  if (!blocks.length) {
    blocks.push({
      object: "block",
      type: "paragraph",
      paragraph: { rich_text: [{ type: "text", text: { content: "(empty)" } }] }
    });
  }

  return blocks.slice(0, 95);
}

async function updatePageProperties(pageId, properties) {
  await notion("PATCH", `/pages/${pageId}`, { properties });
}

async function notion(method, apiPath, body) {
  const response = await fetch(`https://api.notion.com/v1${apiPath}`, {
    method,
    headers: {
      Authorization: `Bearer ${getNotionToken()}`,
      "Notion-Version": config.notion.notionVersion || "2022-06-28",
      "Content-Type": "application/json"
    },
    body: body ? JSON.stringify(body) : undefined
  });

  const text = await response.text();
  const json = text ? JSON.parse(text) : {};

  if (!response.ok) {
    const error = new Error(`Notion API ${response.status} ${response.statusText}: ${text}`);
    error.status = response.status;
    throw error;
  }

  return json;
}

async function chooseOutputDir(page, title, pageMarkdown, metadata) {
  const existing = readRichTextProperty(page, "Obsidian Path").trim();
  if (existing) {
    const existingAbs = path.isAbsolute(existing) ? existing : path.join(config.vaultRoot, existing);
    ensureUnderVault(existingAbs);
    await fs.mkdir(existingAbs, { recursive: true });
    return existingAbs;
  }

  const taskName = safeSegment(title || firstMeaningfulLine(pageMarkdown) || "codex-chat");
  let base;

  if (metadata.project) {
    base = path.join(config.vaultRoot, "01 Projects", safeSegment(metadata.project), "AI Outputs");
  } else if (metadata.area) {
    base = path.join(config.vaultRoot, "02 Areas", safeSegment(metadata.area), "AI Outputs");
  } else if ((metadata.type || "").toLowerCase() === "experiment") {
    base = path.join(config.vaultRoot, "03 Resources", "AI Outputs", "Experiments");
  } else {
    return "";
  }

  ensureUnderVault(base);
  let outputDir = path.join(base, taskName);

  if (await exists(outputDir)) {
    const suffix = timestampForPath(new Date());
    outputDir = path.join(base, `${taskName}-${suffix}`);
  }

  ensureUnderVault(outputDir);
  await fs.mkdir(outputDir, { recursive: true });
  return outputDir;
}

async function chooseRunDir(title, startedAt) {
  const scratchRoot = config.scratchRoot || path.join(config.workspaceRoot, ".state", "notion-runs");
  ensureUnderWorkspace(scratchRoot);
  await fs.mkdir(scratchRoot, { recursive: true });

  const taskName = safeSegment(title || "codex-chat");
  const stem = `${timestampForPath(startedAt)}-${taskName}`;
  let runDir = path.join(scratchRoot, stem);
  let counter = 2;
  while (await exists(runDir)) {
    runDir = path.join(scratchRoot, `${stem}-${counter}`);
    counter += 1;
  }

  await fs.mkdir(runDir, { recursive: true });
  return runDir;
}

function parseMetadata(markdown) {
  const metadata = {};
  for (const line of String(markdown || "").split(/\r?\n/)) {
    const match = line.match(/^\s*(Project|Area|Type|Mode):\s*(.+?)\s*$/i);
    if (match) {
      metadata[match[1].toLowerCase()] = match[2].trim();
    }
  }
  return metadata;
}

function chooseMode(page, metadata, markdown) {
  if (metadata.mode) return metadata.mode.toLowerCase();
  const propMode = readSelectProperty(page, "Mode");
  if (propMode) return propMode.toLowerCase();
  if (/\bfile-heavy\b/i.test(markdown)) return "file-heavy";
  if (/\bquick\b/i.test(markdown)) return "quick";
  if (/\bfull\b/i.test(markdown)) return "full";
  return "full";
}

function readTitle(page) {
  const title = page.properties?.Name?.title || [];
  return richTextToPlain(title).trim();
}

function readSelectProperty(page, propertyName) {
  return page.properties?.[propertyName]?.select?.name || "";
}

function readRichTextProperty(page, propertyName) {
  return richTextToPlain(page.properties?.[propertyName]?.rich_text || []);
}

function richTextToPlain(richText) {
  return (richText || []).map((item) => item.plain_text || item.text?.content || "").join("");
}

function selectValue(name) {
  return { select: { name } };
}

function dateValue(date) {
  return { date: { start: date.toISOString() } };
}

function richTextValue(value) {
  return { rich_text: chunkText(String(value || ""), 1900).slice(0, 90).map((content) => ({ type: "text", text: { content } })) };
}

function strictNotionOutput({ summary, files, status }) {
  return [`Summary:`, summary || "(no summary)", "", "Files:", files || "(none)", "", "Status:", status].join("\n");
}

function summarizeFinal(finalMessage) {
  const lines = String(finalMessage || "")
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .filter((line) => !/^```/.test(line));
  return limitText(lines.slice(0, 5).join("\n") || "Completed.", 1200);
}

function firstLines(text, count) {
  return String(text || "").split(/\r?\n/).filter(Boolean).slice(0, count).join("\n");
}

function firstMeaningfulLine(text) {
  return String(text || "").split(/\r?\n/).map((line) => line.trim()).find(Boolean) || "";
}

function toDisplayPath(absPath) {
  return absPath;
}

function safeSegment(value) {
  const cleaned = String(value || "untitled")
    .trim()
    .replace(/[<>:"/\\|?*\x00-\x1F]/g, "-")
    .replace(/\s+/g, " ")
    .replace(/\.+$/g, "")
    .slice(0, 90)
    .trim();
  return cleaned && cleaned !== "." && cleaned !== ".." ? cleaned : "untitled";
}

function timestampForPath(date) {
  const pad = (number) => String(number).padStart(2, "0");
  return [
    date.getFullYear(),
    pad(date.getMonth() + 1),
    pad(date.getDate()),
    "-",
    pad(date.getHours()),
    pad(date.getMinutes()),
    pad(date.getSeconds())
  ].join("");
}

function humanStamp(date) {
  return date.toISOString().replace("T", " ").replace(/\.\d{3}Z$/, " UTC");
}

function ensureUnderVault(targetPath) {
  const relative = path.relative(config.vaultRoot, targetPath);
  if (relative.startsWith("..") || path.isAbsolute(relative)) {
    throw new Error(`Refusing to write outside vaultRoot: ${targetPath}`);
  }
}

function ensureUnderWorkspace(targetPath) {
  const relative = path.relative(config.workspaceRoot, targetPath);
  if (relative.startsWith("..") || path.isAbsolute(relative)) {
    throw new Error(`Refusing to write scratch artifacts outside workspaceRoot: ${targetPath}`);
  }
}

function outlineSandboxForRun() {
  const codex = config.codex || {};
  if (codex.outlineSandbox) return codex.outlineSandbox;
  if (codex.sandbox === "danger-full-access") return "danger-full-access";
  return "workspace-write";
}

function reviewSandboxForRun() {
  const codex = config.codex || {};
  if (codex.reviewSandbox) return codex.reviewSandbox;
  return codex.sandbox || "workspace-write";
}

function codexAutoReviewEnabled() {
  const value = config.codex?.autoReview;
  return value === true || ["1", "true", "yes", "on"].includes(String(value || "").trim().toLowerCase());
}

function spawnOptions(command, cwd, stdio) {
  return {
    cwd,
    stdio,
    windowsHide: true,
    shell: process.platform === "win32" && /\.(cmd|bat)$/i.test(command)
  };
}

async function assertDirectory(dir, label) {
  const stat = await fs.stat(dir).catch(() => null);
  if (!stat?.isDirectory()) {
    throw new Error(`${label} is not a directory: ${dir}`);
  }
}

async function exists(target) {
  return Boolean(await fs.stat(target).catch(() => null));
}

async function directoryExists(target) {
  const stat = await fs.stat(target).catch(() => null);
  return Boolean(stat?.isDirectory());
}

async function writeText(file, text) {
  await fs.mkdir(path.dirname(file), { recursive: true });
  await fs.writeFile(file, text, "utf8");
}

async function appendLog(file, text) {
  if (!file) return;
  await fs.mkdir(path.dirname(file), { recursive: true });
  await fs.appendFile(file, `${text || ""}\n`, "utf8");
}

function limitText(text, maxChars) {
  const value = String(text || "");
  if (value.length <= maxChars) return value;
  return `${value.slice(0, Math.max(0, maxChars - 120))}\n\n[Truncated for Notion. Full output is in Obsidian.]`;
}

function chunkText(text, size) {
  const value = String(text || "");
  if (!value) return [""];
  const chunks = [];
  for (let index = 0; index < value.length; index += size) {
    chunks.push(value.slice(index, index + size));
  }
  return chunks;
}

function chunkArray(array, size) {
  const chunks = [];
  for (let index = 0; index < array.length; index += size) {
    chunks.push(array.slice(index, index + size));
  }
  return chunks;
}

function parseArgs(argv) {
  const parsed = {};
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (["once", "watch", "doctor", "help"].includes(arg)) {
      parsed.command = arg;
    } else if (arg === "--once") {
      parsed.once = true;
    } else if (arg === "--config") {
      parsed.config = argv[index + 1];
      index += 1;
    } else if (arg === "--help" || arg === "-h") {
      parsed.command = "help";
    }
  }
  return parsed;
}

function printHelp() {
  console.log(`Codex Notion Prompt Bridge

Usage:
  node scripts/codex-notion-bridge.mjs doctor [--config config.json]
  node scripts/codex-notion-bridge.mjs once [--config config.json]
  node scripts/codex-notion-bridge.mjs watch [--config config.json]

Commands:
  doctor  Check local paths, Codex CLI, NOTION_TOKEN, and Notion access.
  once    Process pending Notion chats once and exit.
  watch   Continuously poll for pending Notion chats.
`);
}

function shortError(error) {
  return limitText(error?.message || String(error), 400).replace(/\s+/g, " ");
}

async function loadConfig(configPath) {
  let loaded = {};
  const finalPath = configPath || path.join(process.cwd(), "config.json");
  try {
    loaded = JSON.parse(await fs.readFile(finalPath, "utf8"));
  } catch (error) {
    if (configPath) {
      throw error;
    }
  }

  const merged = deepMerge(DEFAULT_CONFIG, loaded);
  merged.pollSeconds = Number(process.env.CODEX_NOTION_POLL_SECONDS || merged.pollSeconds || 60);
  merged.maxTasksPerPoll = Number(process.env.CODEX_NOTION_MAX_TASKS || merged.maxTasksPerPoll || 1);
  merged.notionResultMaxChars = Number(merged.notionResultMaxChars || 6000);
  if (!merged.scratchRoot) {
    merged.scratchRoot = path.join(merged.workspaceRoot, ".state", "notion-runs");
  }
  if (process.env.CODEX_COMMAND) {
    merged.codex.command = process.env.CODEX_COMMAND;
  }
  return merged;
}

function deepMerge(base, override) {
  const result = { ...base };
  for (const [key, value] of Object.entries(override || {})) {
    if (value && typeof value === "object" && !Array.isArray(value)) {
      result[key] = deepMerge(base[key] || {}, value);
    } else {
      result[key] = value;
    }
  }
  return result;
}

function getNotionToken() {
  return process.env.NOTION_TOKEN || config.notion.token || "";
}
