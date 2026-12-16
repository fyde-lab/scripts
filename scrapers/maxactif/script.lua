-- Scraper for MAX ACTIF (www.maxactif-tgvinoui.sncf), SNCF's TGV INOUI commuter subscription:
-- downloads the subscription's monthly invoices ("Mes factures").
--
-- Plain HTTP throughout (built from a HAR of a real login, 2026-11-24). The site is a SPA over
-- a JSON API under `/api/public/` (headers `x-client-app: MAX_ACTIF`, ...; `x-client-auth:
-- true` once signed in) authenticated by an `auth` cookie (30 days). Signing in goes through
-- MonIdentifiant SNCF, an Auth0 tenant (auth.monidentifiant.sncf): `/api/public/auth/init`
-- gives the `/authorize` URL, then Auth0's Universal Login screens follow one another, each a
-- form POST carrying the `state` from its URL - `/u/login/identifier` (email), `/u/login/password`,
-- a `/u/custom-prompt/<id>` (an Auth0 Forms "ask_slo" step), `/u/mfa-detect-browser-capabilities`
-- and `/u/mfa-email-challenge` (a code e-mailed on every login) - before Auth0 redirects to
-- `/auth/login/callback?code=...`, whose code `POST /api/public/auth/callback` trades for the
-- `auth` cookie. The screens are rendered client-side (Auth0 ACUL): their data, including
-- validation errors, sits in a base64 JSON `universal_login_context` in the page.
--
-- Documents: `GET /api/public/customer/read-customer` lists the cards (the subscription is the
-- non-`FIDEL` one), `GET /api/public/customer/invoice?cardNumber=` lists its invoices and
-- `/pdf/public/invoice/download?invoiceId=` serves each one (URL given by the user, not in the
-- HAR). Not handled: credit notes (`creditmemo`, none on the test account, download URL
-- unknown) and the "attestation annuelle" (endpoint unknown).
--
-- DataDome sets cookies on www.maxactif-tgvinoui.sncf but lets `fyde.http` through.
--
-- Verified 2026-11-24: login with the e-mailed code, the restored session skipping login on
-- the next run, all 21 invoices of the test account downloaded, fake credentials failing with
-- INVALID_CREDENTIALS. The custom prompt showed up in the HAR but not in the verified run, so
-- its plain `state` POST (skipping the Auth0 Forms submission, whose token only comes in a
-- response header `fyde.http` doesn't expose) is unconfirmed.

local M = {}

local BASE = "https://www.maxactif-tgvinoui.sncf"
local API = BASE .. "/api/public"
local AUTH_HOST = "auth.monidentifiant.sncf"
local ACUL_SDK = "@auth0/auth0-acul-react@1.9.0"
local MAX_SCREENS = 12
local MONTHS = {
  "janvier", "février", "mars", "avril", "mai", "juin",
  "juillet", "août", "septembre", "octobre", "novembre", "décembre",
}

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local ask_code = helpers.ask_code
local json_or_nil = helpers.json_or_nil
local base64url_decode = helpers.base64url_decode
local url_encode = helpers.url_encode
local save_pdf = helpers.save_pdf
local submit_form = helpers.submit_form

-- The SPA sends a correlation id (a UUID) with every API call; keep one per installation.
local function correlation_id()
  if not fyde.session.correlation_id then
    local id = ("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"):gsub("[xy]", function(c)
      local v = c == "x" and math.random(0, 15) or math.random(8, 11)
      return string.format("%x", v)
    end)
    fyde.session.correlation_id = id
  end
  return fyde.session.correlation_id
end

local function api_headers(signed_in, extra)
  local headers = {
    ["Accept"] = "application/json",
    ["Referer"] = BASE .. "/sncf-connect",
    ["x-syg-correlation-id"] = correlation_id(),
    ["x-client-app"] = "MAX_ACTIF",
    ["x-client-app-version"] = "2.62.0",
    ["x-distribution-channel"] = "OUI",
  }
  if signed_in then
    headers["x-client-auth"] = "true"
  end
  for name, value in pairs(extra or {}) do
    headers[name] = value
  end
  return headers
end

local function api_get(path, signed_in)
  local resp = fyde.http.get(API .. path, api_headers(signed_in))
  return resp, json_or_nil(resp.body)
end

local function api_post(path, value, signed_in)
  local resp = fyde.http.post_json(API .. path, value, api_headers(signed_in, { ["Origin"] = BASE }))
  return resp, json_or_nil(resp.body)
end

-- The signed-in customer (cards, identity), or nil when the session isn't signed in.
local function read_customer()
  local resp, customer = api_get("/customer/read-customer?productTypes=FIDEL,NF", true)
  if resp.status == 200 and type(customer) == "table" and type(customer.cards) == "table" then
    return customer
  end
  fyde.log.debug(string.format("read-customer: status %d", resp.status))
  return nil
end

-- ---------------------------------------------------------------------------------------------
-- Auth0 Universal Login
-- ---------------------------------------------------------------------------------------------

local function path_of(url)
  return (url:match("^https?://[^/]+([^?#]*)") or "")
end

local function host_of(url)
  return (url:match("^https?://([^/:?#]+)") or "")
end

local function query_param(url, name)
  local value = url:match("[?&]" .. name .. "=([^&#]*)")
  if value then
    value = value:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  end
  return value
end

-- The screen's `universal_login_context` (Auth0 ACUL), decoded, or nil.
local function login_context(page)
  local encoded = (page.body or ""):match('universal_login_context%s*=.-atob%("([^"]+)"%)')
  if not encoded then
    return nil
  end
  return json_or_nil(base64url_decode(encoded))
end

-- The validation errors the screen reports (`transaction.errors`), as "code: message" strings.
local function screen_errors(page)
  local ctx = login_context(page)
  local errors = {}
  local list = ctx and ctx.transaction and ctx.transaction.errors
  for _, err in ipairs(type(list) == "table" and list or {}) do
    errors[#errors + 1] = tostring(err.code or "?") .. ": " .. tostring(err.message or "")
  end
  return errors
end

local function state_of(page)
  local state = query_param(page.url, "state")
  if not state then
    error("no Auth0 state on " .. page.url)
  end
  return state
end

local function post_screen(page, fields)
  fields.state = state_of(page)
  return fyde.http.post_form(page.url, fields, { ["Origin"] = "https://" .. AUTH_HOST, ["Referer"] = page.url })
end

local BROWSER_CAPABILITIES = {
  ["js-available"] = "true",
  ["is-brave"] = "false",
  ["webauthn-available"] = "false",
  ["webauthn-platform-available"] = "false",
}

local function credentials_fields(params, with_password)
  local fields = {
    username = params.username,
    captcha = "",
    ["allow-passkeys"] = "false",
    ["acul-sdk"] = ACUL_SDK,
  }
  for name, value in pairs(BROWSER_CAPABILITIES) do
    fields[name] = value
  end
  if with_password then
    fields.password = params.password
  end
  return fields
end

-- Walks Auth0's screens from `page` until it redirects back to the site's login callback;
-- returns the authorization code.
local function walk_screens(page, params)
  local seen = {}
  for _ = 1, MAX_SCREENS do
    local host, path = host_of(page.url), path_of(page.url)
    if host ~= AUTH_HOST then
      local code = query_param(page.url, "code")
      if path:find("/auth/login/callback", 1, true) and code then
        return code
      end
      error(string.format("unexpected page after Auth0 (status %d): %s", page.status, page.url))
    end

    local errors = screen_errors(page)
    if #errors > 0 then
      fyde.log.warn(path .. " reports: " .. table.concat(errors, "; "))
    end
    local again = seen[path]
    seen[path] = true
    fyde.log.debug(string.format("Auth0 screen %s (status %d)", path, page.status))

    if path == "/u/login/identifier" then
      if again then
        fail(INVALID_CREDENTIALS, "e-mail rejected: " .. table.concat(errors, "; "))
      end
      fyde.log.info("LOGIN_PAGE_FOUND")
      page = post_screen(page, credentials_fields(params, false))
    elseif path == "/u/login/password" then
      if again then
        fail(INVALID_CREDENTIALS, "password rejected: " .. table.concat(errors, "; "))
      end
      page = post_screen(page, credentials_fields(params, true))
    elseif path:find("^/u/custom%-prompt/") then
      if again then
        error("Auth0 custom prompt " .. path .. " didn't let the login through")
      end
      page = post_screen(page, {})
    elseif path == "/u/mfa-detect-browser-capabilities" then
      if again then
        error("Auth0 browser capabilities step looped")
      end
      local fields = { action = "default" }
      for name, value in pairs(BROWSER_CAPABILITIES) do
        fields[name] = value
      end
      page = submit_form(page, "form", fields, { ["Origin"] = "https://" .. AUTH_HOST, ["Referer"] = page.url })
    elseif path:find("^/u/mfa%-[%w%-]*challenge$") then
      if again then
        fail(MFA_FAILED, "code rejected: " .. table.concat(errors, "; "))
      end
      fyde.progress.step("waiting_for_verification_code")
      local code = ask_code("Code de vérification reçu par e-mail (MonIdentifiant SNCF)")
      page = post_screen(page, { code = code, action = "default", ["acul-sdk"] = ACUL_SDK })
    else
      error(string.format("unhandled Auth0 screen %s (status %d)", path, page.status))
    end
  end
  error("Auth0 login didn't finish within " .. MAX_SCREENS .. " screens")
end

local function login(params)
  fyde.progress.step("logging_in")
  local resp, init = api_get("/auth/init", false)
  if resp.status ~= 200 or type(init) ~= "table" or not init.redirectToConnectUri then
    error(string.format("auth/init failed (status %d)", resp.status))
  end
  local page = fyde.http.get(init.redirectToConnectUri)
  local code = walk_screens(page, params)

  local callback, result = api_post("/auth/callback", { code = code }, false)
  if callback.status ~= 200 or type(result) ~= "table" or not result.success then
    error(string.format("auth/callback failed (status %d)", callback.status))
  end
  local customer = read_customer()
  if not customer then
    error("signed in, but read-customer still answers as signed out")
  end
  return customer
end

-- ---------------------------------------------------------------------------------------------
-- Documents
-- ---------------------------------------------------------------------------------------------

local function month_label(date)
  local year, month = (date or ""):match("^(%d%d%d%d)%-(%d%d)")
  if not year then
    return date or "?"
  end
  return MONTHS[tonumber(month)] .. " " .. year
end

local function list_invoices(customer)
  local invoices = {}
  for _, card in ipairs(customer.cards) do
    if card.productType ~= "FIDEL" and card.cardNumber then
      local resp, body = api_get("/customer/invoice?cardNumber=" .. url_encode(card.cardNumber), true)
      if resp.status == 200 and type(body) == "table" then
        for _, invoice in ipairs(body.invoices or {}) do
          invoices[#invoices + 1] = invoice
        end
        if #(body.creditmemo or {}) > 0 then
          fyde.log.warn(string.format("%d credit note(s) not downloaded (endpoint unknown)", #body.creditmemo))
        end
      else
        fyde.log.warn(string.format("invoices of card %s: status %d", card.cardNumber, resp.status))
      end
    end
  end
  table.sort(invoices, function(a, b)
    return (a.billingDate or "") > (b.billingDate or "")
  end)
  return invoices
end

function M.run(params)
  fyde.progress.step("checking_session")
  local customer = read_customer()
  if customer then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    customer = login(params)
  end

  fyde.progress.step("listing_documents")
  local invoices = list_invoices(customer)
  fyde.log.info(string.format("%d invoice(s) found", #invoices))

  fyde.progress.step("downloading_documents")
  for i, invoice in ipairs(invoices) do
    fyde.progress.update(i - 1, #invoices)
    local url = BASE .. "/pdf/public/invoice/download?invoiceId=" .. url_encode(invoice.id)
    local filename = "maxactif_facture_" .. (invoice.billingDate or invoice.id) .. ".pdf"
    local ok, err = pcall(save_pdf, url, filename, {
      name = "Facture MAX ACTIF " .. month_label(invoice.billingDate),
      issued_on = type(invoice.billingDate) == "string" and helpers.iso_date(invoice.billingDate) or nil,
      attributes = { issuer = helpers.string_value("SNCF Voyageurs") },
    })
    if not ok then
      fyde.log.warn("invoice " .. tostring(invoice.id) .. ": " .. tostring(err))
    end
  end
  fyde.progress.update(#invoices, #invoices)
  fyde.progress.step("done")
end

return M
