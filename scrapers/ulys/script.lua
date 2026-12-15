-- Ulys (VINCI Autoroutes) — https://account.ulys.com
--
-- Scrapes the monthly invoices of every contract (télépéage) on the account.
--
-- The espace client is an Angular SPA behind an OpenID Connect provider (IdentityServer on
-- connect.ulys.com, authorization code + PKCE, client `BCU.EspaceClient`). This script plays
-- that flow itself over `fyde.http`, so no SPA is involved:
--   1. GET /connect/authorize. A live connect.ulys.com session cookie answers straight away with
--      a redirect to account.ulys.com/oidc-callback?code=...; otherwise it lands on
--      /Account/Login.
--   2. The login form is protected by Friendly Captcha (a proof-of-work widget solved by the
--      page's JS, sitekey on `.frc-captcha`). Only that step uses `fyde.browser`: it opens the
--      login page, focuses the form to start the widget, and reads the solution back from the
--      hidden `frc-captcha-response` input. The form itself (with its antiforgery token) is
--      posted by `fyde.http`, in its own cookie jar.
--   3. POST /connect/token trades the code for an access token (Bearer, for
--      api-account.ulys.com) and a refresh token (scope offline_access), kept in fyde.session:
--      the next run refreshes it instead of logging in again.
-- The client secret is the one account.ulys.com's public JS ships. The PKCE pair is fixed: the
-- code is read from the redirect inside this run, never handed to a browser.
--
-- Documents: /api/account/getall (accounts) -> /api/contracts/getulyscontracts (contracts) ->
-- /api/invoices/<contract>/240/<page> (invoices) -> /api/invoices/<holder>/doc/<docPdfId>, which
-- answers the PDF as a base64 JSON string.
--
-- Confirmed (2026-11-24, one account with a single télépéage contract): the captcha + login,
-- a rejected password (INVALID_CREDENTIALS), the refresh-token and session-cookie re-logins,
-- and the 11 monthly invoices. Not confirmed: several accounts/contracts, more than one invoice
-- page (`maxPage`), non-télépéage contracts (charging, fuel), sub-invoices and Ixos documents
-- (logged, not fetched). The contract documents (CGV, contrat, mandat) are not fetched.
--
-- Broken (2026-12-04, a desktop run): the captcha stayed ".UNACTIVATED" for 90s after the
-- label click, which came before the widget's response input existed. Now waits for the widget
-- to initialise before focusing the form (FIX_CHECK 1).

local M = {}

local helpers = fyde.helpers
local fail = helpers.fail
local url_encode = helpers.url_encode

local CONNECT = "https://connect.ulys.com"
local ACCOUNT = "https://account.ulys.com"
local API = "https://api-account.ulys.com/api"

local CLIENT_ID = "BCU.EspaceClient"
local CLIENT_SECRET = "kkydPbvdTrev24T1"
local REDIRECT_URI = ACCOUNT .. "/oidc-callback"
local SCOPE = table.concat({
  "offline_access",
  "openid",
  "email",
  "api.ulys.identity.r",
  "api.ulys.profile.r",
  "api.ulys.contracts.r",
  "api.ulys.invoices.r",
}, " ")
local CODE_VERIFIER = "72zC5LJxzhVp3xmhEDNIQ41wreML5aXMn2p5cUSqCZzKKh2tRwx3IS6MrGNtOt7d"
local CODE_CHALLENGE = "m5lw0qMX92ZKOekkVAH3Ecd3s1RhijshQbmTFYbIiRw"

-- ---------------------------------------------------------------------------------------------
-- OpenID Connect
-- ---------------------------------------------------------------------------------------------

local function random_string(n)
  local chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  local out = {}
  for i = 1, n do
    local k = math.random(#chars)
    out[i] = chars:sub(k, k)
  end
  return table.concat(out)
end

local function authorize_url()
  return CONNECT
    .. "/connect/authorize?client_id="
    .. url_encode(CLIENT_ID)
    .. "&redirect_uri="
    .. url_encode(REDIRECT_URI)
    .. "&response_type=code&scope="
    .. url_encode(SCOPE)
    .. "&state="
    .. random_string(10)
    .. "&code_challenge="
    .. CODE_CHALLENGE
    .. "&code_challenge_method=S256"
end

-- The authorization code, once a redirect chain has landed on the SPA's callback.
local function code_from(url)
  if (url or ""):sub(1, #REDIRECT_URI) ~= REDIRECT_URI then
    return nil
  end
  return url:match("[?&]code=([^&#]+)")
end

local function token_request(form)
  form.client_id = CLIENT_ID
  form.client_secret = CLIENT_SECRET
  local resp = fyde.http.post_form(CONNECT .. "/connect/token", form, {
    ["Accept"] = "application/json",
    ["Origin"] = ACCOUNT,
    ["Referer"] = ACCOUNT .. "/",
  })
  local body = helpers.json_or_nil(resp.body)
  if resp.status ~= 200 or not body or not body.access_token then
    fyde.log.warn(string.format("token request (%s) failed with status %d", form.grant_type, resp.status))
    return nil
  end
  if body.refresh_token then
    fyde.session.refresh_token = body.refresh_token
  end
  return body.access_token
end

local function exchange_code(code)
  return token_request({
    grant_type = "authorization_code",
    code = code,
    redirect_uri = REDIRECT_URI,
    code_verifier = CODE_VERIFIER,
  })
end

local function refresh()
  local token = fyde.session.refresh_token
  if not token then
    return nil
  end
  fyde.session.refresh_token = nil
  return token_request({ grant_type = "refresh_token", refresh_token = token })
end

-- ---------------------------------------------------------------------------------------------
-- Login
-- ---------------------------------------------------------------------------------------------

local CAPTCHA_INPUT = 'input[name="frc-captcha-response"]'

local function captcha_value(html)
  local input = fyde.html.select(html, CAPTCHA_INPUT)[1]
  return input and input.attrs.value or ""
end

-- FIX_CHECK 1: what the widget, its scripts and the focused label look like.
local function log_captcha_widget(when)
  local html = helpers.page_html()
  local widget = fyde.html.select(html, ".frc-captcha")[1]
  fyde.log.info("FIX_CHECK 1: " .. when .. ": captcha value = " .. tostring(captcha_value(html)))
  fyde.log.info("FIX_CHECK 1: " .. when .. ": .frc-captcha = " .. (widget and widget.html or "(none)"):sub(1, 2000))
  for _, script in ipairs(fyde.html.select(html, "script[src]")) do
    local src = script.attrs.src or ""
    if src:lower():find("friendly") or src:find("frc") then
      fyde.log.info("FIX_CHECK 1: " .. when .. ": captcha script = " .. src:sub(1, 300))
    end
  end
  local label = fyde.html.select(html, "label#mailLabel")[1]
  fyde.log.info("FIX_CHECK 1: " .. when .. ": label#mailLabel = " .. (label and label.html or "(none)"):sub(1, 500))
end

-- Solves the login page's Friendly Captcha in the webview and returns its solution. The widget
-- starts on the form's first `focusin`; until it's done, the hidden input holds a placeholder
-- starting with "." (".UNACTIVATED", ".FETCHING", ...). `fyde.browser:click` is a DOM
-- `.click()`, which focuses nothing, except on a <label>: WebKit then focuses its control.
local function solve_captcha(login_url, username)
  fyde.browser:open(login_url)
  helpers.wait_state({ { "form", selector = "#username" } }, 30000)
  -- The widget only listens for the form's `focusin` once its script has run and added the
  -- response input (".UNACTIVATED"): focusing the form before that starts nothing.
  local init_state = helpers.wait_state({ { "widget", selector = CAPTCHA_INPUT } }, 30000)
  fyde.log.info("FIX_CHECK 1: widget input before the click = " .. tostring(init_state))
  log_captcha_widget("before click")
  fyde.browser:fill("#username", username)
  fyde.browser:click("label#mailLabel")
  helpers.sleep(3000)
  fyde.log.info("FIX_CHECK 1: captcha value 3s after the click = " .. tostring(captcha_value(helpers.page_html())))
  local waited = 0
  repeat
    local value = captcha_value(helpers.page_html())
    if value ~= "" and value:sub(1, 1) ~= "." then
      fyde.log.info("FIX_CHECK 1: captcha solved " .. tostring(waited) .. "ms after the 3s post-click wait")
      return value
    end
    if waited % 10000 == 0 then
      fyde.log.debug("captcha not solved yet: " .. (value ~= "" and value or "(no value)"))
    end
    helpers.sleep(1000)
    waited = waited + 1000
  until waited >= 90000
  log_captcha_widget("after 90s")
  error("the login page's Friendly Captcha was not solved within 90s")
end

-- The login page's error banners. `#fido-getcreds-error` (a passkey error) is always in the
-- page, hidden; a rejected username/password adds `#username-or-password-haserror`.
local function login_errors(page)
  local messages = {}
  for _, el in ipairs(fyde.html.select(page.body or "", ".login-error")) do
    local text = helpers.trim(el.text)
    if text ~= "" and el.attrs.id ~= "fido-getcreds-error" then
      messages[#messages + 1] = text
    end
  end
  return table.concat(messages, " | ")
end

local function login(params, page)
  if not helpers.has(page, "form#fullLogin") then
    error("unexpected page instead of the login form: " .. tostring(page.url))
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  fyde.progress.step("logging_in")

  local action, fields = helpers.read_form(page, "form#fullLogin")
  local captcha = solve_captcha(page.url, params.username)

  fyde.session.fingerprint = fyde.session.fingerprint or tostring(math.random(10000000, 99999999))
  fields.username = params.username
  fields.password = params.password
  fields.deviceFingerprint = fyde.session.fingerprint
  fields.deviceDescription = ""
  fields.deviceOs = "Linux"
  fields.deviceOsVersion = "x86_64"
  fields.deviceBrowser = "Chrome"
  fields.deviceIsMobile = "false"
  fields.fidoAssertionData = ""
  fields.fidoCorrelationId = ""
  fields.rememberLogin = "true"
  fields["frc-captcha-response"] = captcha

  local resp = fyde.http.post_form(action, fields, { ["Origin"] = CONNECT, ["Referer"] = page.url })
  local code = code_from(resp.url)
  if code then
    local token = exchange_code(code)
    if token then
      return token
    end
    error("the login succeeded but the token exchange failed")
  end

  local message = login_errors(resp)
  if helpers.has(resp, "#username-or-password-haserror") then
    fail(helpers.INVALID_CREDENTIALS, message)
  end
  error(string.format("login failed (status %d, %s): %s", resp.status, tostring(resp.url), message))
end

-- ---------------------------------------------------------------------------------------------
-- Documents
-- ---------------------------------------------------------------------------------------------

local MONTHS = {
  "janvier",
  "février",
  "mars",
  "avril",
  "mai",
  "juin",
  "juillet",
  "août",
  "septembre",
  "octobre",
  "novembre",
  "décembre",
}

-- JSON numbers may decode as floats; ids go into URLs and headers as plain integers.
local function id(value)
  if type(value) == "number" then
    return string.format("%d", math.tointeger(value) or math.floor(value))
  end
  return tostring(value)
end

local function api_headers(token, account_id)
  local headers = {
    ["Accept"] = "application/json",
    ["Authorization"] = "Bearer " .. token,
    ["Origin"] = ACCOUNT,
    ["Referer"] = ACCOUNT .. "/",
    ["x-calling-product"] = "EspaceClient",
    ["x-api-version"] = "1",
  }
  if account_id then
    headers["x-account-id"] = account_id
  end
  return headers
end

local function api_get(token, account_id, path)
  local resp = fyde.http.get(API .. path, api_headers(token, account_id))
  local body = helpers.json_or_nil(resp.body)
  if resp.status ~= 200 or body == nil then
    error(string.format("GET %s answered %d", path, resp.status))
  end
  return body
end

-- "Facture Ulys octobre 2026" (the invoice date is the last day of the billed month).
local function invoice_title(invoice, contract_name, several_contracts)
  local year, month = (invoice.invoiceDate or ""):match("^(%d%d%d%d)-(%d%d)")
  local title = "Facture Ulys"
  if several_contracts and contract_name then
    title = title .. " " .. contract_name
  end
  if year then
    title = title .. " " .. MONTHS[tonumber(month)] .. " " .. year
  else
    title = title .. " " .. tostring(invoice.id)
  end
  return title
end

-- Every invoice of one contract, over the API's pages.
local function list_invoices(token, account_id, contract_id)
  local invoices = {}
  local page, max_page = 0, 1
  while page < max_page and page < 50 do
    local body = api_get(token, account_id, "/invoices/" .. contract_id .. "/240/" .. page)
    for _, invoice in ipairs(body.invoices or {}) do
      invoices[#invoices + 1] = invoice
    end
    max_page = tonumber(body.maxPage) or 0
    page = page + 1
  end
  return invoices
end

local function save_invoice(token, account_id, invoice, title)
  local ref = invoice.customerReference or {}
  local holder = (ref.countryCodeIso or "") .. (ref.societyCodeManager or "") .. (ref.holderNumber or "")
  if holder == "" or not invoice.docPdfId then
    fyde.log.warn("invoice " .. tostring(invoice.id) .. " has no PDF reference")
    return false
  end
  local path = "/invoices/" .. holder .. "/doc/" .. id(invoice.docPdfId)
  local url = API .. path
  if helpers.already_saved(url) then
    fyde.log.debug("skipping invoice " .. tostring(invoice.id) .. ": already saved by a previous run")
    return true
  end
  local ok, body = pcall(api_get, token, account_id, path)
  if not ok or type(body) ~= "string" then
    fyde.log.warn("could not download invoice " .. tostring(invoice.id) .. ": " .. tostring(ok and "not a string" or body))
    return false
  end
  local pdf = helpers.base64url_decode(body)
  if pdf:sub(1, 4) ~= "%PDF" then
    fyde.log.warn("invoice " .. tostring(invoice.id) .. " is not a PDF")
    return false
  end
  local date = (invoice.invoiceDate or ""):match("^(%d%d%d%d%-%d%d%-%d%d)") or "undated"
  -- The invoice date is the last day of the billed month (see `invoice_title`).
  local period_start, period_end = helpers.month_period(date:match("^(%d%d%d%d)%-(%d%d)"))
  fyde.save_document(helpers.sanitize("Ulys_" .. date .. "_" .. tostring(invoice.id) .. ".pdf"), pdf, {
    name = title,
    issued_on = helpers.iso_date(invoice.invoiceDate),
    attributes = {
      issuer = helpers.string_value("VINCI Autoroutes"),
      -- The holder's customer number, which every invoice of the contract carries.
      contract_reference = helpers.string_value(holder),
      period_start = period_start,
      period_end = period_end,
    },
  })
  helpers.mark_saved(url)
  return true
end

local function fetch_documents(token)
  fyde.progress.step("listing_documents")
  local jobs = {}
  for _, account in ipairs(api_get(token, nil, "/account/getall")) do
    local account_id = id(account.idUlys)
    local contracts = api_get(token, account_id, "/contracts/getulyscontracts")
    for _, contract in ipairs(contracts) do
      local ok, invoices = pcall(list_invoices, token, account_id, id(contract.uniqueId))
      if ok then
        fyde.log.info(string.format("contract %s (%s): %d invoices", tostring(contract.name), tostring(contract.type), #invoices))
        for _, invoice in ipairs(invoices) do
          if #(invoice.subInvoices or {}) > 0 or #(invoice.availableIxosDocs or {}) > 0 then
            fyde.log.info("invoice " .. tostring(invoice.id) .. " has sub-invoices/Ixos documents, not fetched")
          end
          jobs[#jobs + 1] = {
            account_id = account_id,
            invoice = invoice,
            title = invoice_title(invoice, contract.name, #contracts > 1),
          }
        end
      else
        fyde.log.warn("could not list the invoices of contract " .. tostring(contract.name) .. ": " .. tostring(invoices))
      end
    end
  end

  fyde.progress.step("downloading_documents")
  for i, job in ipairs(jobs) do
    fyde.progress.update(i - 1, #jobs)
    save_invoice(token, job.account_id, job.invoice, job.title)
  end
  fyde.progress.update(#jobs, #jobs)
end

-- ---------------------------------------------------------------------------------------------
-- Entry point
-- ---------------------------------------------------------------------------------------------

function M.run(params)
  fyde.progress.step("checking_session")

  local token = refresh()
  local page
  if not token then
    page = fyde.http.get(authorize_url())
    local code = code_from(page.url)
    if code then
      token = exchange_code(code)
    end
  end

  if token then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    token = login(params, page)
  end
  fyde.log.info("logged in")

  fetch_documents(token)
  fyde.progress.step("done")
end

return M
