import { pino, type DestinationStream } from "pino";

export function createLogger(destination?: DestinationStream) {
  return pino(
    {
      formatters: {
        level(label) {
          return { level: label };
        },
      },
    },
    destination,
  );
}

export const logger = createLogger();
