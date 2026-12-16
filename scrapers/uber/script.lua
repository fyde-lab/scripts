-- Scraper for Uber's rider account (riders.uber.com): downloads the trip invoices.
--
-- Based on a 2017-era implementation:
-- `login.uber.com/login` gives the `_csrf_token`, then email/password/_csrf_token are posted
-- back to it (an HTTP error meant LOGIN_FAILED); trips are listed on `riders.uber.com/trips`
-- (`tbody .trip-expand__origin[data-target="#trip-<uuid>"]`, `a.btn.pagination__next` for
-- the next page) and each trip's invoice comes from `get_invoices?q={"trip_uuid":"<uuid>"}`
-- (`document_path` under `/invoice-gen`). Uber's login has long been replaced by
-- auth.uber.com (a JS app with phone/e-mail codes), so this flow is almost certainly
-- outdated; the login failure detection also checks that the login form is gone. Unverified
-- (see README.md). Confirmed broken (report of 2026-12-04): login.uber.com/login redirects to
-- auth.uber.com/v2, which has no `_csrf_token` input, and the signed-out trips page redirects
-- there too.

local M = {}

local LOGIN_URL = "https://login.uber.com/login"
local TRIPS_URL = "https://riders.uber.com/trips"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local has = helpers.has
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf

-- FIX_CHECK 1: login.uber.com/login now redirects to auth.uber.com/v2, which has no
-- `_csrf_token` input: what does that page actually serve (forms, inputs, scripts, the
-- markers of a JS login app or of an antibot), so the next iteration can rebuild the login?
-- The URL without its query (whose values may be state/nonce tokens), plus the query's names.
local function fix_check_url(url)
  url = tostring(url or "?")
  local names = {}
  for name in (url:match("%?(.*)$") or ""):gmatch("([^&=]+)=[^&]*") do
    names[#names + 1] = name
  end
  return (url:gsub("%?.*$", "")) .. ", query params = [" .. table.concat(names, ",") .. "]"
end

local function fix_check_page(label, page)
  local body = (page and page.body) or ""
  fyde.log.info("FIX_CHECK 1: " .. label .. " status = " .. tostring(page and page.status)
    .. ", url = " .. fix_check_url(page and page.url) .. ", body length = " .. #body)
  local title = fyde.html.select(body, "title")[1]
  fyde.log.info("FIX_CHECK 1: " .. label .. " title = " .. tostring(title and title.text or "?"))
  fyde.log.info("FIX_CHECK 1: " .. label .. " forms = " .. #fyde.html.select(body, "form")
    .. ", inputs = " .. #fyde.html.select(body, "input")
    .. ", buttons = " .. #fyde.html.select(body, "button")
    .. ", scripts = " .. #fyde.html.select(body, "script"))
  for i, input in ipairs(fyde.html.select(body, "input")) do
    if i > 15 then
      break
    end
    local a = input.attrs or {}
    fyde.log.info("FIX_CHECK 1: " .. label .. " input name = " .. tostring(a.name) .. ", type = "
      .. tostring(a.type) .. ", id = " .. tostring(a.id))
  end
  for i, script in ipairs(fyde.html.select(body, "script[src]")) do
    if i > 15 then
      break
    end
    fyde.log.info("FIX_CHECK 1: " .. label .. " script src = " .. tostring(script.attrs.src))
  end
  for _, marker in ipairs({ "__NEXT_DATA__", "__REDUX_STATE__", "window.__", "submit-form",
    "inAuthSessionID", "csrf", "x-csrf-token", "EMAIL_ADDRESS", "PHONE_NUMBER", "PASSWORD",
    "recaptcha", "arkose", "funcaptcha", "challenges.cloudflare.com", "cf-chl", "passkey",
    "webauthn", "noscript" }) do
    fyde.log.info("FIX_CHECK 1: " .. label .. " marker " .. marker .. " = "
      .. tostring(body:find(marker, 1, true) ~= nil))
  end
  local root = fyde.html.select(body, "body")[1]
  fyde.log.info("FIX_CHECK 1: " .. label .. " body excerpt = " .. ((root and root.html) or body):sub(1, 4000))
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_URL)
  fix_check_page("login page", page)
  local token = fyde.html.select(page.body, "input[name='_csrf_token']")[1]
  if not token then
    error("Uber login form not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = fyde.http.post_form(LOGIN_URL, { email = params.username, password = params.password, _csrf_token = token.attrs.value or "" })
  if resp.status >= 400 or has(resp, "input[name='_csrf_token'][value]") and has(resp, "input[name='password']") then
    fail(INVALID_CREDENTIALS, "HTTP " .. resp.status)
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(TRIPS_URL)
  if has(page, "tbody .trip-expand__origin") then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    -- FIX_CHECK 1: where does the signed-out trips page land (its auth.uber.com/v2 redirect
    -- carries query params the login probably needs to return to riders.uber.com)?
    fyde.log.info("FIX_CHECK 1: trips page status = " .. tostring(page.status) .. ", url = "
      .. fix_check_url(page.url))
    login(params)
    page = fyde.http.get(TRIPS_URL)
  end

  fyde.progress.step("downloading_documents")
  for _ = 1, 100 do
    for _, origin in ipairs(fyde.html.select(page.body, "tbody .trip-expand__origin")) do
      local uuid = (origin.attrs["data-target"] or ""):gsub("^#trip%-", "")
      local invoices = json_or_nil(fyde.http.get(TRIPS_URL:gsub("/trips$", "") .. '/get_invoices?q={"trip_uuid":"' .. uuid .. '"}').body)
      if type(invoices) == "table" and invoices[1] and invoices[1].document_path then
        local date = tostring(invoices[1].invoice_date or ""):sub(1, 10)
        save_pdf("https://riders.uber.com/invoice-gen" .. invoices[1].document_path, date .. "_uber_" .. uuid .. ".pdf", {
          name = "Facture Uber " .. date,
          issued_on = helpers.iso_date(date),
          attributes = { issuer = helpers.string_value("Uber") },
        })
      end
    end
    local next_link = fyde.html.select(page.body, "a.btn.pagination__next")[1]
    if not (next_link and next_link.attrs.href) then
      break
    end
    page = fyde.http.get(TRIPS_URL .. next_link.attrs.href)
  end
  fyde.progress.step("done")
end

return M
