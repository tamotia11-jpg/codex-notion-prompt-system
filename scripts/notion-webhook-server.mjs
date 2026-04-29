import { createHmac, timingSafeEqual } from "node:crypto";
import { spawn } from "node:child_process";
import http from "node:http";
import fs from "node:fs/promises";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.join(path.dirname(fileURLToPath(import.meta.url)), ".."));
const args = parseArgs(process.argv.slice(2));
const config = await loadConfig(args.config || path.join(root, "config.json"));
await loadDotEnv(path.join(root, ".env"));

const port = Number(process.env.NOTION_WEBHOOK_PORT || config.webhook?.port || 8787);
const stateDir = path.join(root, ".state");
const logDir = path.join(root, ".logs");
const logFile = path.join(logDir, "webhook.log");
const verificationFile = path.join(stateDir, "notion-webhook-verification-token.txt");
const bridgeCommand = path.join(root, "codex-notion.cmd");

let bridgeRunning = false;
let bridgeQueued = false;

await fs.mkdir(stateDir, { recursive: true });
await fs.mkdir(logDir, { recursive: true });

const server = http.createServer(async (request, response) => {
  try {
    if (request.method === "GET" && request.url === "/health") {
      return sendJson(response, 200, { ok: true, service: "codex-notion-webhook" });
    }

    if (request.method !== "POST" || !request.url?.startsWith("/notion-webhook")) {
      return sendJson(response, 404, { ok: false, error: "Not found" });
    }

    const rawBody = await readRequestBody(request);
    const payload = rawBody ? JSON.parse(rawBody) : {};

    if (payload.verification_token) {
      await fs.writeFile(verificationFile, payload.verification_token, "utf8");
      await log(`Received Notion webhook verification token. Stored at ${verificationFile}`);
      return sendJson(response, 200, {
        ok: true,
        message: "Verification token received. Paste it into the Notion webhook verification form.",
        verification_token: payload.verification_token
      });
    }

    if (!(await isTrustedRequest(request, rawBody))) {
      await log("Rejected webhook with invalid signature.");
      return sendJson(response, 401, { ok: false, error: "Invalid signature" });
    }

    const eventType = payload.type || "unknown";
    const entityId = payload.entity?.id || "unknown";
    await log(`Webhook event ${eventType} for ${entityId}`);

    if (shouldTriggerBridge(eventType)) {
      triggerBridgeOnce();
    }

    return sendJson(response, 200, { ok: true, triggered: shouldTriggerBridge(eventType) });
  } catch (error) {
    await log(`ERROR ${error?.stack || error?.message || String(error)}`);
    return sendJson(response, 500, { ok: false, error: error?.message || String(error) });
  }
});

server.listen(port, "127.0.0.1", async () => {
  await log(`Listening on http://127.0.0.1:${port}/notion-webhook`);
  console.log(`Codex Notion webhook server listening on http://127.0.0.1:${port}/notion-webhook`);
  console.log(`Health: http://127.0.0.1:${port}/health`);
  console.log("Expose this with a public HTTPS tunnel, then add that URL in Notion Webhooks.");
});

function shouldTriggerBridge(eventType) {
  return new Set([
    "page.created",
    "page.content_updated",
    "page.properties_updated",
    "data_source.content_updated",
    "database.content_updated"
  ]).has(eventType);
}

function triggerBridgeOnce() {
  if (bridgeRunning) {
    bridgeQueued = true;
    return;
  }

  bridgeRunning = true;
  bridgeQueued = false;

  const child = spawn("cmd.exe", ["/c", bridgeCommand, "-Once"], {
    cwd: root,
    windowsHide: true,
    stdio: ["ignore", "pipe", "pipe"]
  });

  child.stdout.on("data", (chunk) => {
    log(`bridge stdout: ${chunk.toString().trimEnd()}`).catch(() => {});
  });

  child.stderr.on("data", (chunk) => {
    log(`bridge stderr: ${chunk.toString().trimEnd()}`).catch(() => {});
  });

  child.on("error", (error) => {
    log(`bridge spawn error: ${error.message}`).catch(() => {});
  });

  child.on("close", (code) => {
    bridgeRunning = false;
    log(`bridge exited with code ${code}`).catch(() => {});
    if (bridgeQueued) {
      setTimeout(triggerBridgeOnce, 1000);
    }
  });
}

async function isTrustedRequest(request, rawBody) {
  const configuredToken = process.env.NOTION_WEBHOOK_VERIFICATION_TOKEN || await readOptional(verificationFile);
  const signature = request.headers["x-notion-signature"];

  if (!configuredToken) {
    return true;
  }

  if (!signature || Array.isArray(signature)) {
    return false;
  }

  const calculated = `sha256=${createHmac("sha256", configuredToken).update(rawBody).digest("hex")}`;
  const expectedBuffer = Buffer.from(signature);
  const calculatedBuffer = Buffer.from(calculated);

  if (expectedBuffer.length !== calculatedBuffer.length) {
    return false;
  }

  return timingSafeEqual(expectedBuffer, calculatedBuffer);
}

function readRequestBody(request) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    request.on("data", (chunk) => chunks.push(chunk));
    request.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    request.on("error", reject);
  });
}

function sendJson(response, status, value) {
  const body = JSON.stringify(value, null, 2);
  response.writeHead(status, {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(body)
  });
  response.end(body);
}

async function loadDotEnv(envPath) {
  const text = await readOptional(envPath);
  if (!text) return;

  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const index = trimmed.indexOf("=");
    if (index === -1) continue;
    const name = trimmed.slice(0, index).trim();
    let value = trimmed.slice(index + 1).trim();
    if (value.startsWith('"') && value.endsWith('"')) {
      value = value.slice(1, -1);
    }
    if (name && !process.env[name]) {
      process.env[name] = value;
    }
  }
}

async function loadConfig(configPath) {
  try {
    return JSON.parse(await fs.readFile(configPath, "utf8"));
  } catch {
    return {};
  }
}

async function readOptional(file) {
  try {
    return await fs.readFile(file, "utf8");
  } catch {
    return "";
  }
}

async function log(message) {
  await fs.appendFile(logFile, `[${new Date().toISOString()}] ${message}\n`, "utf8");
}

function parseArgs(argv) {
  const parsed = {};
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--config") {
      parsed.config = argv[index + 1];
      index += 1;
    }
  }
  return parsed;
}
