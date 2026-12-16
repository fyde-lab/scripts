-- Scraper for Lucca (lucca.fr), the HR software ("Pagga" payslips module): downloads the
-- employee's payslips.
--
-- Unless the company's instance URL is
-- given (`loginUrl` parameter, e.g. https://acme.ilucca.net), it is looked up by posting
-- mail/password/request=emailpass to `www.lucca.fr/login/ws-auth-service/wsauth.service.php`
-- (HTTP 404 "Wrong password" = bad credentials), which also gives the user's login. Then
-- `<instance>/login` takes login/Password/PersistentCookie ("Vos identifiants sont erronés" =
-- bad credentials). Payslips: `/api/v3/users/me?fields=id`, then `/api/v3/payslips?fields=id,
-- import[endDate]&...&ownerID=<id>`, each PDF at `/pagga/services/download/<id>`; an HTTP 400
-- mentioning a "6 digit security code" means the account requires a 2FA code the original implementation
-- couldn't provide (USER_ACTION_NEEDED.TWOFA_NEEDED) - reported here as MFA_FAILED. The instance
-- URL is kept in fyde.session to check for a still-valid session. Unverified (see README.md).
--
-- Ported from woob's lucca module (2026-12-15, unconfirmed):
-- - when posting to `<instance>/login` opens no session, the instance's `/identity/login` form
--   is tried (its own hidden fields + `UserName`/`Password`), whose rejected login shows a
--   `div.validation-summary-errors` = bad credentials (browser.py `do_login`, pages.py
--   `LoginPage`);
-- - besides payslips, the identity documents the employee file holds:
--   `/api/v3/users/me?fields=id,extendedData` -> `data.extendedData.e_iddocuments[]`, each file
--   under `value.e_iddocuments_document.value` (`name`, `href`) (pages.py
--   `get_id_card_document`; woob keeps only one whose name contains "CNI", every one is saved
--   here). `e_iddocuments` is an extended (company-defined) field, so most instances won't have
--   it; only PDFs are saved, and only from Lucca's own domains.

local M = {}

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains = helpers.contains
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf
local trim = helpers.trim
local has = helpers.has
local absolute = helpers.absolute

local function me(instance)
  local resp = fyde.http.get(instance .. "/api/v3/users/me?fields=id", { Accept = "application/json" })
  local data = resp.status == 200 and json_or_nil(resp.body)
  return data and data.data and data.data.id
end

-- woob's login (browser.py/pages.py): the instance's `/identity/login` form. Returns false when
-- the instance has no such form.
local function identity_login(instance, user, password)
  local selector = 'form[action*="/identity/login"]'
  local page = fyde.http.get(instance .. "/identity/login")
  if page.status >= 400 or not has(page, selector) then
    return false
  end
  local resp = helpers.submit_form(page, selector, { UserName = user, Password = password })
  local errors = fyde.html.select(resp.body or "", "div.validation-summary-errors")[1]
  if errors and trim(errors.text) ~= "" then
    fail(INVALID_CREDENTIALS, trim(errors.text))
  end
  return true
end

local function login(params)
  fyde.progress.step("logging_in")
  local instance, user = params.loginUrl, params.username
  if not instance or instance == "" then
    local resp = fyde.http.post_form("https://www.lucca.fr/login/ws-auth-service/wsauth.service.php",
      { mail = params.username, password = params.password, request = "emailpass" }, { Accept = "application/json" })
    fyde.log.info("LOGIN_PAGE_FOUND")
    if resp.status == 404 and contains(resp.body, "Wrong password") then
      fail(INVALID_CREDENTIALS)
    end
    local details = json_or_nil(resp.body)
    local u = details and details.data and details.data.user
    if not (u and u.instance and u.instance.href) then
      error("could not find the Lucca instance of this account (HTTP " .. resp.status .. ")")
    end
    instance, user = u.instance.href:gsub("/$", ""), u.login
  else
    instance = instance:gsub("/$", "")
    local page = fyde.http.get(instance .. "/login")
    if page.status >= 400 then
      error("Lucca login page answered HTTP " .. page.status)
    end
    fyde.log.info("LOGIN_PAGE_FOUND")
  end
  local resp = fyde.http.post_form(instance .. "/login", { login = user, Password = params.password, PersistentCookie = "true" })
  if resp.status == 400 and contains(resp.body, "Vos identifiants sont erron") then
    fail(INVALID_CREDENTIALS)
  end
  fyde.session.lucca_instance = instance
  local id = me(instance)
  if not id and identity_login(instance, user, params.password) then
    id = me(instance)
  end
  return instance, id
end

-- woob's `get_id_card_document`: the files of the employee file's `e_iddocuments` extended
-- field, when the instance has one.
local function save_id_documents(instance)
  local resp = fyde.http.get(instance .. "/api/v3/users/me?fields=id,extendedData", { Accept = "application/json" })
  local data = resp.status == 200 and json_or_nil(resp.body)
  local ok, entries = pcall(function()
    return data.data.extendedData.e_iddocuments
  end)
  if not ok or type(entries) ~= "table" then
    return
  end
  for _, entry in ipairs(entries) do
    local found, file = pcall(function()
      return entry.value.e_iddocuments_document.value
    end)
    if found and type(file) == "table" and type(file.href) == "string" then
      local url = absolute(instance .. "/", file.href)
      local host = (url:match("^https?://([^/:]+)") or ""):lower()
      local label = trim(tostring(file.name or ""):gsub("%.%w+$", ""))
      if ("." .. host):match("%.ilucca%.net$") or ("." .. host):match("%.lucca%.fr$") then
        save_pdf(url, (label ~= "" and label or "piece-identite") .. ".pdf", {
          name = "Pièce d'identité " .. (label ~= "" and label or "Lucca"),
        })
      else
        fyde.log.warn("skipping identity document " .. label .. ": hosted outside Lucca's domains (" .. host .. ")")
      end
    end
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local instance = fyde.session.lucca_instance
  local id = instance and me(instance)
  if id then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    instance, id = login(params)
    if not id then
      fail(INVALID_CREDENTIALS, "not logged in after posting the credentials")
    end
  end

  fyde.progress.step("downloading_documents")
  local list = json_or_nil(fyde.http.get(instance .. "/api/v3/payslips?fields=id,import[endDate]&orderby=import.endDate,desc,import.startDate,desc,import.creationDate,desc&ownerID=" .. id,
    { Accept = "application/json" }).body) or {}
  local items = list.data and list.data.items or {}
  for i, payslip in ipairs(items) do
    local url = instance .. "/pagga/services/download/" .. tostring(payslip.id)
    if i == 1 then
      local probe = fyde.http.get(url)
      if probe.status == 400 and contains(probe.body, "6 digit security code") then
        fail(MFA_FAILED, "Lucca requires a 6-digit security code to download payslips")
      end
    end
    local month = tostring(payslip.import and payslip.import.endDate or ""):sub(1, 7):gsub("-", "_")
    -- A payslip covers its import's calendar month.
    local period_start, period_end = helpers.month_period(month:match("^(%d%d%d%d)_(%d%d)$"))
    save_pdf(url, month .. ".pdf", {
      name = "Bulletin de paie " .. month:gsub("_", "/"),
      attributes = { period_start = period_start, period_end = period_end },
    })
  end
  save_id_documents(instance)
  fyde.progress.step("done")
end

return M
