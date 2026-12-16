-- Scraper for PayFit (app.payfit.com), the payroll software: downloads the employee's payslips
-- and the receipts (justificatifs) attached to their expense reports (notes de frais).
--
-- Drives `fyde.browser`: app.payfit.com is a client-rendered SPA whose API (api.payfit.com) only
-- takes a bearer token held by the page, so every download goes through the app's own buttons.
--
-- Login (Auth0 on login.payfit.com, confirmed by a HAR capture): the e-mail (an id-less
-- `input[type=email]`, formerly `#username`) then the form's submit button, `#password` and the
-- same button (a wrong login shows "E-mail ou mot de passe incorrect" - checked live), then,
-- when asked, a one-time code sent by SMS (`/u/mfa-sms-challenge`: `#code`, the primary
-- `button[data-action-button-primary]`, and a "Remember this device for 30 days"
-- `#rememberBrowser` checkbox, ticked so the next runs skip the code). Logged in is the app's
-- dashboard (menu "Tableau de bord", links to `/employee/<id>/...`). All confirmed by runs.
-- A restored session sometimes lands on the app's "Erreur inattendue" page instead (every second
-- run reusing a session, 2026-12-04 - likely the sdk saving a stale Auth0 cookie next to the fresh
-- one): the script goes "Retour à la page de connexion", then signs out of Auth0 and logs in
-- again if that page comes back (that last fallback not yet seen working).
--
-- Documents (`/payslips` and `/documents` redirect to `/employee/<id>/...`):
-- - payslips, narrow window (the hidden webview; confirmed by a run): each month is a download
--   `ol > li > div[role=button][aria-label="Télécharger le bulletin de juillet 2023"]`. Wide
--   window (from the app's bundles, not yet run): `nav#employee-payslips-list` links one per
--   month, in collapsible years, and the selected one's `#payslipDownload` button.
-- - expense receipts: from the Documents page's `[role=listitem]` rows (`<strong>` file name,
--   `<small>` "Justificatif de note de frais", a `button[aria-label="Télécharger"][id]`;
--   confirmed by a run). The expenses page only shows them on a wide window.
-- Both download buttons fetch a presigned `api.payfit.com/files/presigned-urls/...` URL (CORS
-- open to app.payfit.com) and hand it to the browser as a download, which `fyde.browser:download`
-- catches. `FIX_CHECK 2` logs record which layout each page showed.

local M = {}

local BASE_URL = "https://app.payfit.com"
local CHECK_URL = BASE_URL .. "/"
local LOGIN_URL = BASE_URL .. "/login"
-- Auth0's logout endpoint: ends the login.payfit.com session (and so any restored one).
local LOGOUT_URL = "https://login.payfit.com/v2/logout"
local PAYSLIPS_URL = BASE_URL .. "/payslips"
local DOCUMENTS_URL = BASE_URL .. "/documents"
local BAD_CREDENTIALS = { "Wrong email or password", "mot de passe incorrect", "E-mail ou mot de passe incorrect" }
local BAD_CODE = { "code incorrect", "code invalide", "code erron", "is invalid", "not valid", "pas valide", "expir" }
local BAD_CODE_SELECTOR = "#error-element-code, .ulp-input-error-message"
local MFA = "#code"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local trim = helpers.trim
local contains = helpers.contains
local contains_any = helpers.contains_any
local ask_code = helpers.ask_code
local sleep = helpers.sleep
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local fill_first = helpers.fill_first
local click_first = helpers.click_first
local browser_save = helpers.browser_save
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved

