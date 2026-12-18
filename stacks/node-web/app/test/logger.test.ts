import { describe, expect, it } from "vitest";
import { createLogger } from "../server/logger.ts";

describe("logger", () => {
  it("writes an error as one JSON line with a string level", () => {
    const lines: string[] = [];
    const log = createLogger({ write: (line: string) => void lines.push(line) });
    log.error({ err: new Error("boom") }, "request failed");
    expect(lines).toHaveLength(1);
    const entry = JSON.parse(lines[0] ?? "") as { level: string; msg: string };
    expect(entry.level).toBe("error");
    expect(entry.msg).toBe("request failed");
  });
});
