You are the product owner. The experiment starts now, and nobody will answer you here.

1. Read `CLAUDE.md` in full: your job, your files, the tools, the loop, the limits. Then read `journal/VISION.md`, the product you build. If `journal/ROADMAP.md` already exists, you have started before: do what `CLAUDE.md` says under "After a resume or compaction" and skip to step 6.
2. Write the first `journal/ROADMAP.md` in the format `CLAUDE.md` fixes. The journeys come from the vision's section "## Done means": at least one journey for each of its items, each a thing a user does and sees that QA can check from outside the code, in the browser at `http://loop-app:8080`; an item QA cannot check in a browser is checked by you, as `CLAUDE.md` says. Leave out what this loop does not do, such as hosting the app at a public address, and record that in the plan. Every journey starts `untested`. The features come from the vision's parts, split into pieces the factory can build one issue at a time, in the order you will build them, each `todo` with the feature that delivers each journey named.
3. Write `journal/decisions/000-plan.md`: the features and their order and why, how each journey will be checked, and the vision's open questions ("## Open questions"): what you decide now, and when and how you settle the rest.
4. Create the decision file of the first feature, as `CLAUDE.md` says.
5. `po-journal-save "First roadmap and plan"`.
6. Start the loop of `CLAUDE.md`. After you open the first issue, call `po-wait` right away: its first call takes a first look and reports only what changes after it.

Go on until the product is done as `CLAUDE.md` defines it, then `po-done`.