-- The dashboard's menu ("Tableau de bord", "Bulletins de paie"...) and its `/employee/<id>/...`
-- links. A text marker too, so every wait checks the login form, error and code states first.
local LOGGED_IN = {
  "logged_in",
  selector = "button[data-testid='accountButton'], a[href^='/employee/']",
  text = { "Tableau de bord" },
}
-- The e-mail field lost its `#username` id: it's now the form's only `input[type=email]`.
local LOGIN_FORM = "#username, form input[type='email']"
-- The app's "Erreur inattendue / Une erreur s'est produite" page, shown when the sign-in
-- callback fails (seen on a run restoring the previous run's session): its illustration and its
-- only button, "Retour à la page de connexion".
local LOGIN_ERROR = { "login_error", selector = "img[src*='payroll-error']" }
local LOGIN_ERROR_BUTTON = "#root button[type='button']"

local PAYSLIP_NAV = "#employee-payslips-list"
local PAYSLIP_LINKS = PAYSLIP_NAV .. " a[href*='/payslips/']"
local PAYSLIP_TITLE = "#employee-payslip-title"
local PAYSLIP_DOWNLOAD = "#payslipDownload"
-- `<div role="button" aria-label="Télécharger le bulletin de juillet 2023">` (react-aria
-- pressable), confirmed by a run.
local PAYSLIP_BUTTONS = "ol > li > [role='button'][aria-label]"
local DOCUMENT_ROWS = "[role='listitem']"
local DOCUMENT_BUTTONS = DOCUMENT_ROWS .. " button[aria-label][id]"
local RECEIPT_TYPES = { "note de frais" }

local function squash(s)
  return trim(tostring(s or ""):gsub("%s+", " "))
end

-- A CSS string literal for an attribute selector (`[attr="..."]`).
local function css_string(s)
  return '"' .. s:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

local function employee_id(html)
  for _, a in ipairs(fyde.html.select(html, "a[href^='/employee/']")) do
    local id = tostring(a.attrs.href):match("^/employee/(%x+)")
    if id then
      return id
    end
  end
  return ""
end

-- FIX_CHECK 2: what a page looks like when it isn't what the script expected. `fyde.browser`
-- can't read its URL, so the title and links stand in for it.
local function fix_check_page(label)
  local html = page_html()
  local title = fyde.html.select(html, "title")[1]
  local hrefs = {}
  for i, a in ipairs(fyde.html.select(html, "a[href]")) do
    if i > 30 then
      break
    end
    hrefs[#hrefs + 1] = tostring(a.attrs.href) .. " (" .. squash(a.text):sub(1, 30) .. ")"
  end
  local testids, seen = {}, {}
  for _, el in ipairs(fyde.html.select(html, "[data-testid]")) do
    local id = tostring(el.attrs["data-testid"])
    if not seen[id] and #testids < 40 then
      seen[id] = true
      testids[#testids + 1] = id
    end
  end
  fyde.log.info(
    "FIX_CHECK 2: " .. label .. " title = " .. tostring(title and squash(title.text) or "-")
      .. ", length = " .. #html
      .. ", a[href] = " .. table.concat(hrefs, " | ")
      .. ", data-testid = " .. table.concat(testids, ", ")
      .. ", text = " .. squash(page_text()):sub(1, 800)
  )
end

-- Polls the page after the one-time code went in: logged in, or still on the code form with an
-- error (bad code). The error texts only count on the code form, so the dashboard's own text
-- can't be mistaken for one.
local function wait_after_code(timeout_ms)
  local waited = 0
  repeat
    local html = page_html()
    local body = fyde.html.select(html, "body")[1]
    local text = body and body.text or ""
    if #fyde.html.select(html, MFA) > 0 then
      if #fyde.html.select(html, BAD_CODE_SELECTOR) > 0 or contains_any(text, BAD_CODE) then
        return "bad_code"
      end
    elseif #fyde.html.select(html, LOGGED_IN.selector) > 0 or contains_any(text, LOGGED_IN.text) then
      return "logged_in"
    end
    sleep(1000)
    waited = waited + 1000
  until waited >= timeout_ms
  return present(MFA) and "mfa" or nil
end

-- Leaves the "Erreur inattendue" page through its "Retour à la page de connexion" button;
-- returns the state reached (the login form, or the app when the session still holds).
local function recover_login_error()
  fyde.log.info("PayFit showed its sign-in error page: going back to the login page")
  fyde.browser:click(LOGIN_ERROR_BUTTON)
  sleep(1500)
  local state = wait_state({ { "login", selector = LOGIN_FORM }, LOGIN_ERROR, LOGGED_IN }, 30000)
  if state == "login_error" or state == nil then
    -- The restored sign-in session keeps failing (seen on every second run reusing a session):
    -- end it at Auth0, then log in from scratch.
    fyde.log.info("PayFit's sign-in error page came back: signing out of login.payfit.com")
    fyde.browser:open(LOGOUT_URL)
    sleep(2000)
    state = open_and_wait(LOGIN_URL, { { "login", selector = LOGIN_FORM }, LOGIN_ERROR, LOGGED_IN }, 30000)
  end
  return state
end

local function login(params)
  fyde.progress.step("logging_in")
  if present(LOGIN_ERROR.selector) then
    recover_login_error()
  end
  if not present(LOGIN_FORM) and not present(LOGGED_IN.selector) then
    if open_and_wait(LOGIN_URL, { { "login", selector = LOGIN_FORM }, LOGIN_ERROR, LOGGED_IN }, 30000) == "login_error" then
      recover_login_error()
    end
  end
  if present(LOGGED_IN.selector) then
    return
  end
  if not present(LOGIN_FORM) then
    error("PayFit login form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  fill_first({ "#username", "form input[type='email']" }, params.username)
  local state
  if not present("#password") then
    click_first({ "._button-login-id", "form button[type='submit']", "button[type='submit']" })
    state = wait_state({ { "password", selector = "#password" }, { "bad", text = BAD_CREDENTIALS }, { "mfa", selector = MFA } }, 30000)
    if state == "bad" then
      fail(INVALID_CREDENTIALS, "unknown login")
    end
  end
  if state ~= "mfa" then
    fill_first({ "#password" }, params.password)
    click_first({ "._button-login-password", "form button[type='submit']", "button[type='submit']" })
    state = wait_state({ { "bad", text = BAD_CREDENTIALS }, { "mfa", selector = MFA }, LOGGED_IN }, 45000)
    if state == "bad" then
      fail(INVALID_CREDENTIALS)
    end
  end
  if state == "mfa" then
    fyde.progress.step("waiting_for_verification_code")
    local code = ask_code("Code de vérification PayFit")
    fill_first({ MFA }, code)
    -- "Remember this device for 30 days": the next runs skip the code.
    if present("#rememberBrowser") and not present("#rememberBrowser[checked]") then
      fyde.browser:click("#rememberBrowser")
    end
    click_first({ "button[data-action-button-primary='true']", "form[data-form-primary='true'] button[type='submit']", "button[type='submit']" })
    state = wait_after_code(45000)
    if state == "bad_code" or state == "mfa" then
      -- FIX_CHECK 3: what did the code form say (its error elements and whole text)?
      local errors = {}
      for _, el in ipairs(fyde.html.select(page_html(), BAD_CODE_SELECTOR .. ", [id^='error-element'], [aria-invalid='true']")) do
        errors[#errors + 1] = squash(el.text):sub(1, 120)
      end
      fyde.log.info("FIX_CHECK 3: code form after submit (" .. tostring(state) .. "): errors = " .. table.concat(errors, " | ") .. ", text = " .. squash(page_text()):sub(1, 1000))
      fail(MFA_FAILED, page_text():sub(1, 200))
    end
    if state ~= "logged_in" then
      fix_check_page("after code")
      error("PayFit login did not complete after the code - page says: " .. page_text():sub(1, 300))
    end
    return
  end
  if state ~= "logged_in" then
    if present("#password") then
      fail(INVALID_CREDENTIALS, "still on the login form")
    end
    error("PayFit login did not complete - page says: " .. page_text():sub(1, 300))
  end
end

-- Goes to one of the app's sections: through its menu link when the current page has one (no
-- reload), else by opening its legacy URL, which the app redirects to `/employee/<id>/...`.
local function goto_section(section, url, states, timeout_ms)
  local link = "a[href^='/employee/'][href$='/" .. section .. "']"
  if present(link) then
    fyde.browser:click(link)
    sleep(1000)
    return wait_state(states, timeout_ms)
  end
  local state = open_and_wait(url, states, timeout_ms)
  if not state and present(link) then
    -- The reload landed on the dashboard instead: use its menu.
    fyde.browser:click(link)
    sleep(1000)
    state = wait_state(states, timeout_ms)
  end
  return state
end

-- Polls until `selector`'s text reads `expected` (case-insensitive).
local function wait_text(selector, expected, timeout_ms)
  local waited = 0
  repeat
    local el = fyde.html.select(page_html(), selector)[1]
    if el and squash(el.text):lower() == expected:lower() then
      return true
    end
    sleep(500)
    waited = waited + 500
  until waited >= timeout_ms
  return false
end

-- A payslip's period: the calendar month its label names ("juillet 2023"), read through
-- `helpers.iso_date` as that month's 1st.
local function payslip_attributes(month)
  local first = helpers.iso_date("1 " .. month)
  local period_start, period_end = helpers.month_period(first and first:sub(1, 4), first and first:sub(6, 7))
  return { period_start = period_start, period_end = period_end }
end

local function save(selector, key, filename, name, attributes)
  if browser_save(selector, filename, { name = name, attributes = attributes }) then
    mark_saved(key)
    return true
  end
  return false
end

-- Wide layout: one link per month in collapsible years, the selected month's `#payslipDownload`.
local function payslips_desktop(id)
  -- Expand every year so all the months' links are rendered.
  for _ = 1, 30 do
    if not present(PAYSLIP_NAV .. " button[aria-expanded='false']") then
      break
    end
    fyde.browser:click(PAYSLIP_NAV .. " button[aria-expanded='false']")
    sleep(300)
  end
  local links, seen = {}, {}
  for _, a in ipairs(fyde.html.select(page_html(), PAYSLIP_LINKS)) do
    local href = tostring(a.attrs.href)
    if not seen[href] then
      seen[href] = true
      links[#links + 1] = { href = href, month = squash(a.text) }
    end
  end
  fyde.log.info("FIX_CHECK 2: payslips (wide layout) links = " .. #links .. ", employee id found = " .. tostring(id ~= ""))
  fyde.progress.step("downloading_documents")
  local saved = 0
  for i, link in ipairs(links) do
    fyde.progress.update(i, #links)
    local key = BASE_URL .. link.href
    if already_saved(key) then
      fyde.log.debug("skipping payslip " .. link.month .. ": already saved by a previous run")
    else
      fyde.browser:click(PAYSLIP_NAV .. " a[href=" .. css_string(link.href) .. "]")
      if wait_text(PAYSLIP_TITLE, link.month, 20000) and wait_state({ { "download", selector = PAYSLIP_DOWNLOAD } }, 10000) then
        if save(PAYSLIP_DOWNLOAD, key, "payfit_bulletin_" .. link.month .. ".pdf", "Bulletin de paie PayFit " .. link.month,
          payslip_attributes(link.month)) then
          saved = saved + 1
        end
      else
        fyde.log.warn("payslip " .. link.month .. " did not show up")
        fix_check_page("payslip " .. link.month)
      end
    end
  end
  return saved
end

-- Narrow layout: every month is a download button.
local function payslips_mobile(id)
  local buttons = {}
  for _, button in ipairs(fyde.html.select(page_html(), PAYSLIP_BUTTONS)) do
    local label, month = tostring(button.attrs["aria-label"]), squash(button.text)
    -- "Télécharger le bulletin de juillet 2023" around "juillet 2023": skips any other button.
    if month ~= "" and contains(label, month) then
      buttons[#buttons + 1] = { label = label, month = month }
    end
  end
  fyde.log.info("FIX_CHECK 2: payslips (narrow layout) buttons = " .. #buttons)
  fyde.progress.step("downloading_documents")
  local saved = 0
  for i, button in ipairs(buttons) do
    fyde.progress.update(i, #buttons)
    local key = "payfit:payslip:" .. id .. ":" .. button.month:lower()
    if already_saved(key) then
      fyde.log.debug("skipping payslip " .. button.month .. ": already saved by a previous run")
    elseif save("[role='button'][aria-label=" .. css_string(button.label) .. "]", key, "payfit_bulletin_" .. button.month .. ".pdf", "Bulletin de paie PayFit " .. button.month,
      payslip_attributes(button.month)) then
      saved = saved + 1
    end
  end
  return saved
end

local function payslips()
  local state = goto_section("payslips", PAYSLIPS_URL, {
    { "desktop", selector = PAYSLIP_LINKS },
    { "mobile", selector = PAYSLIP_BUTTONS },
  }, 30000)
  local id = employee_id(page_html())
  if state == "desktop" then
    return payslips_desktop(id)
  elseif state == "mobile" then
    return payslips_mobile(id)
  end
  fyde.log.warn("no payslip found on the payslips page")
  fix_check_page("payslips")
  return 0
end

-- The Documents page (`/documents`, redirected to `/employee/<id>/documents`) lists every
-- document shared with the employee, one `[role="listitem"]` row each: `<strong>` its file name,
-- `<small>` its type ("Justificatif de note de frais", "Bulletin de paie"...) and a
-- `button[aria-label="Télécharger"]` with a react-aria `id` (confirmed by a run). The expense
-- receipts come from there: the expenses page itself only shows them (and their download
-- buttons) on a wide window.
local function receipts()
  fyde.progress.step("listing_documents")
  local state = goto_section("documents", DOCUMENTS_URL, { { "list", selector = DOCUMENT_BUTTONS } }, 30000)
  if state ~= "list" then
    -- Nothing shared, or the company keeps employees off their Documents page.
    fyde.log.info("no document listed on the Documents page")
    fix_check_page("documents")
    return 0
  end
  local rows = {}
  local listed = fyde.html.select(page_html(), DOCUMENT_ROWS)
  for _, row in ipairs(listed) do
    local name = fyde.html.select(row.html, "strong")[1]
    local kind = fyde.html.select(row.html, "small")[1]
    local button = fyde.html.select(row.html, "button[aria-label][id]")[1]
    if name and kind and button and contains_any(kind.text, RECEIPT_TYPES) then
      rows[#rows + 1] = { name = squash(name.text), kind = squash(kind.text), id = tostring(button.attrs.id) }
    end
  end
  fyde.log.info("FIX_CHECK 2: documents rows = " .. #listed .. ", expense receipts = " .. #rows)
  fyde.progress.step("downloading_documents")
  local saved = 0
  for i, row in ipairs(rows) do
    fyde.progress.update(i, #rows)
    local key = "payfit:document:" .. row.kind:lower() .. ":" .. row.name
    if already_saved(key) then
      fyde.log.debug("skipping receipt " .. row.name .. ": already saved by a previous run")
    else
      local base = row.name:gsub("%.[%w]+$", "")
      if save("[id=" .. css_string(row.id) .. "]", key, "payfit_note_de_frais_" .. base .. ".pdf", "Justificatif de note de frais PayFit " .. base) then
        saved = saved + 1
      end
    end
  end
  return saved
end

function M.run(params)
  fyde.progress.step("checking_session")
  local state = open_and_wait(CHECK_URL, { { "login", selector = LOGIN_FORM }, LOGIN_ERROR, LOGGED_IN }, 45000)
  if state == "login_error" then
    state = recover_login_error()
  end
  if state == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("listing_documents")
  local saved = payslips()
  saved = saved + receipts()
  fyde.log.info("saved " .. saved .. " new document(s)")
  fyde.progress.step("done")
end

return M
