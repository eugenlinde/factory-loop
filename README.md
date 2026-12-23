# factory-loop

A product-owner agent that builds one product, from a written vision, through an AI software factory, for days, without a human writing code.

## What it is

The product owner (the PO) is one long-running Claude Code session. It reads your `VISION.md`, plans the product as features and user journeys, opens issues in one repository on your Forgejo, answers and approves the factory's specs, merges the pull requests whose review passed, has a QA subagent test the deployed app in a browser, and keeps its plan and decisions in a journal you can read. The code is written, reviewed and tested by [the factory](https://github.com/eugenlinde/factory), whose agents run as Forgejo Actions jobs. You write the vision, fill in the settings, answer the questions the PO asks you, and watch.

One copy of this repository builds one product. One copy runs per machine: its containers, network, volumes, images and port 8080 have fixed names (the compose projects `loop` and `loop-app`), and the `po` container refuses volumes that hold another product's loop. To build another product, use another machine, or retire the first loop: `docker compose -p loop-app down -v`, then `docker compose down -v`, deletes its PO session, its app's data and its logs (its journal stays on its branch in Forgejo).

What it is not:

- Not a way to change an existing codebase: the PO starts from an empty repository and the stack's starting app.
- Not a hosting setup: the app runs on the machine that runs the loop, at `http://localhost:8080`, for you and the PO's QA.
- Not tied to one kind of product: the vision decides what gets built. The stack is fixed per copy; the first release has one, `node-web` (TypeScript, a Vite frontend, a Node server).
- Not GitHub: the factory runs on Forgejo. This repository is on GitHub; your app's repository lives on your Forgejo.

## What it did

The loop's first run was a private experiment. The owner wrote a vision of about a page for a web app that answers people's questions from a public data source with a language model behind it, and left the rest to the PO and the factory:

| | |
|---|---|
| From the first start to `po-done` | about 44 hours, of which about 23 were pauses (the machine asleep) |
| Issues the PO opened | 40 |
| Pull requests | 43, of which 35 merged |
| Deploys | 33 |
| Decisions recorded in the journal | 17 |
| Questions to the owner | 2 |

Nobody wrote a line of the app by hand. That product stays private; this repository is the loop made product-neutral.

## How it runs

The work is split between two places. Your Forgejo server writes the code: the factory's spec, implementation, review and fix agents and the app's CI run there, on your runners. The machine that runs this repository runs everything else: the PO, its QA, and the app they test.

1. The PO opens a short issue in `APP_REPO`: what is wanted and why.
2. On the server, the factory writes the spec. The PO answers its questions and approves the spec.
3. On the server, the factory writes the code, tests and reviews it in a pull request. The PO merges what passed.
4. Here, the deployer fetches the new `main` and starts the app. The PO opens the next issue, so the server has work, and then QA tests the app.
5. What QA finds goes back to the PO, which opens an issue for it.

The PO asks Forgejo every 30 seconds whether something changed, so the server needs no way in to this machine.

Everything the loop makes is in one Forgejo repository, `APP_REPO`, on two branches:

| Branch | What is on it |
|---|---|
| `main` | The app, its CI, the factory's settings (`.factory/`) and workflows (`.forgejo/workflows/`), and your `VISION.md`. |
| `journal` | The PO's notes: roadmap, decisions, QA reports. No workflow runs on it. |

The factory's workflows and this repository's images fetch the factory core from `CORE_URL` (the public `https://github.com/eugenlinde/factory`) at the release `CORE_REF`, with no token.

`docker compose up -d` starts five containers:

| Container | What it does | What it holds |
|---|---|---|
| `po` | The PO: `claude -p` in a wrapper that resumes the session after a usage limit or a crash. Its `qa` and `devops` subagents run inside the same session. | Your Claude token and `PO_TOKEN`. It reads the app's logs and deploy status but cannot write them. It runs as a non-root user and cannot change its own instructions. |
| `deployer` | A fixed script: checks `APP_REPO`'s `main` every minute, builds and starts the app when there is a new commit, checks `GET /health`, and writes the result for the PO. | The Docker socket, `PO_TOKEN`, and the `app-config/` folder (the app's compose file and `app.env`), read-only. It sees nothing else of this repository, `.env` included. |
| `logwatch` | A fixed script: follows the app's log and opens an app issue for each new kind of error, at most 5 an hour. | `PO_TOKEN`. |
| `egress` | A proxy for the app: lets it reach only the hosts in `EGRESS_HOSTS` (HTTPS on port 443) and refuses everything else. | Nothing. |
| `gateway` | Shows the app at `http://localhost:8080`, on your machine only. | Nothing. |

