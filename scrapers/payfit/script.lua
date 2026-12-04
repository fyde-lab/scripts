-- Scraper for PayFit (app.payfit.com), the payroll software: downloads the employee's payslips.
--
-- Drives `fyde.browser`: the login is two-step - the e-mail (formerly `#username`, now
-- an id-less `input[type=email]`) then the form's submit button ("Continuer"), then `#password`
-- and the same button (a wrong login shows "E-mail ou mot de passe incorrect" - checked live) -
-- possibly followed by a `#code` verification step (a refused code is MFA_FAILED); logged in is
-- the dashboard, whose menu reads "Tableau de bord" (confirmed by a v3 report after the code; the
-- old `button[data-testid="accountButton"]` marker never showed there, kept as an alternative).
-- The original implementation listed payslips from the intercepted
-- `api.payfit.com/files` answer and downloaded each through
-- `files/file/<id>/presigned-url` with the intercepted bearer token; neither is reachable here,
-- so this port clicks the download controls of the payslips page (`/payslips`, URL
-- unconfirmed). Unverified (see README.md).

local M = {}

local CHECK_URL = "https://app.payfit.com/"
local LOGIN_URL = "https://app.payfit.com/login"
local DOCS_URL = "https://app.payfit.com/payslips"
local BAD_CREDENTIALS = { "Wrong email or password", "mot de passe incorrect", "E-mail ou mot de passe incorrect" }
local BAD_CODE = { "code incorrect", "code invalide", "code erron", "expir" }
local MFA = "#code"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local trim = helpers.trim
local sanitize = helpers.sanitize
local ask_code = helpers.ask_code
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local fill_first = helpers.fill_first
local click_first = helpers.click_first
local browser_save = helpers.browser_save

-- The dashboard's menu ("Tableau de bord", "Bulletins de paie"...): the v3 report's page after the
-- code showed it but not `accountButton`. A text marker, so every wait checks the login form,
-- error and code states before it.
local LOGGED_IN = { "logged_in", selector = "button[data-testid='accountButton']", text = { "Tableau de bord" } }
-- The e-mail field lost its `#username` id: it's now the form's only `input[type=email]`.
local LOGIN_FORM = "#username, form input[type='email']"
local DOCS_SELECTOR = "a[href*='.pdf'], a[download], a[href*='presigned'], button[data-testid*='download']"

