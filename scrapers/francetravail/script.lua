-- Scraper for France Travail's ("Pôle emploi") job-seeker personal space
-- (candidat.francetravail.fr/espacepersonnel).
--
-- **Why this drives a real browser instead of `fyde.http`.** An earlier revision of this
-- script (see git history) drove the whole login flow - including ForgeRock/OpenAM's
-- callback-based auth tree - through `fyde.http`, replaying the tree's JSON callbacks by hand
-- (including a static, fabricated `DeviceProfileCallback` payload). That got through the
-- credentials step but was then rejected with a `401 authentFailed` right after submitting the
-- device-profile callback - most likely because a plain HTTP client can't produce what the real
-- page's device-fingerprinting JS computes (same symptom as `ameli/script.lua`'s header comment).
-- In `fyde.browser` the site's own JS runs, so the device-profile step is satisfied the normal
-- way.
--
-- **How the login works** (from the live pages and the XUI bundle, not from a real login):
--   1. `HOME_URL` is an Angular app (`<body class="... espace-numerique">`, `<app-root>`) that,
--      without a session, redirects to ForgeRock XUI on authentification-candidat.francetravail.fr
--      (`/connexion/XUI/`, `<body class="pe-connect ...">`), which renders each stage of the auth
--      tree client-side from a Handlebars template. Every template tags its root `#page` with a
--      `tag-page` value (read from the XUI chunks `connexion/XUI/<n>.<hash>.js`): see `STAGES`.
--   2. Credentials stage (`Connexion_compte/Saisie_identifiants`, confirmed live): `#identifiant`
--      and `#password`, submitted with `#submit`. XUI shows "Nom d'utilisateur ou mot de passe
--      incorrect, ..." on an `authentFailed` response only (XUI main bundle), seen live with
--      made-up credentials.
--   3. Then a `DeviceProfileCallback` stage XUI auto-submits (no `tag-page` of its own: the
--      transient page a real run saw ~1 s after submitting, which the previous revision took for
--      the final one), followed by the 2FA stages, all under `Connexion_compte/
--      Authentification_2FA/`: `Choix_du_canal` (links `a[tag-action=".../Choix_du_canal/SMS"]`,
--      `.../Courriel`, `.../Appli_mobile`), `Saisie_code` (an 8-digit code, one digit per
--      `#code-1`..`#code-8`, `#submit`; re-rendered with `#code-temporaire` "Il vous reste N
--      tentative(s)" after a wrong code), `Attente_Notification` (push approval in the mobile
--      app, polled by XUI itself), `Confirmation` (save this device: `#save-mc` / `#not-save-mc`),
--      `Delai_depasse` and `OTP_impossible` (dead ends), plus a generic error template
--      (`#message-annuler`). Once done, XUI redirects back to the Angular app.
--
-- **Not confirmed:** the 2FA stages and the landing back on the Angular app are implemented from
-- the templates above but have never been run with a real account; which channels a given
-- account is offered, and whether a saved device skips 2FA on later runs (the webview's storage
-- may not persist), are unknown. **Not implemented: document fetching** - nobody has seen the
-- logged-in pages yet. After login the run dumps the landing page and fails with an explicit
-- error instead of guessing.
--
-- Every capability this script uses comes from the `fyde` host table, implemented by
-- fyde-sdk's scrapers domain (see ../sdk/src/domains/scrapers/host/*.rs):
-- fyde.log, fyde.progress, fyde.browser, fyde.html, fyde.helpers.

local M = {}

local helpers = fyde.helpers
local fail = helpers.fail
local ask_code = helpers.ask_code
local sleep = helpers.sleep
local page_html = helpers.page_html

local HOME_URL = "https://candidat.francetravail.fr/espacepersonnel/"

local IDENTIFIANT_FIELD = "#identifiant"
local PASSWORD_FIELD = "#password"
local SUBMIT_CONTROL = "#submit"

local TAG_2FA = "Connexion_compte/Authentification_2FA/"