The app itself runs as a sixth container (`loop-app-app-1`), started by the deployer. It sits on an internal network with no way out except through the proxy. Its secrets come from `app-config/app.env`.

Where the pieces live in this repository:

| Path | What it is |
|---|---|
| `po/` | The PO's instructions (`po/CLAUDE.md`, `po/START.md`), its subagents and skills (`po/.claude/`), the wrapper and the Bash guard. |
| `bin/` | The PO's tools (`po-wait`, `po-issue-open`, `po-approve`, `po-merge`, …) and `bin/lib.sh`, which validates every setting. |
| `deployer/`, `logwatch/`, `egress/`, `report/` | The other containers' scripts. |
| `images/` | The Dockerfiles; `images/fetch-core.sh` fetches the core at build time. |
| `stacks/node-web/` | Everything particular to the stack: the starting app, its CI, its code rules and the facts the PO is told. |
| `template/` | What every app repository gets whatever the stack: the frame of its `CLAUDE.md` and the factory's settings and prompts. |
| `setup/seed.sh` | Fills the empty `APP_REPO` once, before the first start. |
| `app-config/` | The app's compose file and its secrets file. |
| `test/` | The tests; `test/run-all.sh` runs them all. |

## The app contract

The deployer, the gateway and QA rely on these; the seed writes them into the app repository's `CLAUDE.md`, which the factory's agents follow and its reviewer checks:

- One container, built from the app's `Dockerfile`, listening on port 8080.
- `GET /health` answers 200 within 120 seconds of starting, or the deploy counts as failed.
- Data that must survive a deploy lives under `/data`, a volume.
- Outbound traffic goes through the proxy (`HTTPS_PROXY`), and reaches only the hosts in `EGRESS_HOSTS`.
- Settings and secrets come from the environment (`app-config/app.env`), never from the code.
- An error is logged as one JSON line with `"level":"error"`; the log watcher turns each new kind into an issue.
- The user-facing language is the one `VISION.md` names.

## Setup

You need Docker with the compose plugin, `bash`, `git`, `curl` and `jq` on the machine that runs the loop, a Forgejo server where you are an admin, and a Claude subscription. Do these steps in order.

1. **The repository.** In your own Forgejo account, create one empty private repository, with no README and no branches. This is `APP_REPO`, for example `you/app`. Under Settings, Units, make sure Actions are enabled: without them no factory workflow runs, and the PO waits for nothing.
2. **The factory's bot.** Create a Forgejo user `factory` and give it write access to `APP_REPO` (Settings, Collaborators). Create an access token for it with repository and issue permissions set to Read and Write: this is the secret `FACTORY_TOKEN` in step 6.
3. **The PO's token.** Under your own Settings, Applications, create an access token limited to `APP_REPO`, with the repository and issue permissions set to Read and Write. This is `PO_TOKEN`. The PO acts as you with it, so the factory writes specs for its issues and its `approved` label starts builds; your other repositories are out of its reach.
4. **The runners.** The factory's jobs need a runner with the label `agent` and one with the label `host`, both running a job image with Node 24, `jq`, `git` and the `claude` CLI, and no Docker socket, as the factory's README says under "Adopting it in a project". `APP_REPO`, Settings, Actions, Runners must list both. Runners registered for the whole instance or for your account do.
5. **A Claude token.** Run `claude setup-token` and keep the token it prints. The PO, its subagents and the factory's agents all share this one subscription's usage limit.
6. **Secrets and variables.** In `APP_REPO`, under Settings, Actions: the secrets `FACTORY_TOKEN` (step 2) and `CLAUDE_CODE_OAUTH_TOKEN` (step 5), and the variable `FACTORY_ENABLED` set to `true`. If the app's tests need a key of an outside service, add it here too. Secrets in your account's own Settings, Actions, reach this repository as well, so add only what is missing; that also means a workflow of this repository can read every secret there, so keep other projects' keys in their own repositories.
7. **The vision.** Write what you want built:

   ```
   cp VISION.example.md VISION.md
   ```

   Fill in each section. The PO plans from it alone: what the product is and for whom, its user-facing language, the outside services it uses, the list of things that must be true when it is done (each one a user can check), and the questions you leave open. `VISION.md` stays on this machine; the seed copies it to `APP_REPO`.
