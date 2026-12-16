-- Scraper for Materiel.net (materiel.net), the computer-hardware retailer: downloads the
-- invoices of completed orders.
--
-- The home page,
-- the newsletter form and `/form/login` (an XHR fragment) are loaded for cookies and the
-- `__RequestVerificationToken`, then `/form/submit_login` takes Email/Password/
-- LongAuthenticationDuration; a successful login sets the `Identity`/`Customer` cookies
-- (the original implementation failed with LOGIN_FAILED when they were missing; fyde.http can't read
-- cookies, so here the login answer's own error flag/message is used, then the orders call
-- must work). Orders: `secure.materiel.net/Orders/CompletedOrdersPeriodSelection` (JSON
-- periods) -> `PartialCompletedOrdersHeader` (Duration/Value) -> one `div.historic` per order
-- whose `a.collapsed` detail page has the `.o-btn--pdf` invoice link. Unverified (see
-- README.md).
--
-- Ported from woob's materielnet module (2026-12-15, unconfirmed live): woob logs in on
-- `secure.materiel.net/Login/Login` (form posting Email/Password, a reCAPTCHA only sometimes;
-- errors in `span.field-validation-error`, a `/pm/client/captcha.html` page when blocked),
-- used here only as a fallback when the `/form/login` path yields no token or no orders.
-- woob posts each period object back as-is (whatever its keys' casing), lists orders as
-- `div.historic-table` (skipping `track-error` ones, which have no invoice) with the detail
-- link under `.historic-cell--details`; `div.historic`/`a.collapsed` are kept as fallbacks.

local M = {}

local WWW = "https://www.materiel.net"
local SECURE = "https://secure.materiel.net"
local XHR = { ["x-requested-with"] = "XMLHttpRequest" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local contains = helpers.contains
local contains_any = helpers.contains_any
local trim = helpers.trim
local sanitize = helpers.sanitize
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf
local absolute = helpers.absolute
local read_form = helpers.read_form

local function periods()
  local resp = fyde.http.post_form(SECURE .. "/Orders/CompletedOrdersPeriodSelection", {}, XHR)
  local data = resp.status == 200 and json_or_nil(resp.body)
  -- Logged out, this answers 200 with `{"redirectUrl": ".../Login/Login"}` instead of the list.
  if type(data) ~= "table" or data.redirectUrl then
    return nil
  end
  return data
end

-- woob posts each period back unchanged (`documents.go(data=period)`): every scalar field of
-- it, so the server gets its own key names whatever their casing.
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

-- woob's login (`MaterielnetBrowser.do_login`): the `/Login/Login` form on secure.materiel.net.
-- Returns true once submitted without error, false when it can't be used (no form, or a
-- reCAPTCHA this plain-HTTP scraper can't answer).
local function secure_login(params)
  local page = fyde.http.get(SECURE .. "/Login/Login")
  local action, fields = read_form(page, "form[action*='/Login/Login']")
  if not action then
    fyde.log.warn("secure.materiel.net login form not found")
    return false
  end
  if #fyde.html.select(page.body, ".g-recaptcha") > 0 then
    fyde.log.warn("secure.materiel.net login asks for a reCAPTCHA, which this scraper can't answer")
    return false
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  fields.Email = params.username
  fields.Password = params.password
  local resp = fyde.http.post_form(action, fields)
  if contains(resp.url, "/pm/client/captcha") then
    local block = fyde.html.select(resp.body, ".captcha-block p")[1]
    error("Materiel.net blocked the login with a captcha page: " .. (block and trim(block.text) or ""))
  end
  local err = fyde.html.select(resp.body, "span.field-validation-error")[1]
  if err and trim(err.text) ~= "" then
    fail(INVALID_CREDENTIALS, trim(err.text))
  end
  return true
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.http.get(WWW)
  fyde.http.post_form(WWW .. "/form/newsletter/subscribe", {}, XHR)
  local page = fyde.http.get(WWW .. "/form/login", XHR)
  local token = fyde.html.select(page.body, "input[name='__RequestVerificationToken']")[1]
  if not token then
    if secure_login(params) then
      return
    end
    error("Materiel.net login form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = fyde.http.post_form(WWW .. "/form/submit_login", {
    __RequestVerificationToken = token.attrs.value or "",
    Email = params.username,
    Password = params.password,
    LongAuthenticationDuration = "false",
  }, XHR)
  local answer = json_or_nil(resp.body) or {}
  if resp.status == 401 or answer.Success == false or answer.success == false or answer.IsValid == false
    or contains_any(resp.body, { "identifiants incorrects", "mot de passe incorrect", "invalid" }) then
    fail(INVALID_CREDENTIALS)
  end
end

local function first(html, selectors)
  for _, selector in ipairs(selectors) do
    local el = fyde.html.select(html, selector)[1]
    if el then
      return el
    end
  end
  return nil
end

local function save_order(order)
  local track = fyde.html.select(order.html, "[class*='track']")[1]
  if track and contains(track.attrs.class, "track-error") then
    return
  end
  local link = first(order.html, { ".historic-cell--details a", "a.collapsed" })
  if not (link and link.attrs.href) then
    return
  end
  local date = first(order.html, { ".historic-cell--date", "[class*='date']" })
  local ref = first(order.html, { ".historic-cell--ref", "[class*='ref']" })
  local detail = fyde.http.post_form(absolute(SECURE, (link.attrs.href:gsub("#.*$", ""))), {}, XHR)
  local pdf = fyde.html.select(detail.body, ".o-btn--pdf")[1]
  if pdf and pdf.attrs.href then
    local d, m, y = (date and date.text or ""):match("(%d+)/(%d+)/(%d+)")
    save_pdf(absolute(SECURE, pdf.attrs.href), (y and (y .. "-" .. m .. "-" .. d) or "commande") .. "_Materiel.net_" .. sanitize(ref and ref.text or "") .. ".pdf", {
      name = "Facture Materiel.net " .. (date and trim(date.text) or ""),
      -- The order's date and number: the site states no other for its invoice.
      issued_on = y and helpers.iso_date(d .. "/" .. m .. "/" .. y) or nil,
      attributes = {
        issuer = helpers.string_value("Materiel.net"),
        reference = ref and helpers.string_value(trim(ref.text)) or nil,
      },
    })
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
      -- The `/form/submit_login` answer looked fine but no session came of it: try woob's
      -- secure.materiel.net form before giving up.
      fyde.log.warn("orders not reachable after /form/submit_login; trying the secure.materiel.net login form")
      if secure_login(params) then
        list = periods()
      end
    end
    if not list then
      -- No Identity/Customer cookies: the original implementation's LOGIN_FAILED case.
      fail(INVALID_CREDENTIALS, "orders not reachable after login")
    end
  end

  fyde.progress.step("downloading_documents")
  for _, period in ipairs(list) do
    local page = fyde.http.post_form(SECURE .. "/Orders/PartialCompletedOrdersHeader", period_form(period), XHR)
    local orders = fyde.html.select(page.body, "div.historic-table")
    if #orders == 0 then
      orders = fyde.html.select(page.body, "div.historic")
    end
    for _, order in ipairs(orders) do
      save_order(order)
    end
  end
  fyde.progress.step("done")
end

return M
