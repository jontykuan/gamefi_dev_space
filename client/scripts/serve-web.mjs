#!/usr/bin/env node
/**
 * U-21a Gated Web Server (Invariant #5):
 * Enforces the exact same release-gate.mjs check as build & package before serving client/web.
 * Stamps X-Aether-Release-Mode: DEV-ONLY (or PRODUCTION) on every HTTP response header.
 */
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { verifyReleaseGate } from "./release-gate.mjs";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(scriptDir, "..");
const webDir = path.join(clientDir, "web");

const MIME_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".wasm": "application/wasm",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ico": "image/x-icon",
};

export async function startGatedWebServer(options = {}) {
  const port = Number(options.port ?? process.env.PORT ?? 3000);
  const host = options.host ?? process.env.HOST ?? "127.0.0.1";
  const deploymentsPath = options.deploymentsPath ?? path.join(webDir, "deployments.json");
  const gate = await verifyReleaseGate({
    deploymentsPath,
    env: options.env ?? process.env,
    fetchImpl: options.fetchImpl ?? globalThis.fetch,
    stage: "serve:web",
  });

  const server = http.createServer((req, res) => {
    const reqPath = (req.url || "/").split("?")[0];
    const relPath = reqPath === "/" ? "index.html" : reqPath.replace(/^\/+/, "");
    const absPath = path.resolve(webDir, relPath);
    if (!absPath.startsWith(webDir) || !fs.existsSync(absPath) || fs.statSync(absPath).isDirectory()) {
      res.writeHead(404, {
        "Content-Type": "text/plain; charset=utf-8",
        "X-Aether-Release-Mode": gate.releaseMode,
      });
      res.end("Not Found");
      return;
    }
    const ext = path.extname(absPath).toLowerCase();
    res.writeHead(200, {
      "Content-Type": MIME_TYPES[ext] || "application/octet-stream",
      "X-Aether-Release-Mode": gate.releaseMode,
      "X-Aether-Target-Chain": String(gate.targetChainId),
    });
    fs.createReadStream(absPath).pipe(res);
  });

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => resolve());
  });
  const addr = server.address();
  const actualPort = typeof addr === "object" && addr ? addr.port : port;
  return { server, gate, url: `http://${host}:${actualPort}` };
}

const isMain = process.argv[1] && path.basename(process.argv[1]) === "serve-web.mjs";
if (isMain) {
  startGatedWebServer()
    .then(({ gate, url }) => {
      console.log(
        `[serve:web] Listening on ${url} | mode=${gate.releaseMode} | chain=${gate.targetChainId} | onChainVerified=${gate.onChainVerified}`
      );
    })
    .catch((err) => {
      console.error(`[serve:web] BLOCKED: ${err instanceof Error ? err.message : String(err)}`);
      process.exit(1);
    });
}
