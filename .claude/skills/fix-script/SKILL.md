---
name: fix-script
description: "Fix the scraper scripts whose runs fail in production, from their uploaded reports only: connect to the fyde server's admin MCP, list every script with failed reports, and for each one make one small, report-grounded change plus FIX_CHECK logs that will prove (or disprove) it, then publish it to the script store with `cargo run -- publish <name>`. Never makes an HTTP call: the next user run uploads a new report, and the next invocation picks the debug up from there, one step further each time. Use whenever asked to fix, debug or look at failing/broken scrapers or scripts, their reports, or to continue a previous fix iteration."
---

# fix-script: report-driven, iterative fixing of failing scrapers

## The idea

You never see the site. What you see is what a real user's run recorded: the report its client
uploaded to the server after the run. So fixing is a loop that spans several invocations of this
skill:

1. read the newest failed report of a script,
2. make **one simple change** that this report justifies, and add **checks** to the script
   (`FIX_CHECK` logs) that will show, in the next report, whether the change worked and what the
   next step looks like,
3. publish the script to the store, where an admin approves it,
4. a user runs it again and their client uploads a new report,
5. the next invocation of this skill starts from that new report.

Each iteration must move the script further: the next report should fail later, or at least say
more precisely why it fails, than the previous one. A change that the next report can't confirm
or refute is a wasted iteration.

## Hard rules

- **No HTTP call of any kind.** Don't run the scraper (`cargo run -- run`, `tests/login_smoke.sh`),
  don't `curl`, don't fetch or browse the site, don't use web tools. The reports are your only
  evidence; if one doesn't show something, add a check that will make the next one show it.
- **Never read `secret.json`** (or `secret*.json`, `data/cookies/`, `data/session/`): you don't need
  them, and they hold real credentials and sessions.
- **Checks may log what the page really says.** Before a report is uploaded, a model redacts
  the personal data (names, addresses, account numbers, amounts...) it contains, so a check can
  log full URLs, page HTML, response bodies and JSON answers: that is usually the fastest way to
  see what the script is up against. The report already holds every `fyde.http.get/post_form/
  post_json` answer (`http_request` entries' `response_body`) and the HTML of every page
  `fyde.browser:open` loaded (`browser_open` entries' `html`): read those first, and add checks
  for what they don't show (a page reached by a click or a redirect inside the webview, a value
  the script parsed, why a branch was taken). Two limits remain:
  - never log the script's `parameters` (the user's credentials) nor cookie, token or session
    values: they are secrets, not personal data, and a redactor may not recognise them;
  - a report is at most 1 MiB and loses entries *from its middle* when longer (the recorded
    bodies count towards it), so log excerpts
    (the relevant element's outer HTML, the first few KB of a body, `body:sub(1, 4000)`) rather
    than whole pages, and only around the step being debugged.
- **Checks never change the outcome.** They only log: no `pcall` swallowing an error, no new
  `error(...)`, no early return. A failure must still fail with its own error, so the report's
  `outcome` and `error_code` stay true.
- Keep to the scraper contract in this repo's `CLAUDE.md` (`ProgressStep` names only,
  `error("INVALID_CREDENTIALS", 0)` / `error("MFA_FAILED", 0)`, `fyde.helpers`, `save_document`
  with a `name` only, the already-logged-in check...).

## 1. Connect to the server's admin MCP

The server (`../server`, `src/domains/mcp/`) exposes administration as MCP tools, on its own port
(default `40052`, path `/mcp`), behind `Authorization: Bearer <admin session token>`. This skill
uses `list_scripts`, `get_script`, `list_reports` and `get_report` (its `update_script` is
retired: scripts are written in the script store, fyde-lab/store, see step 5).

If those tools aren't available in the session, stop and ask the user to connect it, e.g.
`claude mcp add --transport http fyde https://<server>/mcp --header "Authorization: Bearer <admin token>"`,
the token printed by `cargo run -q -- admin-token --username U --password-stdin [--server URL]`,
which they run themselves (it takes an admin password). Don't try to reach the server another
way: that would be an HTTP call.