-- Each XUI stage by its template's `tag-page` (see header comment, point 1), plus the generic
-- error template and the Angular app XUI hands back to. Checked in order.
local STAGES = {
  { "login", selector = '[tag-page="Connexion_compte/Saisie_identifiants"]' },
  { "channel", selector = '[tag-page="' .. TAG_2FA .. 'Choix_du_canal"]' },
  { "code", selector = '[tag-page="' .. TAG_2FA .. 'Saisie_code"]' },
  { "push", selector = '[tag-page="' .. TAG_2FA .. 'Attente_Notification"]' },
  { "trust", selector = '[tag-page="' .. TAG_2FA .. 'Confirmation"]' },
  { "expired", selector = '[tag-page="' .. TAG_2FA .. 'Delai_depasse"]' },
  { "impossible", selector = '[tag-page="' .. TAG_2FA .. 'OTP_impossible"]' },
  { "error_page", selector = "#message-annuler" },
  { "app", selector = "body.espace-numerique" },
}

-- The channel links, by preference: a code by SMS or e-mail first (asked for through
-- fyde.input), the mobile app's push approval last.
local CHANNELS = {
  'a[tag-action="' .. TAG_2FA .. 'Choix_du_canal/SMS"]',
  'a[tag-action="' .. TAG_2FA .. 'Choix_du_canal/Courriel"]',
  'a[tag-action="' .. TAG_2FA .. 'Choix_du_canal/Appli_mobile"]',
}

local CODE_LENGTH = 8
local CODE_ATTEMPTS = "#code-temporaire"
local SAVE_DEVICE = "#save-mc"

-- The redirect to XUI and XUI's own rendering can take a while (a single `wait_for` issued
-- before the redirect dies with the page and always ran into its 31 s timeout: see the reports
-- of 2026-11-22), so pages are polled a second at a time instead.
local OPEN_TIMEOUT_MS = 60000
-- The Angular app loads (with its `espace-numerique` body) before redirecting a visitor with no
-- session to XUI, so it only counts as a session once it has stayed that long.
local APP_SETTLE_MS = 15000
local STAGE_TIMEOUT_MS = 45000
-- How long to leave for approving the login in the mobile app.
local PUSH_TIMEOUT_MS = 180000

-- Shown above the form after a refused identifiant/password (see header comment, point 2).
local BAD_CREDENTIALS = "mot de passe incorrect"

local function has(html, selector)
  return #fyde.html.select(html, selector) > 0
end

local function text_of(html, selector)
  local el = fyde.html.select(html, selector)[1]
  return el and helpers.trim(el.text) or ""
end

-- Which of `STAGES` the page shows, or "bad_credentials", or nil (loading, or a transient
-- stage like the device profile).
local function stage_of(html)
  if html:find(BAD_CREDENTIALS, 1, true) and has(html, STAGES[1].selector) then
    return "bad_credentials"
  end
  for _, stage in ipairs(STAGES) do
    if has(html, stage.selector) then
      return stage[1]
    end
  end
  return nil
end

-- Polls until the page shows a stage other than `current` (whose page is still being left, or
-- re-rendered) and returns it with the page; `still(html)` may return a stage name of its own
-- for a page still on `current`. After `timeout_ms`, returns the last stage seen (maybe nil).
-- `current` is never "app": the Angular app is where the login ends.
local function next_stage(current, timeout_ms, still)
  local waited = 0
  local stage, html
  repeat
    html = page_html()
    stage = stage_of(html)
    if stage == current and still then
      local verdict = still(html)
      if verdict then
        return verdict, html
      end
    end
    if stage and stage ~= current and stage ~= "app" then
      return stage, html
    end
    -- XUI's redirect back lands on the Angular app: take it once it has settled (see
    -- APP_SETTLE_MS), as it also shows on its way to XUI.
    if stage == "app" then
      local settled = 0
      while stage == "app" and settled < APP_SETTLE_MS do
        sleep(1000)
        settled = settled + 1000
        html = page_html()
        stage = stage_of(html)
      end
      waited = waited + settled
      if stage then
        return stage, html
      end
    end
    sleep(1000)
    waited = waited + 1000
  until waited >= timeout_ms
  return stage, html
end

local function snippet(html)
  local body = fyde.html.select(html, "body")[1]
  return helpers.trim(((body and body.text) or html):gsub("%s+", " ")):sub(1, 1500)
end

