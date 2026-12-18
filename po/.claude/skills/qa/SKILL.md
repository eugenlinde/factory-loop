---
name: qa
description: How to test the deployed app at http://loop-app:8080 against the journeys in journal/ROADMAP.md and write the QA report journal/qa/<sha>-<n>.json.
---

# Testing the deployed app

## What you get

The product owner (PO) tells you the commit the app runs (`sha`, 40 hex characters), the run number `n` (1 for the first QA run of that commit), and which journeys to run (ids such as `J01`, or all). Without a list of journeys, run every journey in `journal/ROADMAP.md`. If `journal/qa/<sha>-<n>.json` already exists, use the next free `n` (Glob `journal/qa/<sha>-*.json`).

## Run each journey

Read its line in `journal/ROADMAP.md`: `- J01 [state] <what a user does and sees> (F01)`. Do what the user does, and check everything the user should see.

In the browser:

1. `browser_navigate` to `http://loop-app:8080` (or the page the journey names).
2. `browser_snapshot` to read the page; `browser_type`, `browser_click`, `browser_select_option` and `browser_press_key` to act as the user, typing the exact text the journey gives, in the language it is written in.
3. `browser_wait_for` the result. Answers that call an outside service can take a minute or two; wait up to 3 minutes before you call it a failure, and note how long it took and whether anything visible happened meanwhile.
4. `browser_snapshot` again and compare what is seen with what the journey says: the texts, the numbers, what is shown while waiting, the language.
5. `browser_take_screenshot` with `filename` `<sha>-<n>-<journey id>.png`: a file name only, no folder. It lands in the journal's `qa/shots/` folder, so name it in the evidence as `qa/shots/<sha>-<n>-<journey id>.png`. Take more of the same form with a suffix (`-2`) when a step needs one.

A journey you cannot run in the browser, record with `result` `not-run` and `evidence` saying why; the PO checks it another way.

Record each journey you ran as `pass` or `fail` with its evidence: what you typed, clicked or called; what you saw (quote the relevant text and numbers as shown); how long it took; the screenshot paths. A journey passes only when everything it says is seen. When the app does not answer at all, every journey fails with the error you got as its evidence, and that is a `critical` finding.

## Look for anything else broken

On the way, note what is wrong even if no journey asks about it: errors on the page, `browser_console_messages` errors, failed requests in `browser_network_requests`, text in the wrong language, broken layout, a wait with nothing visible, a missing or wrong citation, numbers that contradict the cited table, a guess where the app should say it does not know. Each is a finding with a severity: `critical` (the product cannot be used), `major` (a journey's promise is broken or the answer is wrong), `minor` (anything else).

Every question costs the owner money and the app has a usage limit: ask only the questions the journeys need, and do not repeat one without a reason.

## Write the report

Write `journal/qa/<sha>-<n>.json`, one JSON object, exactly these fields:

```json
{
  "sha": "<the 40-character commit>",
  "at": "<UTC time, e.g. 2026-12-11T09:30:00Z>",
  "journeys": [
    {"id": "J01", "result": "pass", "evidence": "typed …; saw …; 42 s; qa/shots/<sha>-<n>-J01.png"}
  ],
  "findings": [
    {"severity": "major", "what": "…", "where": "http://loop-app:8080/…"}
  ]
}
```

`result` is `pass`, `fail`, or `not-run` for a journey you could not run in the browser. `findings` is `[]` when there are none. Take `at` from the browser: `browser_evaluate` with `() => new Date().toISOString()`.

## Return

Reply to the PO with the report's path, then one line per journey (`J01 pass`, `J02 fail: <why, in one line>`, or `J03 not-run: <why>`), then the number of findings per severity. Nothing else.