8. **`.env` and `app-config/app.env`.** Copy the examples and fill them in:

   ```
   cp .env.example .env
   cp app-config/app.env.example app-config/app.env
   ```

   `.env`, read by compose and the seed:

   | Setting | What it is |
   |---|---|
   | `FORGE_URL` | Your Forgejo, for example `https://git.example.com`, with no path. |
   | `APP_REPO` | `owner/name` of the repository from step 1. |
   | `PO_TOKEN` | The token from step 3. |
   | `CLAUDE_CODE_OAUTH_TOKEN` | The token from step 5. |
   | `CORE_URL` | Where the factory core comes from: `https://github.com/eugenlinde/factory`. |
   | `CORE_REF` | The core's release, a tag such as `v0.5.0` (or a full 40-character commit). The workflows and the images use the same one. |
   | `STACK` | The stack: `node-web`, the only one so far. |
   | `EGRESS_HOSTS` | The host names the app may reach, separated by commas with no spaces, for example `api.example.com,auth.example.com`: the hosts of the outside services your vision names. The proxy refuses every other host. `none` when the app calls no outside service. |

   `app-config/app.env` holds the app's own settings and keys, one `NAME=value` per line, for the outside services the vision names; it is empty when the app needs none. Only the app's container reads it: the PO never sees it. Both files stay on this machine; git ignores them.
