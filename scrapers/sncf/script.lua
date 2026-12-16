-- Scraper for SNCF Connect (sncf-connect.com): downloads the trip proofs ("justificatifs de
-- voyage") of past trips.
--
-- Drives `fyde.browser`. `/app/account` now 301s to `/account`, which (per its Next.js bundle,
-- 2026-12) renders `button[data-test="account-disconnect-button"]` once signed in and nothing at
-- all otherwise: the old "Se connecter" card (`.MuiCardContent-root > div > button`) is gone.
-- The header's account control tells the two apart: a `button[aria-controls="nav-login-modal"]`
-- signed out, an `a[aria-controls="nav-login-modal"]` to `/account` signed in. Its login modal's
-- "Se connecter" only sets `window.location.href` to the BFF's
-- `/bff/api/v2/authenticate?redirectUri=<origin>/authenticate&state=..&screenHint=SIGN_IN&
-- channel=web&market=fr_FR`, so the script opens that URL itself. It redirects to Mon Identifiant
-- SNCF's Auth0 Universal Login (`auth.monidentifiant.sncf`, hence `monidentifiant.sncf` in
-- manifest.json's `allowed_domains`: the webview blocks navigations outside it), whose form is
-- Auth0's widget (`#auth0-widget-container`); its field selectors below are Auth0's standard
-- markup (`#username`, `#password`, `button[name=action]`, `#error-element-*`), not yet seen on
-- the live page, with the old SNCF form's (`#login`, `#pass1`, `#validate`, `.error`, `#otpCode`,
-- `#accessAccount`) kept as fallbacks. Past trips are under `/trips` (`#nav-tab-PASSED`, per its
-- bundle; `li[data-test="trip"]` unverified); the original implementation took each trip's proof
-- URL from the intercepted trips API answer (`tripDetails...tripProofOperation.url`) - this port
-- looks for those same JSON fields in the rendered page and downloads them. Login and documents
-- are unverified (see README.md).
--
-- The site is behind Datadome, which (at least for a fresh webview) answers `/app/account` with
-- an interactive captcha stub (`'rt':'c'`, served from geo.captcha-delivery.com) instead of the
-- app. The script never touches the captcha: `wait_past_datadome` gives a human a few minutes
-- to solve it in a `--visible` window, then carries on (the `datadome` cookie should spare the
-- following runs), or fails with an explicit "blocked by a Datadome captcha" error.

local M = {}

