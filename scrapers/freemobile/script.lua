-- Scraper for Free Mobile's customer area (mobile.free.fr/account): downloads every line's
-- monthly bills.
--
-- A NextAuth
-- login - `/account/v2/login/` for cookies, `/account/v2/api/auth/csrf` for `csrfToken`, then
-- `/account/v2/api/auth/callback/credentials` with username (digits only)/password (HTTP 401 =
-- bad credentials, unless its `?error=` is INTERNAL_ERROR/LEGACY_LOGIN_ERROR), then the same endpoint with the SMS `codeOtp` (401 = wrong code, up to 3
-- tries). Logged in when `/account/conso-et-factures` shows a "Déconnexion" button. Bills: the
-- latest (`a[download]`, `h3[class*="font-bold"]` "... - <month> <year>") and older ones
-- (`#invoices li`: `h3` month, `div > a` link), per line (`li.user a` when
-- `#multi-ligne-selector` is present). Unverified (see README.md).
--
-- Ported from woob's freemobile module (browser.py/pages.py), unconfirmed by a live run:
--   - the credentials endpoint comes from `/account/v2/api/auth/providers`
--     (`credentials.callbackUrl`, the hard-coded one stays as fallback); an `?error=` in the
--     answer's `url` fails the login even on a 200, ACCOUNT_BLOCKED is a temporary lock (not
--     INVALID_CREDENTIALS) worded with the login page's RSC `errorMessage` (`RSC: 1`, row `2:`);
--   - the SMS code is only asked when `/account/v2/api/auth/session` has a `user.otpId` (a
--     `trusted-devices` cookie skips it), and is posted with that `otpId` and `isTrusted=true`;
--     `INVALID_OTP` asks again, ACCOUNT_BLOCKED fails;
--   - bills come first from the v2 JSON API `/account/v2/api/SI/invoice` (`invoices`, plus the
--     multi-line recap `summaries`: `id`, `name` "Juillet 2026", `fileState` "done", `amount`,
--     `date`), each PDF from `/account/v2/api/SI/invoice/<id>`, after selecting the line with
--     `/account/?switch-user=<id>`; the HTML lists above are only the fallback when the API
--     answers no JSON.

local M = {}

local BASE = "https://mobile.free.fr"
local CALLBACK = BASE .. "/account/v2/api/auth/callback/credentials"
local MAIN_URL = BASE .. "/account/conso-et-factures"
local INVOICES_API = BASE .. "/account/v2/api/SI/invoice"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains = helpers.contains
local trim = helpers.trim
local sanitize = helpers.sanitize
local ask_code = helpers.ask_code
local absolute = helpers.absolute
local has = helpers.has
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf

local function is_logged_in(page)
  for _, button in ipairs(fyde.html.select(page.body, "button")) do
    if contains(button.text, "D\195\169connexion") then
      return true
    end
  end
  return false
end

local function csrf_token()
  return (json_or_nil(fyde.http.get(BASE .. "/account/v2/api/auth/csrf").body) or {}).csrfToken
end

-- woob's `get_auth_provider`: NextAuth's providers list gives the credentials callback URL.
local function credentials_url()
  local ok, providers = pcall(function()
    return json_or_nil(fyde.http.get(BASE .. "/account/v2/api/auth/providers").body)
  end)
  local url = ok and type(providers) == "table" and type(providers.credentials) == "table" and providers.credentials.callbackUrl
  if type(url) == "string" and url:match("^https://mobile%.free%.fr/") then
    return url
  end
  return CALLBACK
end

-- NextAuth answers `{"url": ".../error?error=<code>"}` (on a 401, and per woob sometimes on a
-- 200 too).
local function error_code(resp)
  local url = (json_or_nil(resp.body) or {}).url
  return type(url) == "string" and url:match("[?&]error=([%w_]+)") or nil
end

-- woob's `LoginRSCPage.get_error`: the login page's React Server Component payload (`RSC: 1`)
-- carries the shown error in row `2:`, 4th element, `errorMessage` ("$undefined" when none).
local function login_error_message()
  local ok, message = pcall(function()
    local rsc = fyde.http.get(BASE .. "/account/v2/login", { RSC = "1" })
    for line in (rsc.body or ""):gmatch("[^\n]+") do
      local row = line:match("^2:(.*)$")
      if row then
        local value = json_or_nil(row)
        local props = type(value) == "table" and value[4]
        return type(props) == "table" and props.errorMessage or nil
      end
    end
  end)
  if ok and type(message) == "string" and message ~= "$undefined" and trim(message) ~= "" then
    return trim(message)
  end
  return nil
