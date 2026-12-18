---
name: devops
description: Where the deploy status and the deployer's, the app's and logwatch's logs are, how to read them, and how to tell a cause in the app's code from one outside it.
---

# Diagnosing a deploy or a down app

## Where to look

All read-only, as the `po` container mounts them:

- `/status/deployed.json`: the last commit the deployer tried, one JSON object `{"sha", "ok", "at", "error"}`. `ok: true` means it built, started and answered `GET http://loop-app:8080/health`. `ok: false` with `error` is the end of the failure: the fetch, the `docker compose build` output, or `the app did not answer /health within 120 seconds`.
- `/logs/deploy.log`: the deployer's own lines, each starting with a UTC time: `deploying SHA`, `fetch of SHA failed`, `build of SHA failed`, `health check of SHA failed`, `deployed SHA`, `ls-remote failed`, `ls-remote returned no valid commit`, `git ls-remote timed out after N seconds`, `could not write deployed.json for SHA`, and between them the full output of `docker compose up --build` (Docker build steps, the package manager's output, compiler errors). A step that ran too long ends with `docker compose build timed out after N seconds`. Tokens are shown as `***`.
- `/logs/app.log`: everything the app container writes to stdout and stderr, appended from each deploy on. Its start-up and its errors at run time are here.
- `/logs/logwatch.log`: which errors of `app.log` became issues (`opened N HASH`), which the hourly limit held back (`limited HASH`), and which the forge refused (`forge error HASH`).

The files can be large: Grep for the commit, `error`, `Error`, `failed`, `ERR!`, `exception`, `listen`, `health`, then Read around the lines you find. Start with `/status/deployed.json`, then the last `deploying` block of `deploy.log` for that commit, then the end of `app.log`.

## Decide where the cause is

In the app's code, which the factory can fix with an issue:

- a compile, type or lint error, or a failing test, in the build output;
- a missing or wrong dependency in the app's manifest or lock file (`package.json` for `node-web`), an install step that fails on them;
- a `Dockerfile` step that fails because of the app's own files, a wrong start command, a missing build output;
- the app starts but crashes (a stack trace in `app.log`), listens on another port than 8080, or has no `GET /health` answering within 120 seconds;
- errors at run time from the app's own logic or its handling of an outside service's answers.

Outside it, which only a human can change:

- the deployer cannot fetch the repository (`fetch of SHA failed`, `ls-remote failed`): the forge, the network or the deploy token;
- Docker itself fails (no space left on device, the daemon, pulling a base image), or the build is killed for time or memory;
- a missing or wrong value in `app.env` (a key or a setting of an outside service): an authentication error or a "not found" from that service;
- the network: the app cannot reach an allowed host through its proxy, or the app needs a host it is not allowed to reach (`EGRESS_HOSTS`);
- an outside service's credit or quota exhausted;
- anything in `compose`, CI or the factory's settings.

## Return

Reply to the PO with:

1. **Cause:** one sentence, and whether it is `in the code` or `outside the code`, or `unknown` when the logs do not show it.
2. **Evidence:** the file and the few lines that prove it, quoted.
3. If it is in the code: **Issue text** the PO can pass to `po-issue-open`: a title of one line, then what fails, where (the file or step the log names), the error lines, and what done looks like (the deploy succeeds and `GET /health` answers).
4. If it is outside the code: **For the owner:** exactly what a human must change and where (`app.env`, the network, Docker on the host, the deploy token, `compose`, CI).
