import { describe, expect, it } from "vitest";
import { parsePort } from "../server/port.ts";

describe("parsePort", () => {
  it("uses 8080 when PORT is unset", () => {
    expect(parsePort(undefined)).toBe(8080);
  });

  it("accepts a port from 1 to 65535", () => {
    expect(parsePort("1")).toBe(1);
    expect(parsePort("3000")).toBe(3000);
    expect(parsePort("65535")).toBe(65535);
  });

  it("falls back to 8080 for anything else", () => {
    for (const value of ["", "0", "65536", "-1", "abc", "80.5"]) {
      expect(parsePort(value)).toBe(8080);
    }
  });
});