-- FIX_CHECK 1: what does the page look like (logged in, then the payslips page)? `fyde.browser`
-- can't read its URL, so the canonical/og:url/title stand in for it.
local function fix_check_page(label)
  local html = page_html()
  local function first_attr(selector, attr)
    local el = fyde.html.select(html, selector)[1]
    return tostring(el and el.attrs and el.attrs[attr] or "-")
  end
  local title = fyde.html.select(html, "title")[1]
  fyde.log.info(
    "FIX_CHECK 1: " .. label .. " title = " .. tostring(title and title.text or "-")
      .. ", canonical = " .. first_attr("link[rel='canonical']", "href")
      .. ", og:url = " .. first_attr("meta[property='og:url']", "content")
      .. ", length = " .. #html
      .. ", login form = " .. #fyde.html.select(html, LOGIN_FORM)
      .. ", #code = " .. #fyde.html.select(html, MFA)
      .. ", accountButton = " .. #fyde.html.select(html, "button[data-testid='accountButton']")
  )
  local hrefs = {}
  for i, a in ipairs(fyde.html.select(html, "a[href]")) do
    if i > 25 then
      break
    end
    hrefs[#hrefs + 1] = tostring(a.attrs.href) .. " (" .. trim(tostring(a.text)):sub(1, 40) .. ")"
  end
  fyde.log.info("FIX_CHECK 1: " .. label .. " a[href] = " .. table.concat(hrefs, " | "))
  local testids, seen = {}, {}
  for _, el in ipairs(fyde.html.select(html, "[data-testid]")) do
    local id = tostring(el.attrs["data-testid"])
    if not seen[id] and #testids < 40 then
      seen[id] = true
      testids[#testids + 1] = id
    end
  end
  fyde.log.info("FIX_CHECK 1: " .. label .. " data-testid = " .. table.concat(testids, ", "))
  local nav = {}
  for _, a in ipairs(fyde.html.select(html, "a[href]")) do
    if helpers.contains_any(a.text, { "Bulletins de paie", "Documents" }) then
      nav[#nav + 1] = tostring(a.attrs.href) .. " (" .. trim(tostring(a.text)):sub(1, 40) .. ")"
    end
  end
  fyde.log.info("FIX_CHECK 1: " .. label .. " payslip/document links = " .. table.concat(nav, " | "))
  local main = fyde.html.select(html, "main")[1]
  fyde.log.info("FIX_CHECK 1: " .. label .. " text = " .. page_text():sub(1, 1500))
  fyde.log.info("FIX_CHECK 1: " .. label .. " main html = " .. tostring(main and main.html or "-"):sub(1, 3000))
end

local function login(params)
  fyde.progress.step("logging_in")
  if not present(LOGIN_FORM) then
    open_and_wait(LOGIN_URL, { { "login", selector = LOGIN_FORM }, LOGGED_IN }, 30000)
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
  fill_first({ "#password" }, params.password)
  click_first({ "._button-login-password", "form button[type='submit']", "button[type='submit']" })
  state = wait_state({ { "bad", text = BAD_CREDENTIALS }, { "mfa", selector = MFA }, LOGGED_IN }, 45000)
  if state == "bad" then
    fail(INVALID_CREDENTIALS)
  end
  if state == "mfa" then
    if "" ~= "" and present("") then
      fyde.browser:click("")
      wait_state({ { "code", selector = "#code" } }, 20000)
    end
    fill_first({ "#code" }, ask_code("Code de vérification PayFit"))
    click_first({ "button[type='submit']" })
    state = wait_state({ { "bad_code", text = BAD_CODE }, LOGGED_IN }, 45000)
    if state ~= "logged_in" then
      fail(MFA_FAILED, page_text():sub(1, 200))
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

function M.run(params)
  fyde.progress.step("checking_session")
  if open_and_wait(CHECK_URL, { { "login", selector = LOGIN_FORM }, LOGGED_IN }, 45000) == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end
  fix_check_page("logged in")

  fyde.progress.step("downloading_documents")
  local docs_state = open_and_wait(DOCS_URL, { { "docs", selector = DOCS_SELECTOR } }, 45000)
  -- FIX_CHECK 1: does /payslips list payslips, and which of the download selectors match?
  local docs_html = page_html()
  local counts = {}
  for _, selector in ipairs({ "a[href*='.pdf']", "a[download]", "a[href*='presigned']", "button[data-testid*='download']", "button", "table tr", "li" }) do
    counts[#counts + 1] = selector .. " = " .. #fyde.html.select(docs_html, selector)
  end
  fyde.log.info("FIX_CHECK 1: payslips state = " .. tostring(docs_state) .. ", " .. table.concat(counts, ", "))
  local buttons = {}
  for i, button in ipairs(fyde.html.select(docs_html, "button")) do
    if i > 20 then
      break
    end
    buttons[#buttons + 1] = tostring(button.attrs["data-testid"] or button.attrs["aria-label"] or "-") .. " (" .. trim(tostring(button.text)):sub(1, 40) .. ")"
  end
  fyde.log.info("FIX_CHECK 1: payslips buttons = " .. table.concat(buttons, " | "))
  fix_check_page("payslips")
  local count = 0
  for _, link in ipairs(fyde.html.select(page_html(), DOCS_SELECTOR)) do
    local selector = link.attrs.href and ("a[href='" .. link.attrs.href .. "']") or (link.attrs.id and ("#" .. link.attrs.id))
    if selector then
      count = count + 1
      local label = trim(link.text) ~= "" and trim(link.text) or tostring(count)
      browser_save(selector, "payfit_" .. count .. "_" .. sanitize(label) .. ".pdf", {
        name = "Bulletin de paie PayFit" .. " " .. label,
      })
    end
  end
  fyde.progress.step("done")
end

return M
