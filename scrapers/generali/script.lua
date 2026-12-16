-- Scraper for Generali's customer area (monespace.generali.fr): downloads the health
-- reimbursement statements ("décomptes") of every health contract.
--
-- The old Drupal espace-client (generali.fr/espace-client/*, virtual digit keypad) is gone: it
-- now 302s to monespace.generali.fr, an Angular SPA. Everything below comes from that SPA's
-- public bundles and runtime config (assets/environments/environment.json) and from the IdP's
-- public pages, read on 2026-12-03:
--
-- Login is OpenID Connect authorization code + PKCE against an Ilex Sign&go IdP
-- (www.ssoic.generali.fr, realm SSOIC_OIDC_EMPREINTE), public client 8B8C7A9CFD24EF04 (the
-- "GLI" distributor), redirect_uri https://www.monespace.generali.fr/connexion. This script
-- plays that flow over `fyde.http`, no SPA involved:
--   1. GET /IdPOAuth2/authorize/... -> /user/auth/chooseschema ("Multifactor authentication
--      with OTP SMS"), a "Please wait" page whose JS posts _csrf + sng-remember-me-fingerprint
--      to /user/auth/dologin?tabId=<n>;
--   2. that answers a second "Please wait" page posting a browser fingerprint (navigator /
--      screen fields + ENV_COMPONENT_ID, a base64 SHA-256 of them; a fixed one is sent here);
--   3. then the login form, `form#theform` with AUTHENTICATION.LOGIN / AUTHENTICATION.PASSWORD
--      and the validateButton submit (plain text password, no keypad any more);
--   4. then an SMS one-time code (`otp_value`, same form/button), asked with fyde.input.ask;
--   5. the IdP redirects to /connexion?code=...; POST /IdPOAuth2/token/... trades it (with
--      client_id + code_verifier, no secret) for an id_token and a refresh_token (scope
--      offline_access), kept in fyde.session so the next run refreshes instead of logging in.
-- The SPA authenticates its API calls with the *id_token* as Bearer (`getToken()` returns
-- `getIdToken()`); Apigee calls also carry the distributor's public `apikey`.
--
-- Documents: GET apigee /gemclient/api/private/clients/v1/contrats (a JSON array; health
-- contracts have categorieFamille.familleProduit "sante", or "sante-salarie" when not
-- delegated), then for each contract `numero` (URL-encoded twice, like the SPA)
-- gapi /gapi-eci-ws/api/user/contrats/sante/<n>/v1/reglements?demande={"typeDestinataire",
-- "dateDebutPeriode","dateFinPeriode"} (ddMMyyyy; ASSURE over 2 years, TIERS in four 6-month
-- windows, as the SPA does) -> { reglements = [{ identifiant, dateCreation, ... }] }, each
-- statement PDF at .../sante/<n>/reglements/v1/<identifiant>/binaires.
--
-- Confirmed with fake credentials only: the IdP flow up to the login form (LOGIN_PAGE_FOUND)
-- and the rejection of a wrong password. NOT confirmed (no real account): the OTP step, the
-- token exchange, the refresh, the contracts/reimbursements JSON shapes and the PDF download.

local M = {}

local helpers = fyde.helpers
local fail = helpers.fail
local has = helpers.has
local trim = helpers.trim
local url_encode = helpers.url_encode
local json_or_nil = helpers.json_or_nil

local SPA = "https://www.monespace.generali.fr"
local IDP = "https://www.ssoic.generali.fr"
local AUTHORIZE_URL = IDP .. "/IdPOAuth2/authorize/SSOIC_OIDC_EMPREINTE"
local TOKEN_URL = IDP .. "/IdPOAuth2/token/SSOIC_OIDC_EMPREINTE"
local DOLOGIN_URL = IDP .. "/user/auth/dologin?tabId="
local APIGEE = "https://generalifrprod-prod.apigee.net"
local APIGEE_KEY = "oOA98lFzW8DQrDI3KkTRRj2ecaz1AYCA"
local GAPI = "https://gapi.generali.fr/gapi-eci-ws/api/user/contrats/sante/"

local CLIENT_ID = "8B8C7A9CFD24EF04"
local REDIRECT_URI = SPA .. "/connexion"
local SCOPE = "openid profile email idRCE login passwordExpirationTime distrib offline_access"
local CODE_VERIFIER = "Q80TOAVOpzCc9KRDlwWHzF1YxaDaPvJKy-iWuZgYVgaAviPh4dfVV5Qti3suJt_f"
local CODE_CHALLENGE = "Fmwnvf_QeOiV724trxcTawb3lqQ-EfSCMdSjTbjs_Js"

-- What the IdP's fingerprint page would post from a desktop Chrome; ENV_COMPONENT_ID is the
-- base64 SHA-256 of these values joined by "+", as its JS computes it.
local USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"
local FINGERPRINT = {
  ENV_COMPONENT_ID = "WisBWsodtsZUcmcesAC0IWD25w+h3+akkJYAUGkDJUQ=",
  ENV_COMPONENT_NAME = "WEB",
  BROWSER_NAME = "",
  BROWSER_CODENAME = "Mozilla",
  BROWSER_VERSION = "",
  COOKIES_ENABLED = "true",
  BROWSER_LANGUAGE = "fr-FR",
  USER_LANGUAGE = "",
  SYSTEM_LANGUAGE = "",
  BROWSER_ONLINE = "true",
  PLATFORM = "Linux x86_64",
  USERAGENT = USER_AGENT,
  BROWSER_PLUGINS = "",
  BROWSER_CPUCLASS = "",
  BROWSER_MINORVERSION = "",
  SCREEN_HEIGHT = "1080",
  SCREEN_WIDTH = "1920",
  SCREEN_COLORDEPTH = "24",
}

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
  return AUTHORIZE_URL
    .. "?response_type=code&client_id="
    .. CLIENT_ID
    .. "&state="
    .. random_string(16)
    .. "&redirect_uri="
    .. url_encode(REDIRECT_URI)
    .. "&scope="
    .. url_encode(SCOPE)
    .. "&code_challenge="
    .. CODE_CHALLENGE
    .. "&code_challenge_method=S256&nonce="
    .. random_string(16)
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
  local resp = fyde.http.post_form(TOKEN_URL, form, {
    ["Accept"] = "application/json",
    ["Origin"] = SPA,
    ["Referer"] = SPA .. "/",
  })
  local body = json_or_nil(resp.body)
  if resp.status ~= 200 or type(body) ~= "table" or not body.id_token then
    fyde.log.warn(string.format("token request (%s) failed with status %d", form.grant_type, resp.status))
    return nil
  end
  if body.refresh_token then
    fyde.session.refresh_token = body.refresh_token
  end
  return body.id_token
end

local function exchange_code(code)
  local token = token_request({
    grant_type = "authorization_code",
    code = code,
    redirect_uri = REDIRECT_URI,
    code_verifier = CODE_VERIFIER,
  })
  if not token then
    error("the Generali login succeeded but the token exchange failed")
  end
  return token
end

local function refresh()
  local token = fyde.session.refresh_token
  if not token then
    return nil
  end
  fyde.session.refresh_token = nil
  return token_request({ grant_type = "refresh_token", refresh_token = token, scope = SCOPE })
end

-- ---------------------------------------------------------------------------------------------
-- Login (Ilex Sign&go pages)
-- ---------------------------------------------------------------------------------------------

local function tab_id(page)
  return (page.body or ""):match("auth/dologin%?tabId=(%d+)")
end

-- The error banners the IdP adds to its pages (the theme's JS reads the same selectors).
local function idp_errors(page)
  local messages = {}
  for _, el in ipairs(fyde.html.select(page.body or "", ".alert-danger, .msgErr, #msgErr, .msgWarn")) do
    local text = trim((el.text or ""):gsub("%s+", " "))
    if text ~= "" then
      messages[#messages + 1] = text
    end
  end
  return table.concat(messages, " | ")
end

-- `form#theform`'s hidden fields plus `values`, submitted through its validateButton (read_form
-- would also post the Cancel submit).
local function submit_theform(page, values)
  local form = fyde.html.select(page.body, "form#theform")[1]
  local fields = { validateButton = "Validate" }
  for _, input in ipairs(fyde.html.select(form.html, "input[type='hidden'][name]")) do
    fields[input.attrs.name] = input.attrs.value or ""
  end
  for name, value in pairs(values) do
    fields[name] = value
  end
  local action = (form.attrs.action or ""):gsub("&amp;", "&")
  if action:sub(1, 1) == "/" then
    action = IDP .. action
  end
  return fyde.http.post_form(action, fields, { ["Origin"] = IDP, ["Referer"] = page.url })
end

-- Plays the IdP's JS-only "Please wait" steps until the page is something else (the login
-- form, the OTP form, an error) or the redirect back to the SPA.
local function settle(page)
  for _ = 1, 6 do
    if code_from(page.url) then
      return page
    end
    local body = page.body or ""
    local tab = tab_id(page)
    if tab and body:find("sng-remember-me-fingerprint", 1, true) then
      page = fyde.http.post_form(DOLOGIN_URL .. tab, {
        ["sng-remember-me-fingerprint"] = "",
        _csrf = body:match("value:%s*'([^']+)',%s*name:%s*'_csrf'") or "",
        ["ENVIRONMENT.BASEAUTHURL"] = IDP .. "/user/auth",
      }, { ["Origin"] = IDP, ["Referer"] = page.url })
    elseif tab and body:find("ENV_COMPONENT_NAME", 1, true) then
      local fields = { _csrf = body:match('addField%("_csrf",%s*"([^"]+)"%)') or "" }
      for name, value in pairs(FINGERPRINT) do
        fields[name] = value
      end
      page = fyde.http.post_form(DOLOGIN_URL .. tab, fields, { ["Origin"] = IDP, ["Referer"] = page.url })
    else
      return page
    end
  end
  return page
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = settle(fyde.http.get(authorize_url()))
  local code = code_from(page.url)
  if code then
    -- The IdP's own session cookie is still valid: no form at all.
    fyde.log.info("ALREADY_LOGGED_IN")
    return exchange_code(code)
  end
  if not has(page, "form#theform input[name='AUTHENTICATION.LOGIN']") then
    error(string.format("Generali login form not found on %s (status %d): %s", tostring(page.url), page.status, idp_errors(page)))
  end
  fyde.log.info("LOGIN_PAGE_FOUND")

  page = settle(submit_theform(page, {
    ["AUTHENTICATION.LOGIN"] = trim(params.username),
    ["AUTHENTICATION.PASSWORD"] = params.password,
  }))
  if has(page, "form#theform input[name='AUTHENTICATION.LOGIN']") then
    local message = idp_errors(page)
    if helpers.contains_any(message, { "verrouill", "bloqu", "locked" }) then
      error("Generali account locked: " .. message)
    end
    -- "Nom d'utilisateur ou mot de passe incorrect." (seen 2026-12-03 for a wrong password);
    -- the theme's JS also knows "Identifiant ou mot de passe non reconnu".
    if helpers.contains_any(message, { "incorrect", "non reconnu" }) then
      fail(helpers.INVALID_CREDENTIALS, message)
    end
    error("Generali login form shown again: " .. (message ~= "" and message or "(no error message)"))
  end

  if has(page, "input[name='otp_value']") then
    fyde.progress.step("waiting_for_verification_code")
    local otp = helpers.ask_code("Code reçu par SMS de Generali")
    page = settle(submit_theform(page, { otp_value = otp }))
    if has(page, "input[name='otp_value']") then
      fail(helpers.MFA_FAILED, idp_errors(page))
    end
  end

  code = code_from(page.url)
  if not code then
    error(string.format("Generali login did not come back to the espace client (%s, status %d): %s", tostring(page.url), page.status, idp_errors(page)))
  end
  return exchange_code(code)
end

-- ---------------------------------------------------------------------------------------------
-- API
-- ---------------------------------------------------------------------------------------------

local function contracts(token)
  local resp = fyde.http.get(APIGEE .. "/gemclient/api/private/clients/v1/contrats", {
    ["Accept"] = "application/json",
    ["Authorization"] = "Bearer " .. token,
    ["apikey"] = APIGEE_KEY,
    ["Origin"] = SPA,
    ["Referer"] = SPA .. "/",
  })
  local body = json_or_nil(resp.body)
  if resp.status ~= 200 or type(body) ~= "table" then
    return nil, resp.status
  end
  return body
end

local function gapi_headers(token, accept)
  return {
    ["Accept"] = accept or "application/json",
    ["Authorization"] = "Bearer " .. token,
    ["Origin"] = SPA,
    ["Referer"] = SPA .. "/",
  }
end

-- Health contracts the SPA offers reimbursements for (`isHealthContractWithReimbursementCta`).
local function is_health(contract)
  local family = type(contract.categorieFamille) == "table" and contract.categorieFamille.familleProduit
  if family == "sante" then
    return true
  end
  return family == "sante-salarie" and not contract.enDelegationPrestation and not contract.enDelegationFraisMedicaux
end

-- Civil dates <-> days since 1970-01-01 (Howard Hinnant's algorithms): the sandbox has no `os`,
-- so "today" comes from the id_token's `iat`.
local function days_from_civil(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
  return era * 146097 + doe - 719468
end

local function civil_from_days(z)
  z = z + 719468
  local era = (z >= 0 and z or z - 146096) // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local d = doy - (153 * mp + 2) // 5 + 1
  local m = mp < 10 and mp + 3 or mp - 9
  return yoe + era * 400 + (m <= 2 and 1 or 0), m, d
end

-- `days` (since the epoch) moved back `months` months, the day clamped to the month's length.
local function months_before(days, months)
  local y, m, d = civil_from_days(days)
  local index = y * 12 + (m - 1) - months
  y, m = index // 12, index % 12 + 1
  local _, _, last = civil_from_days(days_from_civil(m == 12 and y + 1 or y, m == 12 and 1 or m + 1, 1) - 1)
  return days_from_civil(y, m, math.min(d, last))
end

local function ddmmyyyy(days)
  local y, m, d = civil_from_days(days)
  return string.format("%02d%02d%04d", d, m, y)
end

local function today(token)
  local payload = json_or_nil(helpers.base64url_decode(token:match("^[^.]*%.([^.]*)") or ""))
  local iat = type(payload) == "table" and tonumber(payload.iat)
  if not iat then
    error("the Generali id_token has no iat claim")
  end
  return math.floor(iat) // 86400
end

local function reimbursements(token, contract, kind, from, to)
  local demande = fyde.json.encode({ typeDestinataire = kind, dateDebutPeriode = ddmmyyyy(from), dateFinPeriode = ddmmyyyy(to) })
  local resp = fyde.http.get(GAPI .. contract .. "/v1/reglements?demande=" .. url_encode(demande), gapi_headers(token))
  local body = json_or_nil(resp.body)
  if resp.status ~= 200 or type(body) ~= "table" then
    fyde.log.warn(string.format("reimbursements (%s) of a contract answered %d", kind, resp.status))
    return {}
  end
  return type(body.reglements) == "table" and body.reglements or {}
end

-- ---------------------------------------------------------------------------------------------
-- Run
-- ---------------------------------------------------------------------------------------------

function M.run(params)
  fyde.progress.step("checking_session")
  local token = refresh()
  local list = token and contracts(token)
  if list then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    token = login(params)
    local status
    list, status = contracts(token)
    if not list then
      error(string.format("Generali contracts list answered %d after login", status))
    end
  end

  fyde.progress.step("listing_documents")
  local now = today(token)
  local statements, seen = {}, {}
  for _, contract in ipairs(list) do
    if type(contract) == "table" and contract.numero and is_health(contract) then
      local number = url_encode(url_encode(tostring(contract.numero)))
      local found = reimbursements(token, number, "ASSURE", months_before(now, 24), now)
      for window = 0, 3 do
        local from = months_before(now, (window + 1) * 6) + 1
        local to = months_before(now, window * 6)
        for _, reglement in ipairs(reimbursements(token, number, "TIERS", from, to)) do
          found[#found + 1] = reglement
        end
      end
      for _, reglement in ipairs(found) do
        local id = reglement.identifiant and tostring(reglement.identifiant)
        if id and not seen[number .. "/" .. id] then
          seen[number .. "/" .. id] = true
          statements[#statements + 1] = {
            contract = number,
            contract_number = tostring(contract.numero),
            id = id,
            date = tostring(reglement.dateCreation or ""),
          }
        end
      end
    end
  end
  fyde.log.info(string.format("%d reimbursement statements found", #statements))

  fyde.progress.step("downloading_documents")
  for i, statement in ipairs(statements) do
    fyde.progress.update(i, #statements)
    local d, m, y = statement.date:match("^(%d%d)(%d%d)(%d%d%d%d)$")
    local label = y and string.format("%s/%s/%s", d, m, y) or statement.id
    local filename = (y and string.format("%s-%s-%s", y, m, d) or helpers.sanitize(statement.id)) .. "_generali_" .. helpers.sanitize(statement.id) .. ".pdf"
    helpers.save_pdf(GAPI .. statement.contract .. "/reglements/v1/" .. url_encode(statement.id) .. "/binaires", filename, {
      name = "Remboursement Generali " .. label,
      issued_on = y and helpers.iso_date(string.format("%s/%s/%s", d, m, y)) or nil,
      attributes = {
        issuer = helpers.string_value("Generali"),
        contract_reference = helpers.string_value(statement.contract_number),
      },
    }, gapi_headers(token, "application/pdf"))
  end
  fyde.progress.step("done")
end

return M
