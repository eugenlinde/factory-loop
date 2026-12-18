Places the implementation agent may write: `app/`. Anything outside `app/` (CI, `.factory/`, workflows) is out of reach.

The issue is short on purpose: it says what is wanted and why. Read `VISION.md` at the root for the product, and write the acceptance criteria, the tests and the constraints that apply into the spec yourself. Ask only what neither the issue, `VISION.md` nor the code answers.

Constraints that always hold: the rules in `CLAUDE.md`; user-facing text is in the language `VISION.md` names; the app is one container on port 8080; the running app reaches only the outside services `VISION.md` names, within the rate and cost limits it names; every result can be checked from outside the code, in a browser.