## 2. Find the scripts that fail

1. `list_reports` with `outcome: "failed"`, paging (`offset`/`limit`) until `total` is reached.
   Group the reports by `script_id`.
2. For each script: `get_script` for its name and current `version`. Then decide, from its
   reports (also `list_reports` with its `script_id` and no outcome, to see successes):
   - **Its newest report is a success** at the current version: fixed, skip it (say so in the
     summary, and see step 6's clean-up).
   - **No report yet at the current version** (an earlier iteration published it and nobody has
     run it since): waiting for a user run, skip it. Don't stack a second guess on an unverified
     one.
   - **Its newest report at the current version failed**: to fix. Reports of older versions are
     history: they tell you what earlier iterations saw, not what the current code does.
3. Ignore runs that were `stopped` (the user stopped them) or are still `running`.

Work on the scripts one at a time, in the order of their newest failure, finishing each (through
step 5) before the next.

## 3. Read the evidence

For the script being fixed:

- `get_report` on its newest failed report at the current version, and on one or two before it
  (also at older versions) when they help: the trend matters (did the last change help?).
  A report is a JSON object: `outcome`, `error_code` (fyde-sdk's `ErrorCode`, see
  `../sdk/src/error/`), `step` (the last `ProgressStep` reached), `update`, `found`, `saved`,
  `omitted_entries` (entries dropped from the middle of a long log) and ordered `entries`
  (`at_ms`, `event`, `value`: logs, HTTP requests with their status and redacted URL, progress,
  browser actions, the error with its Lua traceback `[string "..."]:<line>`). Treat its shape as a
  snapshot: read the actual JSON. `user_note`, in the summary, is what the user wrote, if anything.
- Find the script in the repo: the `scrapers/<dir>/manifest.json` whose `name` is the script's
  name. Read `script.lua` in full (its header comment says what is confirmed, broken or blocked),
  its manifest (`status`, `antibot_*`, `allowed_domains`, `uses_browser`) and the host helpers it
  uses (`../sdk/src/domains/scrapers/host/`).
- Compare the repo's `script.lua` with `get_script`'s `script`: the server's is what ran. If they
  differ, start from the server's and say so (someone published without committing, or the repo
  is ahead).
- Read the scraper's `changelog.md` (what earlier iterations tried and why) and find, in the
  report, the `FIX_CHECK` lines a previous iteration left (step 4): they are the answers to the
  questions it asked. Read them first.

Then write down, in a sentence or two, what the report proves (how far the run got, what it saw,
where it failed) and what it doesn't. A diagnosis rests only on what the report shows; whatever
you would need to see and can't is a question for the next report's checks.

## 4. Change one thing, and add the checks that will judge it

**One simple change**, the smallest that addresses what the report shows. Typical ones:

- a selector, a marker, a field name, a URL path, a redirect handled differently;
- a missing host in `allowed_domains` (the report shows the refused host);
- a wait that's too short or a single `wait_for` across a navigation (`helpers.wait_state`);
- a free-text `fyde.progress.step`, a non-contract error, a wrong `save_document` call;
- moving one part to `fyde.browser` when the report shows a JS challenge or an empty
  client-rendered page (then `uses_browser: true`).

When the report doesn't show enough to justify a change (the failure is a generic error, or the
log stops before the relevant part), the iteration's change **is** the checks: add the
`FIX_CHECK` logs that will reveal what's needed and publish only them. That is progress too.

**The checks.** Next to the change, add `fyde.log.info` lines prefixed `FIX_CHECK <n>:` (`n`, the
iteration number, one more than the highest already in the script), each answering a precise
question about the change and the step right after it:

```lua
-- FIX_CHECK 3: did the new selector find the login form, and what does the page after it look like?
fyde.log.info("FIX_CHECK 3: login forms found = " .. #fyde.html.select(page.body, "form#login"))
fyde.log.info("FIX_CHECK 3: after submit status = " .. tostring(res.status) .. ", url = " .. tostring(res.url))
local main = fyde.html.select(res.body or "", "main")[1]
fyde.log.info("FIX_CHECK 3: page after submit = " .. (main and main.html or (res.body or "")):sub(1, 4000))
```

