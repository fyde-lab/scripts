---
name: create-script
description: "Write a brand-new Lua scraper script for a given website from scratch, in a fixed order: ask for secret.json + a token budget, ask for an HAR capture of the login (and ideally a document fetch), write manifest.json, recreate the login flow with an already-logged-in check, run/fix/retry until it passes, re-run to confirm it doesn't log in twice, fetch documents, then add upload metadata. Use when asked to write, create, add, or port a new scraper/script for a site that has no scrapers/<name>/script.lua yet."
---

## What this loop does

A site name, a human-supplied HAR capture, and a login the user can supply credentials for in;
a new `scrapers/<name>/script.lua` out. The work happens in a fixed order — each numbered step
below must be done before the next starts:

1. Ask the user to fill in `secret.json` and to give a token budget for this task.
2. Ask the user for an HAR capture of the login (and ideally a first document fetch).
3. Write `scrapers/<name>/manifest.json`.
4. Recreate the login flow from the HAR, plus an already-logged-in check.
5. Run the script; loop **run -> read report -> fix -> retry** until it logs in cleanly.
6. Re-run the script and confirm the second run does *not* log in again.
7. Fetch the documents.
8. Name and date the uploaded documents.

Stop and report to the user the moment you hit a blocker (see "Stopping" below) or the token
budget from step 1 — whichever comes first. Don't skip ahead: a later step's write/patch -> run
-> read report -> fix -> advance loop assumes every earlier step already passed for real,
against an actual run's report, not against an assumption of how the site "probably" works.

Once a script is published, fixing it when users' runs fail is `fix-script`'s job: it works
from the reports users' clients upload, without running anything locally.

## Never call the website directly

You must not fetch, browse, or otherwise load any page of the target site yourself (no
`WebFetch`, no `claude-in-chrome`/browser tools, no ad-hoc `curl`). The only things you're
allowed to look at are the HAR file the user gives you in step 2 and the script's own runs —
the only things you're allowed to edit are `scrapers/<name>/` (`script.lua`, `manifest.json`)
and `secret.json.example`. This keeps every byte you reason about something either the
user's own real browser session captured, or the script itself actually fetched through
`fyde.http`, under the same cookie jar/session it'll run with unattended — a page you loaded by
hand (different cookies, different IP, a logged-in browser session) can look nothing like what
the script sees. If a run needs to see a page beyond what the HAR already showed, add the
`fyde.http.get`/`post_form` call that reaches it to the script and run it (the report records its
response body) rather
than looking it up yourself.

## 0. Before starting

- Check `scrapers/<name>/` doesn't already exist. If it does, this is a fix/extend job, not a new script
  (`fix-script` for one whose published runs fail).
