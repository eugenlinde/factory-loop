import { createServer, type Server, type ServerResponse } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
import { logger } from "./logger.ts";

const contentTypes: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ico": "image/x-icon",
  ".woff2": "font/woff2",
};

function sendJson(response: ServerResponse, status: number, body: unknown): void {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(JSON.stringify(body));
}

async function sendFile(response: ServerResponse, path: string): Promise<boolean> {
  try {
    const content = await readFile(path);
    const type = contentTypes[extname(path)] ?? "application/octet-stream";
    response.writeHead(200, { "content-type": type });
    response.end(content);
    return true;
  } catch {
    return false;
  }
}

export function createApp(distDir: string): Server {
  return createServer(async (request, response) => {
    try {
      const url = new URL(request.url ?? "/", "http://localhost");
      if ((request.method === "GET" || request.method === "HEAD") && url.pathname === "/health") {
        sendJson(response, 200, { ok: true });
        return;
      }
      if (request.method !== "GET" && request.method !== "HEAD") {
        sendJson(response, 405, { error: "method not allowed" });
        return;
      }
      let decoded: string;
      try {
        decoded = decodeURIComponent(url.pathname);
      } catch {
        sendJson(response, 400, { error: "bad path" });
        return;
      }
      const relative = normalize(decoded).replace(/^(\.\.[/\\])+/, "");
      const served =
        (await sendFile(response, join(distDir, relative))) ||
        (await sendFile(response, join(distDir, "index.html")));
      if (!served) {
        sendJson(response, 404, { error: "not found" });
      }
    } catch (error) {
      logger.error({ err: error }, "request failed");
      if (!response.headersSent) {
        sendJson(response, 500, { error: "internal error" });
      } else {
        response.end();
      }
    }
  });
}
