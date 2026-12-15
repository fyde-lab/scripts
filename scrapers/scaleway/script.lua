-- Scraper for Scaleway (scaleway.com), the cloud provider: downloads the paid invoices.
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
-- still accepts it. Unverified (see README.md).

local M = {}

local API = "https://api.scaleway.com"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains = helpers.contains
local contains_any = helpers.contains_any
local ask_code = helpers.ask_code
local json_or_nil = helpers.json_or_nil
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

function M.run(params)
  fyde.progress.step("checking_session")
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
  local headers = { ["X-Session-Token"] = token }
  fyde.progress.step("downloading_documents")
  local list = json_or_nil(fyde.http.get(API .. "/billing/v1/invoices?organization_id=" .. tostring(user.organization_id), headers).body) or {}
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
  fyde.progress.step("done")
end

return M
