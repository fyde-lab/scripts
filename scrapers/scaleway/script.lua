-- Scraper for Scaleway (scaleway.com), the cloud provider: downloads the invoices.
--
-- Login is the console's two-step `account/v3` flow (the v2 `account/v2/login` and
-- `/login/jwt` endpoints now answer 404; Scaleway's audit-trail docs list
-- `POST /account/v3/login-session` and `POST /account/v3/login`):
-- `login-session` takes {password = {email, password, captcha}} and answers the session's `id`
-- (the original implementation solved the console's reCAPTCHA through a paid service - not
-- available here, so the call is made without it and a captcha demand is reported as such);
-- a refusal there = bad credentials, but a 404/405/429/5xx is the API failing, never a
-- verdict on the password. `login` takes {login_session_id, otp} and answers {token, jwt}; a
-- refusal mentioning the OTP/MFA asks for the authenticator code and retries with `otp` (a
-- refusal then = MFA_FAILED). The refusals' exact wording is unverified: only the routes and
-- request/response fields are confirmed (public API definitions, GET probes). "passwordless
-- auth for unknown ip" (magic link) is unsupported. The answer's `token` is the
-- `X-Session-Token`; `iam/v1alpha1/users/<jwt.issuer_id>` gives the organization, whose
-- invoices are listed by `billing/v1/invoices?organization_id=...` (paid ones downloaded with
-- `?format=pdf`; unverified since the v3 switch). The original implementation deleted its
-- session JWT at the end (DELETE `iam/v1alpha1/jwts/<jti>`); fyde.http has no DELETE, so the
-- JWT is kept in fyde.session instead and reused by the next run while the users endpoint
-- still accepts it.
--
-- Ported from woob's scaleway module (2026-12-15, all unconfirmed by a run):
-- - an optional API secret key (`secretKey`, a console "API key"): when set, it is sent as
--   `X-Auth-Token` and the console login above (and its reCAPTCHA) is skipped entirely; a
--   401/403 from the billing API = INVALID_CREDENTIALS (also a key without billing rights).
-- - invoices are listed by `billing/v2beta1/invoices` (every page, `page`/`page_size` +
--   `total_count`; woob reads only page 1), skipping only `draft`/`outdated` ones as woob does,
--   and downloaded from `billing/v2beta1/invoices/<id>/download`, a JSON whose `content` is the
--   base64 PDF. The session path falls back to the `billing/v1` listing above when v2beta1
--   doesn't answer 200.
-- Unverified (see README.md).

local M = {}

local API = "https://api.scaleway.com"
local PAGE_SIZE = 50
local MAX_PAGES = 50

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local trim = helpers.trim
local contains = helpers.contains
local contains_any = helpers.contains_any
local ask_code = helpers.ask_code
local json_or_nil = helpers.json_or_nil
local url_encode = helpers.url_encode
local base64_decode = helpers.base64url_decode
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved
local save_pdf = helpers.save_pdf

-- A status that says the API itself failed (gone, wrong method, throttled, down), never
-- that the credentials are wrong.
local function check_api(resp, what)
  local status = resp.status
  if status >= 500 or status == 404 or status == 405 or status == 429 then
    error("Scaleway " .. what .. " answered HTTP " .. status)
  end
end

local function login(params)
  fyde.progress.step("logging_in")
  local resp = fyde.http.post_json(API .. "/account/v3/login-session", {
    password = { email = params.username, password = params.password },
  })
  check_api(resp, "login session")
  fyde.log.info("LOGIN_PAGE_FOUND")
  local data = json_or_nil(resp.body) or {}
  if resp.status >= 400 then
    if contains(resp.body, "captcha") then
      error("Scaleway asks for a captcha, which this scraper can't solve")
    elseif contains(resp.body, "passwordless auth for unknown ip") then
      error("Scaleway asks for a magic-link login from this IP (not supported)")
    end
    fail(INVALID_CREDENTIALS, data.message)
  end
  if not data.id then
    error("Scaleway login session answered no id")
  end
  local body = { login_session_id = data.id }
  resp = fyde.http.post_json(API .. "/account/v3/login", body)
  check_api(resp, "login")
  data = json_or_nil(resp.body) or {}
  if resp.status >= 400 and contains_any(resp.body, { "otp", "mfa", "2fa" }) then
    body.otp = ask_code("Code de double authentification Scaleway")
    resp = fyde.http.post_json(API .. "/account/v3/login", body)
    check_api(resp, "login")
    data = json_or_nil(resp.body) or {}
    if resp.status >= 400 or not data.token then
      fail(MFA_FAILED, data.message)
    end
  elseif resp.status >= 400 then
    error("Scaleway login answered HTTP " .. resp.status .. ": " .. tostring(data.message))
  end
  if not data.token then
    error("Scaleway login answered no token")
  end
  return data
end

-- The console session: the JWT a previous run kept if `iam/v1alpha1/users` still accepts it,
-- else a fresh login. Returns the request headers and the user's organization id.
local function session_headers(params)
  if trim(params.username) == "" or trim(params.password) == "" then
    fail(INVALID_CREDENTIALS, "missing username/password (or API secret key)")
  end
  local function me(token, issuer)
    local resp = fyde.http.get(API .. "/iam/v1alpha1/users/" .. tostring(issuer), { ["X-Session-Token"] = token })
    return resp.status == 200 and json_or_nil(resp.body) or nil
  end
  local token, issuer = fyde.session.scaleway_token, fyde.session.scaleway_issuer
  local user = token and me(token, issuer)
  if user then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    local session = login(params)
    token, issuer = session.token, session.jwt and session.jwt.issuer_id
    fyde.session.scaleway_token, fyde.session.scaleway_issuer = token, issuer
    user = me(token, issuer) or {}
  end
  return { ["X-Session-Token"] = token }, user.organization_id
