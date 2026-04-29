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
  maxTasksPerPoll: 10
};

const args = parseArgs(process.argv.slice(2));
const config = await loadConfig(args.config);
const serverInfo = { name: "codex-notion-prompt-system", version: "0.1.0" };
let buffer = Buffer.alloc(0);
let processing = Promise.resolve();

process.stdin.on("data", (chunk) => {
  buffer = Buffer.concat([buffer, chunk]);
  processing = processing.then(() => drainMessages()).catch((error) => {
    logError(error);
  });
});

process.stdin.on("end", () => {
  processing.catch((error) => logError(error));
});

async function drainMessages() {
  while (true) {
    const parsed = readMessageFromBuffer(buffer);
    if (!parsed) return;
    buffer = parsed.rest;
    await handleMessage(parsed.message);
  }
}

async function handleMessage(message) {
  if (!message || typeof message !== "object") return;

  if (!Object.prototype.hasOwnProperty.call(message, "id")) {
    return;
  }

  try {
    switch (message.method) {
      case "initialize":
        sendResult(message.id, {
          protocolVersion: message.params?.protocolVersion || "2024-11-05",
          capabilities: {
            tools: {}
          },
          serverInfo
        });
        break;
      case "tools/list":
        sendResult(message.id, { tools: getTools() });
        break;
      case "tools/call":
        sendResult(message.id, await callTool(message.params?.name, message.params?.arguments || {}));
        break;
      case "resources/list":
        sendResult(message.id, { resources: [] });
        break;
      case "prompts/list":
        sendResult(message.id, { prompts: [] });
        break;
      default:
        sendError(message.id, -32601, `Method not found: ${message.method}`);
        break;
    }
  } catch (error) {
    sendError(message.id, -32000, error?.message || String(error));
  }
}

function getTools() {
  return [
    {
      name: "notion_chat_list_pending",
      description: "List pending Codex chat pages from the Notion Codex Chats database.",
      inputSchema: {
        type: "object",
        properties: {
          limit: { type: "number", description: "Maximum number of pending chats to return." }
        }
      }
    },
    {
      name: "notion_chat_get",
      description: "Fetch a Codex chat Notion page as markdown plus key database properties.",
      inputSchema: {
        type: "object",
        required: ["pageId"],
        properties: {
          pageId: { type: "string", description: "Notion page ID from the Codex Chats database." }
        }
      }
    },
    {
      name: "notion_chat_set_status",
      description: "Set the status for a Codex chat page.",
      inputSchema: {
        type: "object",
        required: ["pageId", "status"],
        properties: {
          pageId: { type: "string" },
          status: { type: "string", enum: ["pending", "outlining", "running", "done", "error"] },
          summary: { type: "string" },
          obsidianPath: { type: "string" }
        }
      }
    },
    {
      name: "notion_chat_append_section",
      description: "Append a short section to a Codex chat Notion page body.",
      inputSchema: {
        type: "object",
        required: ["pageId", "title", "body"],
        properties: {
          pageId: { type: "string" },
          title: { type: "string" },
          body: { type: "string" }
        }
      }
    },
    {
      name: "notion_chat_complete",
      description: "Write the strict final Notion output, summary, Obsidian path, and done status.",
      inputSchema: {
        type: "object",
        required: ["pageId", "summary", "obsidianPath"],
        properties: {
          pageId: { type: "string" },
          summary: { type: "string" },
          obsidianPath: { type: "string" },
          body: { type: "string", description: "Optional visible result to append to the page body." }
        }
      }
    },
    {
      name: "notion_chat_error",
      description: "Write a short error result and set the Codex chat page status to error.",
      inputSchema: {
        type: "object",
        required: ["pageId", "summary"],
        properties: {
          pageId: { type: "string" },
          summary: { type: "string" },
          obsidianPath: { type: "string" }
        }
      }
    }
  ];
}

