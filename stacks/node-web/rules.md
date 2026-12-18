## Stack: node-web

- TypeScript strict, no `any`; use `unknown` and narrow it.
- Server code runs as `node server/index.ts` on Node 24 with native type stripping: erasable syntax only (no `enum`, `namespace` or parameter properties), relative imports end in `.ts`.
- Log with `pino` (`server/logger.ts`); the level is a string label.
- `npm run typecheck`, `npm run lint`, `npm test` and `npm run build` in `app/` must pass.
