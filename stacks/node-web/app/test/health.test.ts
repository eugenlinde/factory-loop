import type { AddressInfo } from "node:net";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createApp } from "../server/app.ts";

const server = createApp("/nonexistent");
let base = "";

beforeAll(async () => {
  await new Promise<void>((resolve) => server.listen(0, resolve));
  const { port } = server.address() as AddressInfo;
  base = `http://127.0.0.1:${port}`;
});

afterAll(async () => {
  await new Promise((resolve) => server.close(resolve));
});

describe("health", () => {
  it("answers 200 with ok true", async () => {
    const response = await fetch(`${base}/health`);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true });
  });

  it("answers 404 for a missing file when there is no build", async () => {
    const response = await fetch(`${base}/missing.js`);
    expect(response.status).toBe(404);
  });

  it("refuses a post", async () => {
    const response = await fetch(`${base}/health`, { method: "POST" });
    expect(response.status).toBe(405);
  });

  it("answers a head request on /health with 200", async () => {
    const response = await fetch(`${base}/health`, { method: "HEAD" });
    expect(response.status).toBe(200);
  });

  it("answers 400 for a malformed percent-encoded path", async () => {
    const response = await fetch(`${base}/%E0%A4%A`);
    expect(response.status).toBe(400);
  });
});
