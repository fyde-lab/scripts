# CLAUDE.md

`fyde-scripts` holds the Lua scraper scripts (`scrapers/<name>/script.lua`) run by `../sdk`'s
`scrapers` domain, plus `src/main.rs`, a small Rust CLI that runs them locally. Depends on
`fyde-sdk` as a git dependency on `fyde-lab/sdk`'s `master` branch, pinned to a commit by
`Cargo.lock`: run `cargo update -p fyde-sdk` to pick up newer sdk commits. To build against a
local `../sdk` checkout instead, add `[patch."https://github.com/fyde-lab/sdk.git"]
fyde-sdk = { path = "../sdk" }` to `Cargo.toml` (don't commit it). `../sdk/...` paths below
point at that repo's sources.

## Critical rules

- **Never read `secret.json` (or any `secret*.json`) with any tool** — it holds real
  third-party credentials. To run a scraper, run the `cargo run --` command via Bash without
  printing the file, or ask the user to run it. Never commit it (it's gitignored).
  `data/cookies/` and `data/session/` hold live sessions: don't read them either.
- Any manual edit to a manifest's `status` must also set `status.last_updated` to today
  (`YYYY-MM-DD`), then re-run `cargo run -- status-table` — never edit README.md's status table
  by hand.
- Every scraper folder has a `changelog.md` next to `script.lua`: a first line stating what the
  script is for (the site, what it fetches), then the history of its changes, newest first,
  **one line per change** giving what changed and why:
  `- YYYY-MM-DD: <what changed> — <why>`. Any change to a scraper (`script.lua`,
  `manifest.json`, `logo.png`) adds its line in the same commit; a new scraper starts its
  `changelog.md` with a "created" line. A folder without one gets it on its next change (no
  backfilled history). The CLI and `publish` ignore it.
- New scrapers follow the contract below; use the `create-script` skill (`.claude/skills/`) to
  write one, and `fix-script` to fix published ones from the reports their failed runs uploaded
  (read through the server's admin MCP, one change published to the store + `FIX_CHECK` logs per
  iteration).

## Commands

```sh
cargo run -- run didaxis impots              # run scrapers in order (--visible, --documents-dir, --storage, --secrets)
cargo run -- check                           # load every script in the sandbox without running it (no network)
cargo run -- list                            # every scraper with its manifest name/short description
cargo run -- status [name...]                # print manifest `status` objects
cargo run -- status-table                    # regenerate README.md's status table
cargo run -- publish [name...] [--store URL]   # upload scrapers to the script store, pending review (API token in FYDE_STORE_TOKEN, or --token-stdin)
cargo run -q -- admin-token --username U --password-stdin [--server URL]   # open an admin session and print its token (e.g. the admin MCP's bearer token); never logs out
tests/login_smoke.sh [name...]               # live-site smoke test with fake credentials (writes manifest status)
```

CI (`.github/workflows/ci.yml`) runs: `luacheck scrapers/` (config in `.luacheckrc`),
`cargo run -- check`, `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`,
`cargo build`. The host logic is tested in `../sdk`; the only Rust tests here are
`src/browser_usage.rs`'s (`cargo test`, not run by CI).
`check` only catches syntax errors, scripts that don't return a `run` function and a manifest
`uses_browser` that doesn't match its script — it calls nothing inside `run`, so it won't catch
a bad `fyde.*` call.

Dev shell: `shell.nix` via direnv (`use nix`) — pinned rustc, `protobuf`, and the
`cmake`/`perl`/`go`/`clang` toolchain `../sdk`'s vendored BoringSSL needs. `../sdk`'s
`build.rs`, and this crate's own (the `users.v1` client for `admin-token`), also need
`buf` on `PATH` (or `FYDE_PROTO_DIR=../server/protos`).

## How `publish` works

Scripts live in the script store (fyde-lab/store): the fyde server only serves each script's
latest version approved there. `src/publish.rs` uploads each scraper folder as is
(`manifest.json`, `script.lua`, `logo.png` when present, type `scraper`) to the store's
`POST /api/v1/publish` (`--store`, or `FYDE_STORE_URL`, default `http://127.0.0.1:40060`), with
an API token of a store account (`Authorization: Bearer`; `FYDE_STORE_TOKEN`, or the first line
of stdin with `--token-stdin`; created on the store under /my/tokens, shown once, `fst_...`).
The store parses the manifest itself (keep its reader, `scripts::manifest`, in step with
`ScraperManifest`) and makes it a new version of that account's script with the manifest's
`name`, or a new script, **pending an admin's review** on the store; it adds nothing when the
latest version already holds the same content, so an unchanged scraper keeps its version. A
manifest is loaded here first, so a malformed one fails like `check`. One scraper refused
doesn't stop the others: the command fails at the end naming them.

`admin-token` (`src/admin_token.rs`) still logs into the fyde server: OPAQUE over `users.v1`
(same ciphersuite and Argon2id parameters as `../sdk`'s `users/crypto.rs`; keep them in sync),
opening an admin session whose token it prints, for the server's admin MCP.

## How `run` works

`run` doesn't build a full `fyde_sdk::Client` (no server, login or sync is needed — a scraper
only talks to a third-party site). It calls `fyde_sdk::init_dev_scrapers`, which wires:

- cookie/session persistence as one JSON file per scraper under `--storage` (default `data/`,
  `cookies/` and `session/` subdirectories); the sdk saves each run's debug report under
  `--storage/reports/`;
- `DevDocumentsClient` (`../sdk/src/domains/documents/dev.rs`): `fyde.save_document` writes
  plain files under `--documents-dir` (default `data/documents`) instead of encrypting/uploading.
- `fyde.browser` on `fyde_browser_wry::WryEngine` (the sdk repo's `browser-wry/` crate, a
  `wry` webview in a `tao` window), passed as `init_dev_scrapers`' `browser_engine`.

Each scraper's `parameters` come from `--secrets` (default `secret.json`, see
`secret.json.example`): `{"<scraper>": {"parameters": {...}}}`, passed as-is to the script's
`run(parameters)`. The report records every `fyde.http` text response body and each page
`fyde.browser:open` loads (the sdk always does, as for the app's runs); `--visible` shows
the `fyde.browser` window. Progress prints to the terminal; `fyde.input.ask` blocks on stdin.

## `scrapers/<name>/manifest.json`

Committed next to `script.lua` (and `logo.png`, `changelog.md`). Fields (struct `ScraperManifest` in
`src/main.rs`):

- `name`, `description`, `short_description` — marketplace metadata sent by `publish`;
  `homepage` is not read by the CLI.
- `wreq_emulation` (required) — Chrome TLS/HTTP2 fingerprint for `fyde.http`; off only where
  a WAF rejects it anyway (e.g. `ameli`).
- `follow_redirects` (default `true`) — set `false` to inspect a redirect (`Location`) yourself.
- `uses_browser` (default `false`) — whether the script drives `fyde.browser`, directly or
  through a browser helper (`helpers.open_and_wait`, `wait_state`, `page_html`, ...: the
  `fyde.helpers` built on it, found by `src/browser_usage.rs` in the sdk's `helpers.lua`).
  `publish` sends it so the app can start the browser while setting a run up; `check` fails a
  manifest whose value doesn't match its script (comments and strings don't count). Every
  manifest sets it explicitly.
- `allowed_domains` — only these hosts (and subdomains) are reachable by `fyde.http` /
  `fyde.browser:open`; anything else fails the run. The sdk fails closed (an omitted or empty
  list allows nothing), so every scraper must list its
  real sites, including third-party ones the login needs (e.g. `challenges.cloudflare.com`).
- `parameters` — what the user must supply (`label`, `placeholder`, `type`, `required`,
  `secret`, and for a `string` optionally `choices`: `[{"value", "label"}]`, the only values it
  accepts, which clients offer as a select), published with the script; `login_smoke.sh` builds
  fake credentials from it (a parameter's first choice, if it has some). Loading a manifest
  refuses choices on a non-string or with a blank or repeated value.
- `status` — `state` (`verified`/`broken`/`blocked`/`wip`), `last_updated`, the four checks
  (`login_page_found`, `invalid_credentials_detected`, `login_ok`, `documents_fetched`:
  `passed`/`failed`/`not_tested`/`not_applicable`), `antibot_name`/`antibot_status`, `notes`.
  Semantics are documented in README.md's "Status" section.

## Scraper contract

A script returns a table with a single `run(parameters)` function and only uses the `fyde`
host table (`log`, `http`, `html`, `json`, `progress`, `input`, `save_document`, `session`,
`browser`, `helpers`) — see `../sdk/src/domains/scrapers/host/`. The sandbox has no `require`,
`io`, `os` or `load`. Every scraper must:

- check the restored session first and skip login if valid, logging `ALREADY_LOGGED_IN`; log
  `LOGIN_PAGE_FOUND` once the login form/endpoint is recognised;
- fail with exactly `error("INVALID_CREDENTIALS", 0)` for a rejected username/password and
  `error("MFA_FAILED", 0)` for a rejected/unanswered one-time code (`helpers.fail` does this);
- call `fyde.progress.step` only with a `ProgressStep` name — `checking_session`,
  `logging_in`, `waiting_for_verification_code`, `waiting_for_captcha`, `listing_documents`,
  `downloading_documents`, `done` — any other string raises (the app words steps in the user's
  language); call it once when a stage starts, not per item. `fyde.progress.update(current,
  total)` takes no message;
- pass every `fyde.save_document` a human-readable `name`, plus the `issued_on` date
  (`helpers.iso_date`) and `attributes` the site states (README.md's "Document metadata"): the
  app reads none off the PDF, but still guesses its type and folder;
- skip documents a previous run already saved: `helpers.save_pdf` does it by URL (pass
  `{ refresh = true }` as its 5th argument for a fixed URL whose document changes, e.g. a
  dated certificate); a script downloading by itself checks `helpers.already_saved(url)`
  first and calls `helpers.mark_saved(url)` after `fyde.save_document` (both keyed in
  `fyde.session.saved_urls`);
- keep a header comment stating what it scrapes and what is/isn't confirmed or blocked.

Shared helpers come from `fyde.helpers` (`../sdk/src/domains/scrapers/host/helpers.lua`): alias
the ones a script uses at its top (`local helpers = fyde.helpers`, `local fail = helpers.fail`,
...) instead of copying them. A helper more than one script needs goes into `helpers.lua` (an
sdk change), not into a script.

## Plain HTTP first, the browser only where it's needed

Prefer `fyde.http` (the site's JSON APIs, or its HTML) to `fyde.browser`: it's faster, needs no
webview, and its runs are easier to debug from reports. Reach for the browser only when plain
HTTP can't get through: a complex login page, or an antibot whose JS must actually run (F5's form
hooks on `ameli`, Akamai, DataDome), a captcha a human must solve.

Even then, keep the browser to the login phase, then reuse its cookies and session from
`fyde.http` for the listing and downloads:

- check the session over `fyde.http` first; if it's valid, do the whole run over plain HTTP,
  without opening the browser;
- otherwise log in through the browser, then call `fyde.browser:close()`: it closes the webview
  and hands its cookies to `fyde.http`'s jar (and to the next run), so the listing and downloads
  carry on over `fyde.http` in the same run. Every later `fyde.browser` call fails, so finish
  with the browser first;
- check the session over `fyde.http` right after `close()`: some antibots (DataDome, Akamai) tie
  their cookie to the browser's fingerprint and refuse it over plain HTTP. When they do, skip
  `close()` and download through the webview instead (`fyde.browser:download` /
  `helpers.browser_save`, see `mercermasante`).

Never rely on the user closing the browser window: the cookies go with it, and the next run
starts logged out.

## Host gotchas (learned from verified scrapers)

- `fyde.http` can't read a cookie's value, and only downloads via GET.
- Cookies set in `fyde.browser` reach `fyde.http`'s jar only after `fyde.browser:close()` (or
  when the run ends), so `fyde.http` gets 401 right after a browser login until it's called
  (see "Plain HTTP first").
- A single long `wait_for` issued while a click navigates dies with the old page; poll with
  short repeated waits instead (`helpers.wait_state`, or `ameli`'s `wait_across_navigation`).
- Submit forms by `click`ing the real submit control: bot-mitigation JS hooks the real submit
  event (`ameli`).
- Some sites need cookies planted before login with `fyde.http.set_cookie` (`boursobank`).
- Datadome/Akamai-style protections and client-rendered pages usually need `fyde.browser`
  (for the login, then back to `fyde.http`, see above); record findings in the manifest's
  `antibot_*` fields and the script header.
