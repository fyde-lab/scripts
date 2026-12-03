-- Scraper for Pajemploi (pajemploi.urssaf.fr), Urssaf's service for parents employing a
-- child-minder: login only for now, documents not ported yet.
--
-- The original
-- www.pajemploi.urssaf.fr/pajeweb JSP pages (logindec.htm, connect.htm, ajaxlistebs.jsp...) now
-- all redirect to urssaf.fr's "se connecter" hub. Pajemploi is now an Angular SPA
-- (pajemploi.urssaf.fr, `assets/configuration/env.js`) that logs in through Urssaf's OIDC
-- provider (login.urssaf.fr, the same login page as `scrapers/cesu`) and reads everything from
-- api.urssaf.fr/paje/apaj/v1 with a bearer token kept by the SPA - out of reach of `fyde.http`.
-- So the login is driven through `fyde.browser`: opening the SPA redirects (OIDC code flow,
-- PKCE computed by the SPA) to login.urssaf.fr's Pajemploi-branded "Se connecter - Pajemploi"
-- page (confirmed live, 2026-12-03): `#formConnexion` with `#mail` (name `username`) and
-- `#password`, submitted by its `button[type=submit]`, whose jQuery click handler POSTs JSON to
-- `/api/oauth/v1/login` (synchronous XHR) and follows the `redirect` it gets back. A rejected
-- login un-hides `#connexion_control-error` (it's always in the DOM, hidden with `d-none`, so its
-- text alone means nothing) with the server's message. Until Nov 2026 this was cesu's
-- `#username`/`#btn-valider` form, which is why every run then timed out without finding it.
-- A `#code` field means an emailed one-time code (cesu's MFA page, `#verify` submits it); the
-- page's shared script also has a multi-box OTP page (`#champOtp`) and a contact-choice page
-- (`#formContact`), which this script recognises but can't answer.
-- Not verified (no account): the MFA step and what the SPA shows once logged in (looked for as a
-- "déconnexion" control) - and the payslips/tax certificates aren't ported to the new API: a
-- successful login stops with an explicit error. See README.md.

local M = {}

local APP_URL = "https://pajemploi.urssaf.fr/"
local USERNAME_FIELD = "#formConnexion #mail"
local PASSWORD_FIELD = "#formConnexion #password"
local SUBMIT_CONTROL = "#formConnexion button[type=submit]"
-- The error panel, once the page has un-hidden it.
local LOGIN_ERROR = "#connexion_control-error:not(.d-none)"
local MFA_CODE_FIELD = "#code"
local MFA_SUBMIT_CONTROL = "#verify"
local UNSUPPORTED_MFA = "#champOtp, #formContact"
local LOGGED_IN_TEXT = { "déconnexion", "se déconnecter" }
-- Error messages login.urssaf.fr shows in the error panel after a rejected login - the last one
-- is its 30-minute lockout after 3 failed attempts (confirmed), reported as rejected credentials
-- too.
local BAD_CREDENTIALS = { "identifiant ou mot de passe", "incorrect", "invalide", "tentatives de connexion ont échoué" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains_any = helpers.contains_any
local trim = helpers.trim
local ask_code = helpers.ask_code
local has = helpers.has
local sleep = helpers.sleep
local page_html = helpers.page_html

-- Polls the page every second for up to `timeout_ms` and returns the first state seen:
-- "mfa", "unsupported_mfa", "login" (the credentials form), or "logged_in" (no form, a logout
-- control) - nil on timeout. Polling with short reads survives the OAuth redirects between
-- login.urssaf.fr and the SPA, where a long `wait_for` would die with the page it was issued
-- against. With `after_submit`, the credentials form only counts once its error panel shows
-- ("rejected", with the panel's text), since it stays on screen for a moment after the click
-- whatever the outcome.
local function wait_state(timeout_ms, after_submit)
  for _ = 1, math.ceil(timeout_ms / 1000) do
    local html = page_html()
    if has(html, MFA_CODE_FIELD) then
      return "mfa", html
    elseif has(html, UNSUPPORTED_MFA) then
      return "unsupported_mfa", html
    elseif has(html, USERNAME_FIELD) then
      if not after_submit then
        return "login", html
      end
      local alert = fyde.html.select(html, LOGIN_ERROR)[1]
      if alert then
        return "rejected", alert.text
      end
    else
      local body = fyde.html.select(html, "body")[1]
      if contains_any(body and body.text or "", LOGGED_IN_TEXT) then
        return "logged_in", html
      end
    end
    sleep(1000)
  end
  return nil, page_html()
end

local function login(params)
  fyde.log.info("LOGIN_PAGE_FOUND")
  fyde.progress.step("logging_in")
  fyde.browser:fill(USERNAME_FIELD, params.username)
  fyde.browser:fill(PASSWORD_FIELD, params.password)
  fyde.browser:click(SUBMIT_CONTROL)
  local state, html = wait_state(45000, true)
  if state == "rejected" then
    if contains_any(html, BAD_CREDENTIALS) then
      fail(INVALID_CREDENTIALS, "rejected by Urssaf")
    end
    error("Urssaf refused the login: " .. trim(html), 0)
  elseif state == "unsupported_mfa" then
    error("Urssaf asks for a verification step this script can't answer yet (multi-box code or "
      .. "contact choice page)", 0)
  elseif state == nil and has(html, USERNAME_FIELD) then
    fail(INVALID_CREDENTIALS, "still on the login form")
  elseif state == "mfa" then
    fyde.progress.step("waiting_for_verification_code")
    fyde.browser:fill(MFA_CODE_FIELD, ask_code("Code reçu par e-mail de l'Urssaf (Pajemploi)"))
    pcall(function()
      fyde.browser:click("#rememberDeviceConsent")
    end)
    fyde.browser:click(MFA_SUBMIT_CONTROL)
    sleep(2000)
    if wait_state(45000) ~= "logged_in" then
      fail(MFA_FAILED, "no logged-in page after the one-time code")
    end
  elseif state ~= "logged_in" then
    error("Pajemploi login did not complete (no logged-in page after submitting)")
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  fyde.browser:open(APP_URL)
  sleep(1500)
  local state = wait_state(45000)
  if state == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  elseif state == "login" then
    login(params)
  else
    error("Pajemploi login page not found (neither the Urssaf login form nor a logged-in page)")
  end
  error("logged in, but Pajemploi's documents (payslips, tax certificates) aren't ported to its new "
    .. "API yet - see this script's header comment", 0)
end

return M