end

local function blocked(code)
  error("Free Mobile account temporarily blocked (" .. code .. "): " .. (login_error_message() or "too many attempts, try again later"))
end

-- woob's `handle_otp`: the code is posted with the session's `otpId`; INVALID_OTP is a wrong
-- code, ACCOUNT_BLOCKED a lock, anything else a site error.
local function confirm_otp(callback, otp_id)
  fyde.progress.step("waiting_for_verification_code")
  for try = 1, 3 do
    local code = ask_code("Code reçu par SMS de Free Mobile")
    local resp = fyde.http.post_form(callback, {
      codeOtp = code,
      otpId = otp_id,
      redirect = "false",
      isTrusted = "true",
      csrfToken = csrf_token() or "",
      callbackUrl = BASE .. "/account/v2/otp",
      json = "true",
    })
    local err = error_code(resp)
    if err == "ACCOUNT_BLOCKED" then
      blocked(err)
    elseif resp.status < 400 and not err then
      return
    elseif resp.status >= 400 and resp.status ~= 401 then
      error("Free Mobile OTP check answered HTTP " .. resp.status)
    elseif err and err ~= "INVALID_OTP" then
      error("Free Mobile OTP check failed on its side (" .. err .. ")")
    end
    -- A 401, or INVALID_OTP: a wrong code.
    fyde.log.warn("wrong code (try " .. try .. "/3)")
  end
  fail(MFA_FAILED, "three wrong SMS codes")
end

local function login(params)
  fyde.progress.step("logging_in")
  if not tostring(params.username):match("^%d+$") then
    fail(INVALID_CREDENTIALS, "the Free Mobile login is a number")
  end
  local page = fyde.http.get(BASE .. "/account/v2/login/")
  if page.status >= 400 then
    error("Free Mobile login page answered HTTP " .. page.status)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local callback = credentials_url()
  local csrf = csrf_token()
  if not csrf then
    error("Free Mobile returned no CSRF token")
  end
  local resp = fyde.http.post_form(callback, {
    username = params.username,
    password = params.password,
    redirect = "false",
    csrfToken = csrf,
    callbackUrl = BASE .. "/account/v2/login",
    json = "true",
  })
  local code = error_code(resp)
  if code == "ACCOUNT_BLOCKED" then
    -- woob raises BrowserUserBanned: a lock after too many tries, the password may be right.
    blocked(code)
  elseif resp.status == 401 then
    -- The login page shows "Identifiant ou mot de passe incorrect" for INVALID_CREDENTIALS /
    -- TWO_ATTEMPTS_LEFT / ONE_ATTEMPT_LEFT, but only a generic error for these two.
    if code == "INTERNAL_ERROR" or code == "LEGACY_LOGIN_ERROR" then
      error("Free Mobile login failed on its side (" .. code .. ")")
    end
    fail(INVALID_CREDENTIALS, code)
  elseif resp.status >= 400 then
    error("Free Mobile login answered HTTP " .. resp.status)
  elseif code then
    if code == "INVALID_CREDENTIALS" or code == "TWO_ATTEMPTS_LEFT" or code == "ONE_ATTEMPT_LEFT" then
      fail(INVALID_CREDENTIALS, code)
    end
    error("Free Mobile login failed (" .. code .. "): " .. (login_error_message() or "no message"))
  end
  -- woob only asks for the code when the session has an `otpId` (a trusted device gets none).
  local session = json_or_nil(fyde.http.get(BASE .. "/account/v2/api/auth/session").body)
  local user = type(session) == "table" and session.user or nil
  local otp_id = type(user) == "table" and user.otpId or nil
  if type(session) == "table" and otp_id == nil then
    fyde.log.info("no otpId in the session: no SMS code to confirm (type2FA " .. tostring(type(user) == "table" and user.type2FA) .. ")")
    return
  end
  confirm_otp(callback, otp_id ~= nil and tostring(otp_id) or "")
end