async function callTool(name, input) {
  switch (name) {
    case "notion_chat_list_pending":
      return toolResult(await listPendingChats(Number(input.limit || config.maxTasksPerPoll || 10)));
    case "notion_chat_get":
      return toolResult(await getChat(input.pageId));
    case "notion_chat_set_status":
      await setStatus(input.pageId, input.status, input.summary || "", input.obsidianPath || "");
      return toolResult({ ok: true });
    case "notion_chat_append_section":
      await appendSection(input.pageId, input.title, input.body);
      return toolResult({ ok: true });
    case "notion_chat_complete":
      return toolResult(await completeChat(input.pageId, input.summary, input.obsidianPath, input.body || ""));
    case "notion_chat_error":
      return toolResult(await errorChat(input.pageId, input.summary, input.obsidianPath || ""));
    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

async function listPendingChats(limit) {
  const pageSize = Math.max(1, Math.min(100, limit || 10));
  const body = {
    filter: {
      property: "Status",
      select: { equals: "pending" }
    },
    sorts: [{ timestamp: "created_time", direction: "ascending" }],
    page_size: pageSize
  };

  let result;
  try {
    result = await notion("POST", `/databases/${config.notion.databaseId}/query`, body);
  } catch (error) {
    if (error.status !== 404 || !config.notion.dataSourceId) throw error;
    result = await notion("POST", `/data_sources/${config.notion.dataSourceId}/query`, body);
  }

  return {
    chats: (result.results || []).map((page) => ({
      pageId: page.id,
      title: readTitle(page),
      status: readSelectProperty(page, "Status"),
      mode: readSelectProperty(page, "Mode"),
      summary: readRichTextProperty(page, "Summary"),
      obsidianPath: readRichTextProperty(page, "Obsidian Path"),
      createdTime: page.created_time,
      url: page.url
    }))
  };
}

async function getChat(pageId) {
  const page = await notion("GET", `/pages/${cleanId(pageId)}`);
  const markdown = await getPageMarkdown(cleanId(pageId));
  return {
    pageId: page.id,
    title: readTitle(page),
    status: readSelectProperty(page, "Status"),
    mode: readSelectProperty(page, "Mode"),
    summary: readRichTextProperty(page, "Summary"),
    output: readRichTextProperty(page, "Output"),
    obsidianPath: readRichTextProperty(page, "Obsidian Path"),
    createdTime: page.created_time,
    lastEditedTime: page.last_edited_time,
    url: page.url,
    markdown
  };
}

async function setStatus(pageId, status, summary, obsidianPath) {
  const properties = {
    Status: selectValue(status),
    "Last Run": dateValue(new Date())
  };
  if (summary) properties.Summary = richTextValue(summary);
  if (obsidianPath) properties["Obsidian Path"] = richTextValue(obsidianPath);
  await updatePageProperties(cleanId(pageId), properties);
}

async function completeChat(pageId, summary, obsidianPath, body) {
  const output = strictNotionOutput({ summary, files: obsidianPath, status: "done" });
  if (body) {
    await appendSection(cleanId(pageId), `Codex Result - ${humanStamp(new Date())}`, body);
  }
  await updatePageProperties(cleanId(pageId), {
    Status: selectValue("done"),
    Summary: richTextValue(summary),
    Output: richTextValue(output),
    "Obsidian Path": richTextValue(obsidianPath),
    "Last Run": dateValue(new Date())
  });
  return { ok: true, output };
}

async function errorChat(pageId, summary, obsidianPath) {
  const output = strictNotionOutput({
    summary,
    files: obsidianPath || "No output directory created.",
    status: "error"
  });
  await appendSection(cleanId(pageId), `Codex Error - ${humanStamp(new Date())}`, output);
  const properties = {
    Status: selectValue("error"),
    Summary: richTextValue(summary),
    Output: richTextValue(output),
    "Last Run": dateValue(new Date())
  };
  if (obsidianPath) properties["Obsidian Path"] = richTextValue(obsidianPath);
  await updatePageProperties(cleanId(pageId), properties);
  return { ok: true, output };
}

async function updatePageProperties(pageId, properties) {
  await notion("PATCH", `/pages/${pageId}`, { properties });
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
        paragraph: { rich_text: [{ type: "text", text: { content: chunk } }] }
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

async function notion(method, apiPath, body) {
  const token = process.env.NOTION_TOKEN || config.notion.token;
  if (!token) {
    throw new Error("NOTION_TOKEN is required for the local Notion MCP server.");
  }

  const response = await fetch(`https://api.notion.com/v1${apiPath}`, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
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

function readMessageFromBuffer(input) {
  const headerEnd = input.indexOf("\r\n\r\n");
  if (headerEnd === -1) return null;
  const header = input.slice(0, headerEnd).toString("utf8");
  const lengthMatch = header.match(/Content-Length:\s*(\d+)/i);
  if (!lengthMatch) {
    throw new Error("MCP message missing Content-Length header.");
  }
  const length = Number(lengthMatch[1]);
  const bodyStart = headerEnd + 4;
  const bodyEnd = bodyStart + length;
  if (input.length < bodyEnd) return null;
  const raw = input.slice(bodyStart, bodyEnd).toString("utf8");
  return {
    message: JSON.parse(raw),
    rest: input.slice(bodyEnd)
  };
}

function sendResult(id, result) {
  sendMessage({ jsonrpc: "2.0", id, result });
}

function sendError(id, code, message) {
  sendMessage({ jsonrpc: "2.0", id, error: { code, message } });
}

function sendMessage(message) {
  const json = JSON.stringify(message);
  const bytes = Buffer.byteLength(json, "utf8");
  process.stdout.write(`Content-Length: ${bytes}\r\n\r\n${json}`);
}

function toolResult(value) {
  return {
    content: [
      {
        type: "text",
        text: typeof value === "string" ? value : JSON.stringify(value, null, 2)
      }
    ]
  };
}

function readTitle(page) {
  return richTextToPlain(page.properties?.Name?.title || []).trim();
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
  return {
    rich_text: chunkText(String(value || ""), 1900)
      .slice(0, 90)
      .map((content) => ({ type: "text", text: { content } }))
  };
}

function strictNotionOutput({ summary, files, status }) {
  return [`Summary:`, summary || "(no summary)", "", "Files:", files || "(none)", "", "Status:", status].join("\n");
}

function humanStamp(date) {
  return date.toISOString().replace("T", " ").replace(/\.\d{3}Z$/, " UTC");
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

function cleanId(id) {
  return String(id || "").trim();
}

function parseArgs(argv) {
  const parsed = {};
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--config") {
      parsed.config = argv[index + 1];
      index += 1;
    }
  }
  return parsed;
}

async function loadConfig(configPath) {
  const finalPath = configPath || path.join(process.cwd(), "config.json");
  let loaded = {};
  try {
    loaded = JSON.parse(await fs.readFile(finalPath, "utf8"));
  } catch {
    loaded = {};
  }
  return deepMerge(DEFAULT_CONFIG, loaded);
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

function logError(error) {
  process.stderr.write(`${error?.stack || error?.message || String(error)}\n`);
}