- Skim this repo's `CLAUDE.md` ("Host gotchas") for known walls. Pick the transport from the
  HAR in step 2:
  - **`fyde.http`** (plain HTTP with a Chrome TLS fingerprint + server-side HTML parsing with
    `fyde.html.select`) when the login and document pages work as plain requests — preferred:
    faster, and needs no display.
  - **`fyde.browser`** (a real embedded WebKit webview that runs the page's JS) when the login
    or documents are rendered client-side, or sit behind a JS challenge/captcha/bot-mitigation
    script (Datadome, Cloudflare Turnstile, F5...). Some antibot walls still block it; record
    what you find in the manifest's `antibot_name`/`antibot_status`. Keep it to the login when
    you can, then `fyde.browser:close()` and the rest over `fyde.http` with its cookies
    (`CLAUDE.md`'s "Plain HTTP first").
- Create `scrapers/<name>/script.lua` with a header comment (site name/URL, what it scrapes, and
  what is/isn't confirmed) and a minimal skeleton, leaving the body to steps 4+:

  ```lua
  local M = {}

  local helpers = fyde.helpers
  local fail = helpers.fail

  function M.run(params)
    fyde.progress.step("checking_session")
    -- filled in step by step below
  end

  return M
  ```

## 1. Ask the user for `secret.json` and a token budget

Two separate asks, both before writing any real logic:

- Ask (if not already given) for the site's base URL and which `secret.json` fields the login
  needs (conventionally `username`/`password`, but e.g. `impots` uses `fiscal-number`). Add a
  `"<name>": {"parameters": {...}}` entry to `secret.json.example` (never to the real,
  gitignored `secret.json`) documenting the shape you're relying on, then ask the user to add
  the matching real entry to their own `secret.json` — **never read or write `secret.json`
  itself.**
- Ask the user for a token budget for this task — a number they're comfortable spending before
  you must stop and report back, regardless of which step you're on. Record it. Note the
  `<total_tokens>N tokens left</total_tokens>` figure from the current system-reminder as your
  baseline; from here on, check that figure again after each step and treat `baseline - current`
  as tokens spent so far. The moment that exceeds the user's budget, stop immediately (even
  mid-step) and report progress per "Stopping" below — don't finish "just this one step" first.

## 2. Ask the user for an HAR capture

Ask the user to record and send an HAR file (from their own real, logged-out browser session)
covering: loading the homepage, submitting the login form, and — if they're willing to log in
for it — fetching at least one document afterward. This is the one legitimate source of real
site traffic in this loop besides the script's own runs (see "Never call the website directly"
above); it's what step 4 and step 7 are built from, so don't proceed to either without it.

Read the HAR (it's JSON — a `log.entries[]` array, each with `request`/`response`) yourself to
find: the login form's exact `action` URL and field names, whether it's a form POST or a JSON
API call, any request headers the site insists on (beyond cookies, which the host manages for
you), and the document-fetch entry's URL shape if present. Treat specific values in it
(session cookies, CSRF tokens, the actual password if the user didn't redact it) as
**ephemeral and not to be hardcoded** — they belong to that one browser session, not to the
script; only the URLs/field names/structure are durable. If the HAR shows the login is a
JS-driven SPA call or a JS challenge you can't just replay as a plain `fyde.http` request, plan
for `fyde.browser` instead. A WebAuthn/passkey-only login, or an antibot that blocks the webview
too, is a hard wall — stop and report it rather than building further steps behind it.

## 3. Write `manifest.json`

Create `scrapers/<name>/manifest.json` per this repo's `CLAUDE.md` (copy a recent one, e.g.
`scrapers/zooplus/manifest.json`, as a template): a `{"name", "description",
"short_description", "homepage", "wreq_emulation", "follow_redirects",
"uses_browser", "allowed_domains", "parameters", "status"}` object. Add a `logo.png` next to it if the user
provides one (`publish` sends it as the banner).

- `status` — `{"state": "wip", "last_updated", "login_page_found",
  "invalid_credentials_detected", "login_ok", "documents_fetched", "antibot_name",
  "antibot_status", "notes"}`, each check `passed`/`failed`/`not_tested`/`not_applicable` (see
  `README.md`'s Status section). Start every check at `not_tested`, update them and `state` as
  the steps below pass or fail, set `last_updated` to today on every change, and re-run
  `cargo run -- status-table` afterwards.
- `parameters` — one entry per value `run(parameters)` reads (`label`, `placeholder`, `type`,
  `required`, `secret: true` for passwords), keyed like the `secret.json.example` entry from
  step 1. `tests/login_smoke.sh` builds its fake credentials from the placeholders.
- `name`/`description`/`short_description`/`homepage` — marketplace metadata; write something
  accurate for the site now, even though nothing reads it until `publish`.
- `wreq_emulation` — leave `true` (the default) unless the HAR or an early run's report shows
  the site's WAF blocks `wreq`'s TLS fingerprint outright regardless of emulation (per `ameli`'s
  precedent) — that's a hard wall, not a setting to tune around.
- `follow_redirects` — leave `true` unless the HAR shows the script needs to inspect a redirect
  itself (e.g. a `Location` header) rather than being carried straight to its target.
- `uses_browser` — `true` exactly when the script drives `fyde.browser`, directly or through a
  browser helper (`open_and_wait`, `wait_state`, `page_html`, ...); `cargo run -- check` fails
  otherwise, so update it whenever the script starts or stops using the browser.
- `allowed_domains` — set explicitly from every host you actually saw requests hit in the HAR
  (e.g. `["impots.gouv.fr"]` covering both `cfspart.impots.gouv.fr` and
  `cfspart-idp.impots.gouv.fr`), including third-party hosts the login needs (an SSO domain,
  `challenges.cloudflare.com`...). **An empty or missing list blocks every host**, and a call to
  any host not listed fails the run.

## Reference: the fyde host API

Every capability the script can use is the `fyde` global table — nothing else is reachable (no
`io`, `os`, `require`, sockets). Source of truth: `../sdk/src/domains/scrapers/host/`.

- `fyde.http.get(url, headers?)`, `fyde.http.post_form(url, form_table, headers?)`,
  `fyde.http.post_json(url, value, headers?)` — each returns `{ status, url, body }`.
  `fyde.http.download(url, headers?)` (GET only) returns `{ status, content_type, body }`. The
  cookie jar persists automatically within a run and across successful runs; you can't read a
  cookie's value. `fyde.http.set_cookie(url, "name=value; Path=/")` plants a cookie a site
  would set from inline JS (a manual `Cookie` header bypasses the jar).
- `fyde.browser` — a real webview, **called with colon syntax**: `:open(url)`,
  `:wait_for(selector, timeout_ms?)`, `:fill(selector, value)`, `:click(selector)`, `:html()`
  (the current DOM, to feed `fyde.html.select`), `:download(selector, timeout_ms?)` (clicks a
  link/button and returns the downloaded bytes), `:close()` (closes the webview and hands its
  cookies to `fyde.http`; later browser calls fail). The window is invisible unless the run
  passes `--visible`. Submit forms by clicking the real submit control. Cookies the browser gets
  reach `fyde.http` only after `:close()`, so log in, `:close()`, then list and download over
  `fyde.http`; if the site refuses them there, download through the browser instead
  (`helpers.browser_save`). A long `wait_for` issued while a click navigates dies with the old
  page — poll with `helpers.wait_state` instead.
- `fyde.html.select(html, css_selector)` — returns an array of
  `{ text = "...", html = "<outer html>", attrs = { href = "...", ... } }`, one per match. No
  XPath.
- `fyde.json.decode(text)` / `fyde.json.encode(value)` — for sites with a JSON API instead of (or
  alongside) HTML forms.
- `fyde.progress.step(step)` — announce a new high-level stage. `step` must be one of
  `"checking_session"`, `"logging_in"`, `"waiting_for_verification_code"`,
  `"waiting_for_captcha"`, `"listing_documents"`, `"downloading_documents"`, `"done"` — anything
  else raises (the app words each one in the user's language, so there's no free text; put
  details like a section name in `fyde.log.info` instead). `fyde.progress.update(current,
  total)` — fine-grained progress within a step (e.g. while downloading N documents).
- `fyde.log.info/warn/error/debug(message)` — goes into the run's debug report.
- `fyde.helpers` — generic Lua helpers built on the above (`fail`/`ask_code` for the login
  error contract, `trim`/`sanitize`/`absolute`/`url_encode`, `submit_form`/`save_pdf` for plain
  HTTP, `wait_state`/`fill_first`/`click_first`/`browser_save` for `fyde.browser`...;
  see `../sdk/src/domains/scrapers/host/helpers.lua`). Alias what the script uses
  (`local helpers = fyde.helpers` / `local fail = helpers.fail`) instead of rewriting them.
- `fyde.input.ask(question)` — blocks for an interactively-supplied value (MFA code). Only use
  this if the login genuinely needs one; it can't be answered unattended by this loop (see
  step 4).
- `fyde.save_document(name, content, fields?)` — uploads a downloaded document. `name` only needs
  to end in `.pdf`: it's the document's original name. The optional `fields` table (used in
  step 8) sets a human-readable `name` to show instead, the date it was issued on (`issued_on`,
  `YYYY-MM-DD`, through `helpers.iso_date`) and its `attributes` (keyed by a default
  attribute's name, each `{ type = ..., value = ... }`); the app reads none of them off the PDF.
  It guesses the document's type and folder from its text, so never pass a type or a
  category.
- Contract every script must follow: log `ALREADY_LOGGED_IN` (`fyde.log.info`) when the
  restored session is still valid and the login is skipped, and `LOGIN_PAGE_FOUND` once the
  login form/endpoint is recognised (`tests/login_smoke.sh` greps both); a rejected
  username/password fails with exactly `fail(helpers.INVALID_CREDENTIALS)`, a rejected, expired
  or unanswered one-time code with exactly `fail(helpers.MFA_FAILED)` (`helpers.ask_code` asks
  for one and fails that way on no answer).
- `fyde.session` — a plain Lua table you can read/write; whatever's in it when `run` returns is
  persisted and restored verbatim on the next run. Use it only for state beyond what the cookie
  jar already gives you for free (cookies restore automatically already).

### Run loop mechanics (every step from here on uses this)

From the `scripts/` repo root. Every report's HTTP entries include their response bodies, and
each `fyde.browser:open` entry the page's HTML.

Run the compiled binary directly rather than `cargo run` — this loop re-runs many times per
step (only `script.lua` changes between iterations, not Rust code), and `cargo run` re-checks
the whole dependency graph, including fyde-sdk, on every invocation, which is slow even when
nothing actually changed. Only rebuild when the binary is missing or this crate's sources or
`Cargo.lock` (which pins the fyde-sdk commit) changed since the last build:

```sh
BIN=target/debug/fyde-scripts
if [ ! -x "$BIN" ] || [ -n "$(find src Cargo.toml Cargo.lock -newer "$BIN" -type f 2>/dev/null)" ]; then
  cargo build
fi
"$BIN" run <name>
```

Note the newest `data/reports/<name>_*.json` before running (`ls -t data/reports/<name>_*.json
2>/dev/null | head -1`) so you can identify the new report file afterwards.

**Never read `secret.json` or any `secret*.json` file.** If a run needs a value you don't have
(a field name, an MFA code), ask the user rather than guessing or peeking at the file.

**If the script calls `fyde.input.ask`**, the process blocks on stdin. This loop can't supply
real third-party secrets/codes — stop, tell the user what's being asked, and let them either run
it by hand or hand you the value back for one manual iteration.

Read the newest `data/reports/<name>_*.json` after each run (file names are
`<name>_<started_at_ms>.json`; skim the actual JSON rather than assuming its shape): last progress
step reached, the error entry's message and `[string "..."]:<line>` traceback (if any), and HTTP
entries (status, url, timing, and `response_body`) — these tell you what the site actually
returned, which is more informative than the Lua error alone.

## 4. Recreate the login flow, plus an already-logged-in check

Using only the HAR from step 2 as ground truth (never guessed from memory of how the site
"probably" works), write the login logic:

- A `BASE` constant and the login form's/API's exact `action` URL and field names, per the HAR.
- An `is_logged_in(html)` (or equivalent JSON-shape) check: a pattern match on a known
  logged-in marker vs. a login-page marker — see `didaxis/script.lua`'s version for the pattern.
  Call this **first**, before attempting login, so a restored session that's already
  authenticated skips the login POST entirely (logging `ALREADY_LOGGED_IN`) — this is what
  step 6 verifies. Log `LOGIN_PAGE_FOUND` once you've recognised the login form.
- The `login(params)` function itself: a `fyde.http.post_form` (or `post_json`, if the HAR shows
  a JSON API) to that action URL, with the field names found there mapped to
  `params.username`/`params.password` (or whatever the site's own field names are — keep
  `params`'s keys matching `secret.json`'s conventional `username`/`password` unless the site's
  own terminology strongly suggests otherwise, as `impots` does with `fiscal-number`). Run
  `is_logged_in` again right after the POST to confirm it actually worked — a 200 with the login
  form still in the body means the credentials were rejected or the field names are wrong.
  Recognise the site's own "wrong password" message and `fail(helpers.INVALID_CREDENTIALS)` on
  it. With `fyde.browser`, the same flow is `helpers.open_and_wait` → `fill_first` →
  `click_first` → `wait_state` on logged-in / error / MFA markers.

If the login needs an MFA/OTP step, wire `helpers.ask_code` in for it (announce it with
`fyde.progress.step("waiting_for_verification_code")`; a rejected code is
`fail(helpers.MFA_FAILED)`), but don't try to drive it
through this unattended loop — tell the user once you reach this point so they can supply it
interactively for a one-off manual verification.

## 5. Run, fix, retry until login succeeds

Run per the mechanics above. Each iteration, compare the new report's last-progress-step/error
against the previous one:

- **Progressed further** (new error further into the script, or none) — the fix worked or at
  least helped; keep going on the new failure.
- **Same error, same line** — the edit didn't address the real cause; revisit the HAR instead of
  making a cosmetic variant of the same guess.
- **Regressed** (fails earlier than before) — revert that edit's reasoning, it broke something
  that was working.

**Advance when:** the report shows the post-login page passing `is_logged_in`, confirmed against
the real HTTP response, not assumed from a 200 status alone.

## 6. Re-run and confirm the second run doesn't log in again

Run the exact same binary invocation a second time, with the session/cookie state step 5 left
behind still in place (don't wipe `data/session/<name>.json`/`data/cookies/<name>.cookies.json`
first — that's the point of this check). Read the new report and confirm:

- `is_logged_in`'s pre-login check passed on the restored session, and
- the login POST was **not** issued a second time (no new `fyde.http.post_form`/`post_json`
  entry to the login URL in this run's report).

If the second run logs in again anyway, the `is_logged_in` check or the session/cookie restore
is wrong — fix it and repeat step 6 (not step 5) until a second consecutive run skips login.
Logging in on every single run is the kind of thing that gets an account rate-limited or
flagged, so don't treat this as optional polish.

## 7. Fetch the documents

Once a logged-in session is confirmed stable across runs, use `fyde.html.select` against the
authenticated page(s) to locate the documents section(s) — a dashboard link, a dedicated
"documents"/"bills"/"payslips" page per `didaxis/script.lua`'s `SECTIONS` pattern (and per
whatever the HAR's document-fetch entry, if present, already showed). For each extracted
document: `helpers.save_pdf(helpers.absolute(page.url, href), filename, fields)` over HTTP
(it only saves a 200 that really is a PDF, under a `sanitize`d name, so a logged-out HTML
redirect is skipped with a warning instead of saved), or `helpers.browser_save(selector,
filename, fields)` for a download only the webview can trigger. One document failing must log
a warning, not abort the run.

**Advance when:** the report (and `data/documents/<name>/`) shows at least one real document
saved, with content-type/byte-size consistent with a real file, not an HTML error page saved
under a `.pdf` name — go back through the run/fix/retry loop from step 5 if not.

## 8. Name and date the uploaded documents

Pass `fyde.save_document`'s third `fields` argument on every call from step 7 with:

- a `name`: a human-readable title (`"Facture EDF mars 2025"`), not just the sanitized
  filename, built from what the page shows (date, period, account...);
- `issued_on`: the date the document was issued on, when the site states it (an invoice's
  date, not its due, payment or order date), through `helpers.iso_date`;
- `attributes` the site states too (an amount, a reference, a period...), keyed by a default
  attribute's name (`../sdk/src/domains/documents/attributes/defaults.rs`) with its type.

An invalid date or attribute fails the upload, so pass only what the site actually gives. The
app guesses each document's type and folder from its text.
Re-run once more (per step 5's mechanics) after adding this and confirm the documents saved
under `data/documents/<name>/` carry those names, dates and attributes in their `.json`
metadata.

## Stopping

- **Success**: step 8 completes — documents are fetched, saved with their names, and step 6's
  double-run check held. Report what the script does and where it still might be fragile
  (guessed selectors not visible in the HAR/test account, etc.), and stop.
- **Stuck on a given step**: the same failure survives a genuinely different hypothesis at that
  step (selector drift, wrong URL, logged-out marker,
  bot-detection that blocks even `fyde.browser`). Say plainly which step is blocked and why, rather than guessing
  further at the same step indefinitely.
- **Token budget hit**: per step 1, the moment `baseline - current` from the
  `<total_tokens>N tokens left</total_tokens>` reminder exceeds the budget the user gave you,
  stop wherever you are (even mid-step) and report which step you reached and what's left.
- **Needs the user**: missing `secret.json` fields, a missing/incomplete HAR, an MFA/question
  prompt, or any page you need to see authenticated that you have no way to fetch yourself.

Before reporting success, run `luacheck scrapers/<name>/` (CI runs `luacheck scrapers/`) and
`cargo run -- check`. Never commit or push as part of this loop unless asked — leave the new script as working-tree
changes (plus the `secret.json.example` and `manifest.json` additions) for the user to review.