-- A bill's attributes: Free Mobile issues it, and a line's bills share its number ("ligne" when
-- the page didn't show it).
local function bill_attributes(line)
  return {
    issuer = helpers.string_value("Free Mobile"),
    contract_reference = line ~= "ligne" and helpers.string_value(line) or nil,
  }
end

local function save_bill(href, label, line)
  local month = label:gsub("^.*%-", "")
  save_pdf(BASE .. href, line .. "_" .. sanitize(trim(month)) .. "_freemobile.pdf", {
    name = "Facture Free Mobile " .. trim(month) .. " (" .. line .. ")",
    attributes = bill_attributes(line),
  })
end

local function save_page_bills(page, line)
  local latest = fyde.html.select(page.body, "a[download]")[1]
  local title = fyde.html.select(page.body, "h3[class*='font-bold']")[1]
  if latest and latest.attrs.href then
    save_bill(latest.attrs.href, title and title.text or "derniere", line)
  end
  for _, item in ipairs(fyde.html.select(page.body, "#invoices li")) do
    local link = fyde.html.select(item.html, "div > a")[1]
    local h3 = fyde.html.select(item.html, "h3")[1]
    if link and link.attrs.href then
      save_bill(link.attrs.href, h3 and h3.text or "", line)
    end
  end
end

-- woob's `InvoicesPage`: the selected line's bills (`invoices`) and multi-line recaps
-- (`summaries`); nil when the API doesn't answer JSON (the HTML lists are used then).
local function api_invoices()
  local ok, resp = pcall(fyde.http.get, INVOICES_API, { Accept = "application/json" })
  local doc = ok and resp.status == 200 and json_or_nil(resp.body) or nil
  if type(doc) ~= "table" or (type(doc.invoices) ~= "table" and type(doc.summaries) ~= "table") then
    fyde.log.info("the invoices API gave no JSON list" .. (ok and (" (HTTP " .. resp.status .. ")") or ": " .. tostring(resp)))
    return nil
  end
  return doc
end

local function save_api_bills(doc, line)
  for _, kind in ipairs({ "invoices", "summaries" }) do
    local recap = kind == "summaries"
    for _, bill in ipairs(type(doc[kind]) == "table" and doc[kind] or {}) do
      local label = trim(tostring(bill.name or ""))
      local day = tostring(bill.date or ""):match("^(%d%d%d%d%-%d%d%-%d%d)") or ""
      if bill.id == nil then
        fyde.log.debug("skipping a bill without id")
      elseif bill.fileState ~= nil and bill.fileState ~= "done" then
        fyde.log.info("bill " .. tostring(bill.id) .. " has no file yet (" .. tostring(bill.fileState) .. ")")
      else
        -- A JSON number may decode as a float: format it back as the integer id.
        local id = type(bill.id) == "number" and string.format("%d", bill.id) or tostring(bill.id)
        local title = "Facture Free Mobile " .. (recap and "multiligne " or "") .. (label ~= "" and label or day)
        save_pdf(
          INVOICES_API .. "/" .. id,
          sanitize(line .. "_" .. (day ~= "" and day or id) .. (recap and "_recap" or "") .. "_freemobile") .. ".pdf",
          {
            name = title .. (recap and "" or " (" .. line .. ")"),
            issued_on = helpers.iso_date(day),
            -- A multi-line recap isn't one line's.
            attributes = recap and { issuer = helpers.string_value("Free Mobile") } or bill_attributes(line),
          }
        )
      end
    end
  end
end

-- Bills of the currently selected line: the v2 API first, the HTML page as fallback.
local function save_line_bills(page, line)
  local doc = api_invoices()
  if doc then
    save_api_bills(doc, line)
  elseif page then
    save_page_bills(page, line)
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(MAIN_URL)
  -- The v2 invoices API only answers JSON to a signed-in session (woob reads it in v2 only).
  if is_logged_in(page) or api_invoices() then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
    page = fyde.http.get(MAIN_URL)
    if not is_logged_in(page) and not api_invoices() then
      error("no logout button after a successful login")
    end
  end

  fyde.progress.step("downloading_documents")
  if has(page, "#multi-ligne-selector") then
    for _, user in ipairs(fyde.html.select(page.body, "li.user")) do
      local link = fyde.html.select(user.html, "a")[1]
      local msisdn = fyde.html.select(user.html, "span.msidn, span.msisdn")[1]
      local number = ((msisdn and msisdn.text or user.text):match("0%d ?%d%d ?%d%d ?%d%d ?%d%d") or "ligne"):gsub(" ", "")
      if link and link.attrs.href then
        -- Opening the line's link (`?switch-user=<id>`) selects it, which the API then follows.
        save_line_bills(fyde.http.get(absolute(BASE .. "/account/", link.attrs.href)), number)
      end
    end
  else
    local msisdn = fyde.html.select(page.body, "#user-msisdn")[1]
    save_line_bills(page, msisdn and (msisdn.text:gsub("%s", "")) or "ligne")
  end
  fyde.progress.step("done")
end

return M