local function enter_code()
  local html = page_html()
  local attempts_before = text_of(html, CODE_ATTEMPTS)
  local code = ask_code("Code à " .. CODE_LENGTH .. " chiffres reçu de France Travail")
  if not code:match("^%d+$") or #code ~= CODE_LENGTH then
    fail(helpers.MFA_FAILED, "the code must be " .. CODE_LENGTH .. " digits")
  end
  for i = 1, CODE_LENGTH do
    fyde.browser:fill("#code-" .. i, code:sub(i, i))
  end
  fyde.browser:click(SUBMIT_CONTROL)
  -- A refused code re-renders the same stage with the attempts left (or fewer of them).
  return next_stage("code", STAGE_TIMEOUT_MS, function(page)
    local attempts = text_of(page, CODE_ATTEMPTS)
    if attempts ~= "" and attempts ~= attempts_before then
      return "code_rejected"
    end
    return nil
  end)
end

function M.run(params)
  fyde.progress.step("checking_session")
  fyde.browser:open(HOME_URL)
  sleep(1500)
  local stage, html = next_stage(nil, OPEN_TIMEOUT_MS)
  if stage == "app" then
    fyde.log.info("the espace personnel opened without the login form")
    fyde.log.info("ALREADY_LOGGED_IN")
  elseif stage ~= "login" then
    error("France Travail's login page did not load (stage: " .. tostring(stage) .. "): " .. snippet(html))
  else
    fyde.log.info("LOGIN_PAGE_FOUND")
    fyde.progress.step("logging_in")
    fyde.browser:fill(IDENTIFIANT_FIELD, params.username)
    fyde.browser:fill(PASSWORD_FIELD, params.password)
    fyde.browser:click(SUBMIT_CONTROL)

    stage, html = next_stage("login", STAGE_TIMEOUT_MS)
    local asked = false
    local function waiting_for_verification()
      if not asked then
        fyde.progress.step("waiting_for_verification_code")
        asked = true
      end
    end
    for _ = 1, 10 do
      fyde.log.info("login stage: " .. tostring(stage))
      if stage == "app" then
        break
      elseif stage == "bad_credentials" then
        fail(helpers.INVALID_CREDENTIALS)
      elseif stage == "login" then
        -- Still on the form without the error message after the whole wait.
        fail(helpers.INVALID_CREDENTIALS, "still showing the login form after submitting credentials")
      elseif stage == "channel" then
        local picked = helpers.click_first(CHANNELS)
        fyde.log.info("2FA channel: " .. picked)
        stage, html = next_stage("channel", STAGE_TIMEOUT_MS)
      elseif stage == "code" then
        waiting_for_verification()
        stage, html = enter_code()
      elseif stage == "code_rejected" then
        fail(helpers.MFA_FAILED, "France Travail refused the code: " .. text_of(html, CODE_ATTEMPTS))
      elseif stage == "push" then
        waiting_for_verification()
        fyde.log.info("waiting for the login to be approved in the France Travail app")
        stage, html = next_stage("push", PUSH_TIMEOUT_MS)
        if stage == "push" then
          fail(helpers.MFA_FAILED, "the login was not approved in the France Travail app in time")
        end
      elseif stage == "trust" then
        fyde.browser:click(SAVE_DEVICE)
        stage, html = next_stage("trust", STAGE_TIMEOUT_MS)
      elseif stage == "expired" or stage == "impossible" then
        fail(helpers.MFA_FAILED, "2FA stage " .. stage .. ": " .. snippet(html))
      elseif stage == "error_page" then
        error("France Travail showed an error during login: " .. snippet(html))
      else
        error("France Travail showed no known login stage after submitting: " .. snippet(html))
      end
    end
    if stage ~= "app" then
      error("France Travail's login did not reach the espace personnel (last stage: " .. tostring(stage) .. ")")
    end
    fyde.log.info("logged in")
  end

  -- TODO: document listing/downloading, once a real logged-in session's pages are captured.
  html = page_html()
  fyde.log.info("espace personnel page length: " .. #html)
  fyde.log.info("espace personnel page snippet: " .. html:sub(1, 2000))
  error(
    "logged in, but this script doesn't fetch documents yet (no logged-in page has been "
      .. "captured) - see the dumped page snippet above"
  )
end

return M