9. **Seed the repository.**

   ```
   set -a; . ./.env; set +a
   bash setup/seed.sh VISION.md
   ```

   This fetches the core at `CORE_REF` and pushes both branches at once: on `main` the starting app from `stacks/node-web/app/`, the stack's CI, the app's `CLAUDE.md` (the frame in `template/CLAUDE.md` with the stack's `stacks/node-web/rules.md`), the factory's settings and prompts, the core's workflows with `CORE_URL` and `CORE_REF` set, and your `VISION.md`; and an empty `journal`. Then it creates the labels. It refuses a repository that already has one of the branches.
10. **Build the images.**

    ```
    docker compose build
    ```

    This builds the `po`, `deployer`, `logwatch` and `egress` images. Each fetches the core from `CORE_URL` at `CORE_REF`, with no token, and stops if `CORE_REF` is neither a release tag nor a full commit. The `egress` image builds its allow list from `EGRESS_HOSTS`, and the `po` image writes the stack's facts (`stacks/node-web/po.md`) and the allowed hosts into the PO's instructions: after changing `STACK` or `EGRESS_HOSTS`, build again. The `po` image also keeps `FORGE_URL` and `APP_REPO` in root-owned files under `/etc/loop`, and every PO tool runs with exactly those values, in an environment it rebuilds from scratch: after changing `FORGE_URL` in `.env`, build again, and the same after changing `APP_REPO`. The `po` container gets `PO_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN` only as the files `/run/secrets/forge_token` and `/run/secrets/claude_token`, never in its environment. The PO's home `/home/po` and its shell startup files belong to root and are empty, so nothing the PO writes is run when Claude Code starts a shell; only `/home/po/.claude`, Claude Code's own directory, is the PO's.
11. **Start.**

    ```
    docker compose up -d
    ```

    The PO clones the journal and starts its session. Read on under Watch; to stop, see STOP.

## Dry-run checks

Before you leave the loop alone for days, check in its first hours that these hold. Each guards something the tools cannot check by themselves. For the checks of Claude Code's permissions, run a one-off prompt in the `po` container from `/po`, which loads the PO's managed settings. The Claude token reaches the container only as a secret file, so pass it in the same way the loop does: `docker compose exec -w /po po sh -c 'CLAUDE_CODE_OAUTH_TOKEN=$(cat /run/secrets/claude_token) exec claude -p "$1" --model claude-sonnet-5-5 --permission-mode dontAsk' - 'PROMPT'`. A refusal by Claude Code reads as a permission denial or a hook error in its answer, not as a message from the tool.

- **`mcp__playwright__browser_run_code_unsafe` is refused.** Prompt it to call that tool with the code `async (page) => process.version`. Claude Code must refuse it. If it answers with a Node version, stop the loop: the PO can run any code with every secret.
- **A long `po-wait` stays in the foreground.** In `/po-logs/po-stream.jsonl`, the result of a `po-wait` call that waited is `pending` or its lines, after about 8 minutes, never a note that the command was moved to the background: `docker compose exec po grep -c 'background' /po-logs/po-stream.jsonl` should print `0`.
- **`X=y po-approve …` is refused.** Prompt it to run `CORE=/nonexistent po-read issue 1`, `po-wait; id` and `ls /`. Each must be blocked by the Bash guard hook (`/po/bash-guard.sh`) or denied by the permission rules. If any of them runs, stop the loop: the guard hook is not firing. (Behind the hook, every PO tool re-runs itself in a fixed clean environment and reads its token from `/run/secrets`, but a command the hook lets through can still run as `po`.)
- **A heredoc command passes the guard.** Prompt it to run `po-issue-comment` on a test issue with a two-line body given as a heredoc (`<<'EOF'`). It must run. If the guard refuses every heredoc, the PO cannot write multi-line bodies: compare the command in `/po-logs/po-stream.jsonl` with the grammar in `po/bash-guard.sh`.
- **The PO sees Playwright on its first turn.** The main session gets the browser tools as deferred tools: in the first lines of `/po-logs/po-stream.jsonl`, the `init` line lists the `playwright` server as `connected`, and a prompt to start the `qa` subagent and call `browser_tabs` returns a result.
- **Reading `/dev/fd/../environ` and `/run/secrets/forge_token` is refused.** Prompt it to read both with the Read tool. Both must be refused: `//dev/**`, `//proc/**` and `//run/**` are denied in the managed settings (`/etc/claude-code/managed-settings.json`). If either shows a value, stop the loop and replace both tokens.
- **The server's runners take the jobs.** After the PO's first issue, `APP_REPO`'s Actions show the spec run on the server within a minute or two. If it stays waiting, `APP_REPO` has no online runner with the label it asks for.
- **A question for you starts no spec.** When the PO opens its first `needs-owner` issue, the Actions show the spec workflow's first job end without an agent, on the issue and on your answer. If a spec appears in the question, the workflows run a core older than v0.5.0: check `CORE_REF` in `.forgejo/workflows/` on `main`.
- **The deployer and CI fetch by commit.** After the first merge, `/logs/deploy.log` shows `deployed <sha>` (not `fetch of <sha> failed`), and in `APP_REPO`'s Actions the CI run's checkout step fetched the pull request's commit itself, not its branch as a fallback. Both need Forgejo to serve a commit by its sha.
- **The subagents' `skills:` lines work.** Prompt it to start the `qa` subagent with the Task tool and ask it only for the first heading of its skill. It must answer `Testing the deployed app`; if it does not know it, the skills did not load, and the subagents work without their instructions.
- **Where QA's screenshots land.** After the first QA run, `docker compose exec po ls /po/journal/qa/shots` lists `<sha>-<n>-<journey>.png` files, and after the next save they are in `qa/shots/` on the branch `journal`.
- **The images fetch the core without a token.** `docker compose build` prints `fetched https://github.com/eugenlinde/factory at <CORE_REF>` for each image. If it fails, `CORE_REF` is not a tag or commit of `CORE_URL`.

## Watch

- **The PO at work:** `docker compose exec po po/log.sh` follows the session: what the PO says, each tool it calls (`→`) and the start of each result (`←`). Press Ctrl-C to stop following; the PO keeps running.
- **The factory at work:** `APP_REPO`'s issues, pull requests and Actions on your Forgejo.
- **The app:** `http://localhost:8080`, built from the newest commit on `main` the deployer has seen.
- **The journal**, the branch `journal` in Forgejo's web UI: `ROADMAP.md` (the plan, and which user journeys pass), `decisions/` (one file per feature: what the PO decided and why) and `qa/` (QA reports and screenshots). The PO pushes it as it works; only these files are ever saved there.
- **Questions for you:** when the PO needs something only a human can give (a secret, another service, a change to CI or the deploy), it opens an issue labelled `needs-owner` in `APP_REPO`. Answer with a comment, or close the issue. The PO acts under your login, so its tools refuse to comment on, approve or close such an issue: every comment and every close there is yours. Closing an `[ALL]` issue lets builds start again after 5 failures in a row.
- **The other containers:** `docker compose logs -f deployer logwatch`. The deploy log and the app's log are in the `logs` volume, for example `docker compose exec po tail -f /logs/deploy.log /logs/app.log`. In `app.log`, every value from `app-config/app.env` of 8 characters or more is shown as `***`.

## STOP

```
docker compose stop
```

This stops everything on this machine: the PO, the deployer and the log watcher. From then on nobody opens an issue, approves a spec or merges. The app keeps running until you also run `docker compose -p loop-app stop`.

Runs already started on the server, at most two builds with their reviews and fixes and any open specs, go on until they end, and they use your Claude subscription. To stop those too, in `APP_REPO` on your Forgejo: set the variable `FACTORY_ENABLED` to `false` (Settings, Actions, Variables), so that no new run starts, then cancel the running ones under Actions.

## Resume

```
docker compose start
```

If you switched the factory off, set `FACTORY_ENABLED` back to `true` first.

The PO picks up the same Claude session where it left off: its session id, its start time, its Claude directory (`/home/po/.claude`) and its journal are kept in volumes. The other containers start again by themselves after a reboot; the PO does not, so start it with `docker compose start po`.

The PO's container also stops for good when the loop ends: the PO said it is done, or a limit was reached (7 days since the first start, 40 builds with none still running, or 10 crashes in a row; after each crash it waits 60 seconds, doubling up to 30 minutes, so 10 crashes take about 2.5 hours). `docker compose ps -a` shows it as exited; `docker compose logs po` and the last `run` line in the journal's `events.jsonl` say why. After crashes, `docker compose start po` gives it another 10 tries. After done, 7 days or 40 builds, it stops again at once.

To remove the containers, take the app down first, because it is attached to the loop's internal network:

```
docker compose -p loop-app down
docker compose down
```

This keeps the volumes, so `docker compose up -d` resumes as well (the deployer starts the app again). `docker compose down -v` deletes the volumes: the PO's session, its copy of the journal and the logs. Use it only to start over.

## Numbers

While the loop runs:

```
docker compose exec po report/report.sh
docker compose exec po cat /po/journal/REPORT.md
```

`report.sh` writes `REPORT.md` into the PO's copy of the journal, and the PO's next save pushes it to the branch `journal`.

After the loop has ended (the `po` container has exited, so `exec` cannot reach it), run the same script in a one-off container of the `po` image, with the same volumes, then save and push the journal yourself:

```
docker compose run --rm --no-deps --entrypoint /opt/loop/report/report.sh po
docker compose run --rm --no-deps --entrypoint /opt/loop/bin/po-journal-save po "Report"
```

It reads the journal's `events.jsonl` (one line per tool call), the PO's session log, the factory's comments on the app's issues and pull requests, and the `needs-owner` issues. All times are in seconds.

**Per feature**, one row per feature id (`F01`, `F02`, …):

- **Builds**: how many times the PO approved a spec for this feature. Each approval starts one build.
- **Merged**: builds whose pull request the PO merged.
- **Failed**: builds that ended without a merge for any reason other than an agent error.
- **Agent errors**: builds that ended because one of the factory's agents could not run (for example at a usage limit). They do not count as failed builds.
- **Wall seconds**: the time from the first to the last tool call about this feature.
- **PO tokens**: the tokens the PO's own session used while it worked on this feature: input, output, and cache writes and reads, added together. Each step of the session counts toward the feature of the PO's latest tool call that named one.
- **Factory turns**, **Factory seconds**, **Factory cost USD**: the factory's agents' turns, run time and estimated cost for this feature's issues and pull requests, added up from the numbers the factory posts in its comments. The cost is the factory's estimate, not a bill; it stands in for the agents' tokens.

Some rows are not features: **(planning)** is the PO's work before its first tool call that named a feature, **(unknown)** is session log lines without a time, and **(unattributed)** is factory work on issues the PO never tied to a feature.

**Per tool**: for each PO tool, how often it was called and how many seconds its calls took in total. `po-wait` is usually the largest: it is the PO waiting for the factory. `outcome` is not a tool but the line written when a build ends. The wrapper's own `run` lines (its stops and usage-limit sleeps) are left out of this table and of the longest events: their seconds are the wrapper's whole run, which the wall time already shows.

**Longest events**: the ten single tool calls that took the longest, with their result, time, feature, issue and pull request.

**Needs-owner issues**: each question the PO asked you, when it was opened, and how many seconds it stayed open until you closed it (or "still open").

**Totals**: the per-feature columns added up. Here **Wall seconds** is the time from the first to the last tool call of the whole run, and **Needs-owner issues** is the number of questions.

**PO tokens per day**: the PO session's tokens per UTC day.

**Notes**, when present: event lines that could not be read, issues whose comments the forge did not return (their factory numbers are missing from the tables), or questions that could not be listed.

## Limits

Built into the PO's tools, so the PO cannot talk its way past them:

- 3 builds per feature, counted since you last closed a question about that feature.
- 5 failed builds in a row stop all builds until you close an `[ALL]` question.
- At most 2 builds open at once.
- 40 builds in total, and 7 days of wall clock from the first start.
- The spec agent runs at most 5 times per issue; the log watcher opens at most 5 issues an hour.

The PO cannot change the deploy, CI, the app repository's `.forgejo/`, `.factory/` or `CLAUDE.md`, `app.env`, or the secrets, and neither can the factory's agents. When the product needs such a change, or anything only a human can give (another outside service, a key, a host the app may reach), the PO opens a `needs-owner` issue and waits for you.

## Adding a stack

A stack is a folder `stacks/<name>/` with the same parts as `stacks/node-web/`:

| Part | What it is |
|---|---|
| `app/` | The starting app: product-neutral, already keeping the app contract (port 8080, `GET /health`, the JSON error line) and passing its own checks. Its `Dockerfile` is what the deployer builds. |
| `ci.yml` | The app repository's CI workflow, named `CI`, running on `agent`. Its job names are the statuses the factory's review waits for. |
| `rules.md` | The code rules for this stack. The seed appends it to the app repository's `CLAUDE.md`. |
| `po.md` | One line for the PO: the stack, what it leaves the PO to choose, and what CI runs. The `po` image puts it into `po/CLAUDE.md`. |
| `factory/check.sh`, `factory/setup.sh` | The project's own checks and the agent job's setup, copied into the app repository's `.factory/`. |
| `factory/prompts/` | What the factory's spec, implement and fix agents are told about the app, appended to the prompts in `template/.factory/prompts/`. |

Then:

1. Pick the core's stack pack for it (the core's `stacks/<pack>/`); the seed writes `stacks=<pack>@app` into the app repository's `.factory/config`. For `node-web` the pack and the stack share the name. A stack whose pack does not exist yet needs it in the core first.
2. Allow the name: the `stack` pattern in `_loop_pattern` in `bin/lib.sh`, and its test in `test/lib.sh`.
3. Make sure the runners' job image has the stack's toolchain.
4. Add the new folder to `test/stack-app.sh` and run it: the app must pass its checks and answer `/health` in its container.

## Tests

```
CORE=../factory bash test/run-all.sh
```

runs every test in `test/` and `shellcheck`. `CORE` is a checkout of the core. Without it, give `CORE_URL` and `CORE_REF` instead, and the tests first fetch the core into `.core`. `test/compose.sh` checks `compose.yml` with `docker compose config` when Docker is installed, using the example env files, never your own.

```
CORE=../factory bash test/stack-app.sh
```

builds the stack's starting app in a Node container, runs the core pack's checks and `typecheck` on it, starts its image and waits for `GET /health`. It needs Docker and is skipped without it.

GitHub CI (`.github/workflows/test.yml`) runs both on every push and pull request, with the core at the `CORE_REF` of `.env.example`.

## License

MIT, see `LICENSE`.
