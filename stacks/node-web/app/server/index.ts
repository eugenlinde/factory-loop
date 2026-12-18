import { fileURLToPath } from "node:url";
import { createApp } from "./app.ts";
import { logger } from "./logger.ts";
import { parsePort } from "./port.ts";

const port = parsePort(process.env["PORT"]);
const distDir = fileURLToPath(new URL("../dist", import.meta.url));

createApp(distDir).listen(port, () => {
  logger.info({ port }, "listening");
});
