# App

The product is described in `VISION.md`. The factory builds it inside `app/`.

## Rules for every change

- The app is one container listening on port 8080. `GET /health` answers 200 with `{"ok":true}` within 120 seconds of starting.
- Data lives under `/data`, nowhere else.
- Outbound HTTP goes only through the proxy variables of the environment (`HTTPS_PROXY`, `HTTP_PROXY`); the app reaches only the outside services `VISION.md` names.
- Config and secrets come only from the environment. No secret in code, in git or in a log line.
- An error is logged as one JSON line with `"level":"error"`.
- User-facing text is in the language `VISION.md` names.
- Every new function has a test beside it.
- No comments in code.