end

-- woob's `billing/v2beta1/invoices` listing, every page (woob reads only the first): nil and the
-- response when the first page isn't a 200.
local function list_v2(headers, organization_id)
  local invoices, page = {}, 1
  while true do
    local url = API .. "/billing/v2beta1/invoices?page=" .. page .. "&page_size=" .. PAGE_SIZE
    if organization_id then
      url = url .. "&organization_id=" .. url_encode(organization_id)
    end
    local resp = fyde.http.get(url, headers)
    if resp.status ~= 200 then
      if page == 1 then
        return nil, resp
      end
      fyde.log.warn("Scaleway invoices page " .. page .. " answered HTTP " .. resp.status)
      break
    end
    local data = json_or_nil(resp.body) or {}
    local batch = data.invoices or {}
    for _, invoice in ipairs(batch) do
      invoices[#invoices + 1] = invoice
    end
    if #batch == 0 or #invoices >= (tonumber(data.total_count) or 0) or page >= MAX_PAGES then
      break
    end
    page = page + 1
  end
  return invoices
end

-- A v2beta1 Money ({currency_code, units, nanos}) as "12.34EUR", for the file name.
local function money(m)
  if type(m) ~= "table" then
    return tostring(m)
  end
  return string.format("%.2f%s", (tonumber(m.units) or 0) + (tonumber(m.nanos) or 0) / 1e9, m.currency_code or "")
end

-- woob's download: `invoices/<id>/download` answers JSON whose `content` is the base64 PDF.
local function save_v2(invoice, headers)
  local url = API .. "/billing/v2beta1/invoices/" .. tostring(invoice.id) .. "/download"
  if already_saved(url) then
    fyde.log.debug("skipping Scaleway invoice " .. tostring(invoice.id) .. ": already saved by a previous run")
    return
  end
  local resp = fyde.http.get(url, headers)
  local file = resp.status == 200 and json_or_nil(resp.body) or nil
  local pdf = file and type(file.content) == "string" and base64_decode(file.content) or ""
  if pdf:sub(1, 4) ~= "%PDF" then
    fyde.log.warn("skipping Scaleway invoice " .. tostring(invoice.id) .. " (status " .. resp.status .. ", no PDF content)")
    return
  end
  local date = tostring(invoice.issued_date or invoice.start_date):sub(1, 10)
  local period = invoice.billing_period or tostring(invoice.start_date):sub(1, 7)
  local name = "Facture Scaleway " .. period .. (invoice.number and (" (n° " .. tostring(invoice.number) .. ")") or "")
  fyde.save_document(date .. "_" .. money(invoice.total_taxed) .. "_" .. tostring(invoice.id) .. ".pdf", pdf, {
    name = name,
    attributes = { issuer = helpers.string_value("Scaleway") },
  })
  mark_saved(url)
end

-- The previous `billing/v1` listing and `?format=pdf` download, kept as the session path's
-- fallback when v2beta1 refuses it.
local function save_v1_invoices(headers, organization_id)
  local list = json_or_nil(fyde.http.get(API .. "/billing/v1/invoices?organization_id=" .. tostring(organization_id), headers).body) or {}
  for _, invoice in ipairs(list.invoices or {}) do
    if invoice.state == "paid" then
      local date = tostring(invoice.start_date):sub(1, 10)
      save_pdf(API .. "/billing/v1/invoices/" .. tostring(invoice.organization_id) .. "/" .. tostring(invoice.start_date) .. "/" .. tostring(invoice.id) .. "?format=pdf",
        date .. "_" .. tostring(invoice.total_taxed) .. "_" .. tostring(invoice.currency) .. ".pdf", {
          name = "Facture Scaleway " .. date,
          attributes = {
            issuer = helpers.string_value("Scaleway"),
            -- An invoice covers its billing period, from `start_date`.
            period_start = helpers.date_value(date),
          },
        }, headers)
    end
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local secret_key = trim(params.secretKey)
  local headers, organization_id
  if secret_key ~= "" then
    -- An API key has no session nor login: valid key = already logged in (checked below).
    headers = { ["X-Auth-Token"] = secret_key }
  else
    headers, organization_id = session_headers(params)
  end

  fyde.progress.step("listing_documents")
  local invoices, resp = list_v2(headers, organization_id)
  if secret_key ~= "" then
    if not invoices then
      check_api(resp, "billing API")
      fyde.log.info("LOGIN_PAGE_FOUND")
      if resp.status == 401 or resp.status == 403 then
        fail(INVALID_CREDENTIALS, "API key refused (HTTP " .. resp.status .. "): " .. tostring((json_or_nil(resp.body) or {}).message))
      end
      error("Scaleway billing API answered HTTP " .. resp.status)
    end
    fyde.log.info("LOGIN_PAGE_FOUND")
    fyde.log.info("ALREADY_LOGGED_IN")
  end

  fyde.progress.step("downloading_documents")
  if invoices then
    for _, invoice in ipairs(invoices) do
      -- woob skips only draft and outdated invoices.
      if invoice.state ~= "draft" and invoice.state ~= "outdated" then
        save_v2(invoice, headers)
      end
    end
  else
    fyde.log.warn("Scaleway billing v2beta1 answered HTTP " .. resp.status .. ", falling back to billing/v1")
    save_v1_invoices(headers, organization_id)
  end
  fyde.progress.step("done")
end

return M