local ORIGIN = "https://www.sncf-connect.com"
local ACCOUNT_URL = ORIGIN .. "/account"
local TRIPS_URL = ORIGIN .. "/trips"
local LOGGED_IN = {
  "logged_in",
  selector = "button[data-test='account-disconnect-button'], a[aria-controls='nav-login-modal']",
}
local LOGGED_OUT = { "logged_out", selector = "button[aria-controls='nav-login-modal']" }
local USERNAME = { "#username", "input[name='username']", "#login" }
local PASSWORD = { "#password", "input[name='password']", "#pass1" }
local SUBMIT = { "button[type='submit'][name='action']", "#validate", "button[type='submit']", "input[type='submit']" }
local LOGIN_ERROR = "#error-element-password, #error-element-username, .ulp-input-error-message, #prompt-alert, .error"
local OTP = "#code, input[autocomplete='one-time-code'], #otpCode"
local BAD_CREDENTIALS = { "identifiant ou mot de passe", "mot de passe incorrect", "incorrect", "invalide", "non valide" }
-- Datadome answers some page loads with a stub whose inline script (`var dd={'rt':'c', ...,
-- 'host':'geo.captcha-delivery.com', ...}`) loads an interactive captcha from that host
-- (hence `captcha-delivery.com` in manifest.json's `allowed_domains`) instead of the app.
local DATADOME = { "datadome", text = { "captcha-delivery.com" } }
local DATADOME_TIMEOUT_MS = 180000

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains_any = helpers.contains_any
local trim = helpers.trim
local ask_code = helpers.ask_code
local save_pdf = helpers.save_pdf
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local fill_first = helpers.fill_first
local click_first = helpers.click_first

-- Summarises the current page (its controls and text) for an error message, so a failure on
-- this client-rendered site says what was rendered instead of the expected element.
local function describe_page()
  local html = page_html()
  local controls = {}
  for _, el in ipairs(fyde.html.select(html, "body button, body a[href*='login'], body a[href*='connect'], body input, body [data-test]")) do
    local label = trim((el.text or ""):gsub("%s+", " ")):sub(1, 40)
    local attrs = {}
    for _, name in ipairs({ "id", "name", "type", "data-test", "href" }) do
      if el.attrs[name] then
        attrs[#attrs + 1] = name .. "=" .. el.attrs[name]
      end
    end
    controls[#controls + 1] = "[" .. table.concat(attrs, " ") .. (label ~= "" and (" '" .. label .. "'") or "") .. "]"
    if #controls >= 40 then
      break
    end
  end
  return string.format("%d bytes of HTML; controls: %s; page says: %s", #html, table.concat(controls, " "), page_text():sub(1, 400))
end

-- Waits on `states` like `wait_state`, but when Datadome's captcha shows up instead, gives a
-- human (a `--visible` window) `DATADOME_TIMEOUT_MS` to solve it, then keeps waiting on
-- `states` once the real page is back. The script never interacts with the captcha itself.
local function wait_past_datadome(states, timeout_ms)
  local all = { DATADOME }
  for _, state in ipairs(states) do
    all[#all + 1] = state
  end
  local state = wait_state(all, timeout_ms)
  if state ~= "datadome" then
    return state
  end
  fyde.progress.step("waiting_for_captcha")
  fyde.log.warn("Datadome captcha shown; it must be solved by hand in the browser window (--visible)")
  -- Polls with `wait_for` alone: `html()` can take its full 10s timeout on the captcha page, and
  -- the sandbox has no clock, so each round must have a known upper bound (5s, +1s driver slack)
  -- for DATADOME_TIMEOUT_MS to mean anything.
  local selectors = {}
  for _, s in ipairs(states) do
    selectors[#selectors + 1] = s.selector
  end
  local target = table.concat(selectors, ", ")
  for _ = 1, DATADOME_TIMEOUT_MS / 5000 do
    if pcall(function()
      fyde.browser:wait_for(target, 5000)
    end) then
      return wait_state(states, timeout_ms)
    end
  end
  -- Not re-checked through `page_html()`: once the captcha's iframe has loaded the page stops
  -- answering script evals, so it reads back as "" rather than as the captcha.
  error("SNCF Connect is blocked by a Datadome captcha - run with --visible and solve it in the browser window")
end

-- Where the header's login modal sends the page (`initAuthentication` in the app's bundle),
-- with a fresh uuid-shaped `state`, as the app generates one.
local function login_url()
  local hex = {}
  for i = 1, 32 do
    hex[i] = string.format("%x", math.random(0, 15))
  end
  local h = table.concat(hex)
  local state = string.format("%s-%s-4%s-a%s-%s", h:sub(1, 8), h:sub(9, 12), h:sub(14, 16), h:sub(18, 20), h:sub(21, 32))
  return ORIGIN
    .. "/bff/api/v2/authenticate?redirectUri="
    .. helpers.url_encode(ORIGIN .. "/authenticate")
    .. "&screenHint=SIGN_IN&state="
    .. state
    .. "&channel=web&market=fr_FR"
end

local function any_of(selectors)
  return table.concat(selectors, ", ")
end

-- Fails with the login form's error: INVALID_CREDENTIALS when it says so (or the password field
-- is still there), a plain error otherwise.
local function rejected()
  local err = fyde.html.select(page_html(), LOGIN_ERROR)[1]
  local text = err and trim(err.text) or ""
  if contains_any(text, BAD_CREDENTIALS) or present(any_of(PASSWORD)) then
    fail(INVALID_CREDENTIALS, text)
  end
  error("SNCF login error: " .. text)
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.browser:open(login_url())
  if wait_past_datadome({ { "form", selector = any_of(USERNAME) .. ", " .. any_of(PASSWORD) } }, 45000) ~= "form" then
    error("SNCF Connect login form not found - " .. describe_page())
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  -- Auth0 can ask for the identifier alone first and for the password on its next page (which
  -- may carry the identifier as a hidden input, hence the `:not([type=hidden])`).
  local visible_username = {}
  for i, selector in ipairs(USERNAME) do
    visible_username[i] = selector .. ":not([type='hidden'])"
  end
  if not present(any_of(PASSWORD)) then
    fill_first(visible_username, params.username)
    click_first(SUBMIT)
    local step = wait_past_datadome({ { "password", selector = any_of(PASSWORD) }, { "error", selector = LOGIN_ERROR } }, 30000)
    if step == "error" then
      rejected()
    elseif step ~= "password" then
      error("SNCF Connect password field not shown - " .. describe_page())
    end
  elseif present(any_of(visible_username)) then
    fill_first(visible_username, params.username)
  end
  fill_first(PASSWORD, params.password)
  click_first(SUBMIT)
  local state = wait_past_datadome({ LOGGED_IN, { "otp", selector = OTP }, { "error", selector = LOGIN_ERROR } }, 45000)
  if state == "error" then
    rejected()
  elseif state == "otp" then
    fill_first({ "#code", "input[autocomplete='one-time-code']", "#otpCode" }, ask_code("Code de vérification SNCF Connect"))
    click_first(SUBMIT)
    state = wait_state({
      LOGGED_IN,
      { "continue", selector = "#accessAccount" },
      { "otp_error", selector = "#error-element-code, .ulp-input-error-message, #otpCode ~ .error, .error" },
    }, 45000)
    if state == "continue" then
      fyde.browser:click("#accessAccount")
      state = wait_state({ LOGGED_IN }, 30000)
    end
    if state ~= "logged_in" then
      fail(MFA_FAILED, page_text():sub(1, 200))
    end
  elseif state ~= "logged_in" then
    if present(any_of(PASSWORD)) then
      fail(INVALID_CREDENTIALS, "still on the login form")
    end
    error("SNCF Connect login did not complete - " .. describe_page())
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  fyde.browser:open(ACCOUNT_URL)
  local state = wait_past_datadome({ LOGGED_IN, LOGGED_OUT }, 45000)
  if state == "logged_out" then
    -- The header may show the signed-out control for a moment while the session loads.
    state = wait_state({ LOGGED_IN }, 5000) or state
  end
  if state == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("downloading_documents")
  fyde.browser:open(TRIPS_URL)
  wait_past_datadome({ { "trips", selector = "#nav-tab-PASSED" } }, 30000)
  if present("#nav-tab-PASSED") then
    fyde.browser:click("#nav-tab-PASSED")
    wait_state({ { "trip", selector = "li[data-test='trip']" } }, 30000)
  end
  local seen, count = {}, 0
  for url in page_html():gmatch('"tripProofOperation"%s*:%s*{[^}]-"url"%s*:%s*"([^"]+)"') do
    url = url:gsub("\\u002F", "/"):gsub("\\/", "/")
    if not seen[url] then
      seen[url] = true
      count = count + 1
      save_pdf(url, "SNCF_justificatif_" .. count .. ".pdf", {
        name = "Justificatif de voyage SNCF",
        attributes = { issuer = helpers.string_value("SNCF Connect") },
      })
    end
  end
  if count == 0 then
    fyde.log.warn("no trip proof URL found in the trips page")
  end
  fyde.progress.step("done")
end

return M