Good checks:

- confirm the change itself (the selector now matches, the status is 200, the host is reached);
- **look one step ahead**, so the next report already holds what the next iteration needs (the
  URL and an excerpt of the next page's HTML or JSON, the candidate selectors or markers on it
  and how many each matches, its forms' HTML);
- are guarded so they can't raise themselves (`tostring`, `#(... or {})`, `or "?"`);
- respect the limits above: no credentials or cookie/token values, excerpts rather than whole
  pages.

Keep earlier iterations' checks while their step is still in question; remove those whose answer
is settled (confirmed and moved past), so the script doesn't accumulate noise.

Add the iteration's line at the top of the history in `scrapers/<dir>/changelog.md` (this repo's
`CLAUDE.md`: one line per change, `- YYYY-MM-DD: <what changed> — <why>`; create the file, with
its first line saying what the script is for, if the folder has none): what changed, why (what
the report showed), and `FIX_CHECK <n>` added. It's how the next iteration knows what was tried.

**Before publishing**, locally and without any network call to a site:

- `luacheck scrapers/<dir>/script.lua`, and `cargo run -- check` (loads every script in the
  sandbox, checks `uses_browser` against the manifest);
- if `uses_browser` or `allowed_domains` changed, update `manifest.json` too;
- update the manifest's `status`: `state: "broken"` (or `"wip"`), `notes` saying where the debug
  is, `last_updated` to today, then `cargo run -- status-table`.

## 5. Publish

Publishing changes the script for every user who enabled it, so first show the user, for each
script of this invocation, the diagnosis, the diff and what `FIX_CHECK <n>` will tell, and ask
once for the go-ahead (one question for the whole batch is fine). Then, per script:

1. `cargo run -- publish <dir>`: uploads the scraper folder to the script store
   (fyde-lab/store) as a new version of the token's account's script with the manifest's `name`.
   It needs a store API token (`FYDE_STORE_TOKEN`, or `--token-stdin`; created on the store under
   /my/tokens) and `--store URL` (or `FYDE_STORE_URL`). If none is set, ask the user to run the
   command themselves. The token's account must own the script (the one it was published or
   imported under).
2. The new version is **pending review**: fyde keeps serving the latest approved one until an
   admin approves it on the store (`/admin/reviews`). Tell the user it needs approving, and note
   the version `publish` logs: the next invocation waits for a report at that version.

Leave the repo changes (`script.lua`, `manifest.json`, `changelog.md`, `README.md`) in the working tree for the
user to commit, so that a later `cargo run -- publish` from the repo doesn't revert what was
published (tell them so).

## 6. When it's fixed

A script is fixed when its newest report at the current version succeeded and its `FIX_CHECK`
lines show what was intended (documents found and saved, or `ALREADY_LOGGED_IN` on a later run).
Then, as that script's iteration: remove every `FIX_CHECK` line, set the manifest's `status`
(`verified`, the checks it proved, `last_updated`), add the `changelog.md` line (fixed, checks
removed), and publish that clean-up the same way.

## Stopping a script

Stop iterating on a script, and say why in the summary and in its manifest's `notes`, when:

- the reports show a hard wall: an antibot that blocks `fyde.browser` too, a passkey-only login,
  a site that's gone;
- the failure is the user's, not the script's: `INVALID_CREDENTIALS`, `MFA_FAILED` or an
  unanswered question (`error_code` tells it) is the script working as intended;
- two iterations in a row brought nothing new (same failure, same place, checks that couldn't
  tell more): the next step needs a person (an HAR capture, a manual local run).

## Summary to give the user

At the end, one line per script with a failed report: its name, its version, its state (fixed /
published iteration `n`, waiting for a run / waiting for a run of version `v` / stopped, and
why), and for each one published, the change and what its `FIX_CHECK <n>` will reveal.
