-- Scraper for LDLC (ldlc.com), the computer-hardware retailer: downloads order invoices.
--
-- The original implementation solved the login's
-- reCAPTCHA (sitekey 6LdgbxgUAAAAAHvdiswvziUz_XecIWb1sWTW7pnz) through a paid service and
-- posted `#loginForm` (__RequestVerificationToken, Email, Password, g-recaptcha-response) to
-- `secure2.ldlc.com/fr-fr/Login/Login?returnUrl=/fr-fr/Account`: an `/fr-fr/Account/Logout` link
-- in the answer means success, a "Connexion" page saying "Identifiants incorrects" bad
-- credentials. Without a captcha solver, the login goes through `fyde.browser` on that page
-- (the widget may or may not pass in the webview - unconfirmed). Orders: POST
-- `Orders/CompletedOrdersPeriodSelection` (JSON periods) -> `PartialCompletedOrdersHeader`
-- (duration/value) -> `div.order` blocks whose `a.collapsed` href
-- (`...PartialCompletedOrderContent<query>#...`) maps to `Orders/DownloadOrderInvoice<query>`.
-- Those go through fyde.http, which only gets the browser's cookies from the next run on - so
-- after a browser login the invoices come on the following run. Unverified (see README.md).
--
-- Ported from woob's ldlc module (2026-12-15, unconfirmed live): woob posts each period object
-- back as-is (`documents.go(data=period)`, the same JSON as materiel.net's, whose keys fyde's
-- materielnet script reads as `Duration`/`Value`), so the period form is now built from the
-- period's own keys; woob's invoice link is the detail page's (`PartialCompletedOrderContent`,
-- POSTed as XHR) `a` holding a "Télécharger la facture" span, used here when the derived
-- `DownloadOrderInvoice` URL doesn't give a PDF; a `span.field-validation-error` on the login
-- page is woob's bad-credentials signal, checked after the "Identifiants incorrects" text.

local M = {}

local SECURE = "https://secure2.ldlc.com/fr-fr"
local LOGIN_URL = SECURE .. "/Login/Login?returnUrl=/fr-fr/Account"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local trim = helpers.trim
local sanitize = helpers.sanitize
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local fill_first = helpers.fill_first
local click_first = helpers.click_first
local contains_any = helpers.contains_any
local absolute = helpers.absolute
local page_html = helpers.page_html

local function periods()
  local resp = fyde.http.post_form(SECURE .. "/Orders/CompletedOrdersPeriodSelection", {}, { ["x-requested-with"] = "XMLHttpRequest" })
  local data = resp.status == 200 and json_or_nil(resp.body)
  -- Logged out, this answers 200 with `{"redirectUrl": ".../Login/Login"}` instead of the list.
  if type(data) ~= "table" or data.redirectUrl then
    return nil
  end
  return data
end

-- woob posts each period back unchanged: every scalar field of it, under its own key names.
local function period_form(period)
  local form = {}
  for key, value in pairs(type(period) == "table" and period or {}) do
    local kind = type(value)
    if kind == "string" or kind == "number" or kind == "boolean" then
      form[tostring(key)] = tostring(value)
    end
  end
  return form
end

-- woob's `ParDocumentDetailsPage`: the order's detail fragment links the invoice from an `a`
-- whose span says "Télécharger la facture".
local function detail_invoice_url(query)
  local detail = fyde.http.post_form(SECURE .. "/Orders/PartialCompletedOrderContent" .. query, {}, { ["x-requested-with"] = "XMLHttpRequest" })
  for _, link in ipairs(fyde.html.select(detail.body or "", "a[href]")) do
    if contains_any(link.text, { "la facture" }) then
      return absolute(SECURE .. "/Orders/", link.attrs.href)
    end
  end
  return nil
end

local function login(params)
  fyde.progress.step("logging_in")
  if open_and_wait(LOGIN_URL, { { "login", selector = "#loginForm, input[name='Password']" } }, 30000) ~= "login" then
    error("LDLC login form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  fill_first({ "#Email", "input[name='Email']" }, params.username)
  fill_first({ "#Password", "input[name='Password']" }, params.password)
  click_first({ "#loginForm button[type='submit']", "#loginForm input[type='submit']", "button[type='submit']" })
  local state = wait_state({
    { "logged_in", selector = "a[href*='/Account/Logout']" },
    { "bad", text = { "Identifiants incorrects" } },
    { "field_error", selector = "span.field-validation-error" },
  }, 30000)
  if state == "bad" then
    fail(INVALID_CREDENTIALS)
  elseif state == "field_error" then
    -- woob's materielnet `LoginPage.get_error`, which LDLC's login page shares.
    local err = fyde.html.select(page_html(), "span.field-validation-error")[1]
    local message = err and trim(err.text) or ""
    if message ~= "" and not contains_any(message, { "captcha", "robot" }) then
      fail(INVALID_CREDENTIALS, message)
    end
    error("LDLC refused the login: " .. message)
  elseif state ~= "logged_in" then
    error("LDLC login did not complete (captcha?) - page says: " .. page_text():sub(1, 300))
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local list = periods()
  if list then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
    list = periods()
    if not list then
      fyde.log.warn("logged in through the browser; invoices will be fetched on the next run (cookies reach fyde.http then)")
      return
    end
  end

  fyde.progress.step("downloading_documents")
  for _, period in ipairs(list) do
    local page = fyde.http.post_form(SECURE .. "/Orders/PartialCompletedOrdersHeader", period_form(period), { ["x-requested-with"] = "XMLHttpRequest" })
    for _, order in ipairs(fyde.html.select(page.body, "div.order")) do
      -- woob finds the detail link by its "Détails" text; any link to the detail fragment does.
      local link = fyde.html.select(order.html, "a.collapsed")[1]
      local query = link and (link.attrs.href or ""):match("PartialCompletedOrderContent([^#]*)")
      if not query then
        link = fyde.html.select(order.html, "a[href*='PartialCompletedOrderContent']")[1]
        query = link and (link.attrs.href or ""):match("PartialCompletedOrderContent([^#]*)")
      end
      if query then
        local date = fyde.html.select(order.html, ".cell-date")[1]
        local d, m, y = (date and date.text or ""):match("(%d+)/(%d+)/(%d+)")
        local ref = fyde.html.select(order.html, ".cell-nb-order")[1]
        local filename = (y and (y .. "-" .. m .. "-" .. d) or "commande") .. "_ldlc_" .. sanitize(ref and ref.text or "") .. ".pdf"
        local fields = {
          name = "Facture LDLC " .. (date and trim(date.text) or ""),
          -- The order's date and number: the site states no other for its invoice.
          issued_on = y and helpers.iso_date(d .. "/" .. m .. "/" .. y) or nil,
          attributes = {
            issuer = helpers.string_value("LDLC"),
            reference = ref and helpers.string_value(trim(ref.text)) or nil,
          },
        }
        if not save_pdf(SECURE .. "/Orders/DownloadOrderInvoice" .. query, filename, fields) then
          local ok, url = pcall(detail_invoice_url, query)
          if ok and url then
            save_pdf(url, filename, fields)
          elseif not ok then
            fyde.log.warn("LDLC order detail unreadable: " .. tostring(url))
          end
        end
      end
    end
  end
  fyde.progress.step("done")
end

return M
