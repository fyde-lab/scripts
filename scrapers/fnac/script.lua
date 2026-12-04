-- Scraper for Fnac (fnac.com), the retailer: downloads order invoices.
--
-- The original implementation's login needed the
-- value of the `authorize_request_identifier` cookie set by the OAuth redirect of
-- `secure.fnac.com/identity/gateway/signin` (posted with email/password to
-- `identity/server/api/v1/login`; any failure = LOGIN_FAILED). fyde.http can't read cookie
-- values, so the login goes through `fyde.browser` on that same signin page instead. A session
-- is valid when `MyAccount/Order/GetOrders` answers without redirecting to the login. Orders:
-- `GetOrders?DateRangeType=<3..6>&OrderType=0`, one `.ma-Order` per order (section
-- `data-order-id`, date in `.ma-OrderTop>div>div>span:nth-child(1)`) whose invoice URL is
-- inside a `javascript:...('https...')` `.ma-OrderDetails-Link`. Those are downloaded with
-- fyde.http, which only gets the browser's cookies from the next run on - so right after a
-- browser login the documents come on the following run. Unverified (see README.md).

local M = {}

local SIGNIN_URL = "https://secure.fnac.com/identity/gateway/signin"
local ORDERS_URL = "https://secure.fnac.com/MyAccount/Order/GetOrders?OrderType=0&DateRangeType="
local BAD_CREDENTIALS = { "adresse e-mail ou mot de passe incorrect", "identifiants incorrects", "mot de passe incorrect", "incorrect" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local trim = helpers.trim
local sanitize = helpers.sanitize
local has = helpers.has
local save_pdf = helpers.save_pdf
local sleep = helpers.sleep
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local fill_first = helpers.fill_first
local click_first = helpers.click_first

-- FIX_CHECK 1: what does a page look like (antibot stub, form in an iframe, other markup)?
local function fix_check_page(label, html)
  html = html or ""
  local count = function(selector)
    return tostring(#(fyde.html.select(html, selector) or {}))
  end
  local title = fyde.html.select(html, "title")[1]
  fyde.log.info("FIX_CHECK 1: " .. label .. " html length = " .. tostring(#html)
    .. ", title = " .. (title and trim(title.text or "") or "?")
    .. ", captcha-delivery = " .. tostring(html:find("captcha-delivery", 1, true) ~= nil)
    .. ", 'Access Denied' = " .. tostring(html:find("Access Denied", 1, true) ~= nil))
  fyde.log.info("FIX_CHECK 1: " .. label .. " counts: form = " .. count("form") .. ", input = " .. count("input")
    .. ", input[type='email'] = " .. count("input[type='email']") .. ", input[name='email'] = " .. count("input[name='email']")
    .. ", input[autocomplete='username'] = " .. count("input[autocomplete='username']")
    .. ", input[type='text'] = " .. count("input[type='text']") .. ", input[type='password'] = " .. count("input[type='password']")
    .. ", button[type='submit'] = " .. count("button[type='submit']") .. ", iframe = " .. count("iframe"))
  for i, frame in ipairs(fyde.html.select(html, "iframe") or {}) do
    if i > 5 then break end
    fyde.log.info("FIX_CHECK 1: " .. label .. " iframe " .. i .. " src = " .. tostring(frame.attrs.src or "?"))
  end
  local srcs = {}
  for i, script in ipairs(fyde.html.select(html, "script[src]") or {}) do
    if i > 15 then break end
    srcs[#srcs + 1] = tostring(script.attrs.src)
  end
  fyde.log.info("FIX_CHECK 1: " .. label .. " script srcs = " .. table.concat(srcs, " | "))
  local body = fyde.html.select(html, "body")[1]
  fyde.log.info("FIX_CHECK 1: " .. label .. " body = " .. ((body and body.html) or html):sub(1, 4000))
end

local function logged_in_http()
  local page = fyde.http.get(ORDERS_URL .. "2")
  -- FIX_CHECK 1: the session check got a 403: DataDome/Akamai stub, or Fnac's own page?
  fyde.log.info("FIX_CHECK 1: session check status = " .. tostring(page.status) .. ", url = " .. tostring(page.url))
  if page.status ~= 200 then
    fix_check_page("session check", page.body)
  end
  return page.status == 200 and page.url:find("GetOrders", 1, true) ~= nil and not has(page, "input[type='password']")
end

-- Fnac (like Darty) is behind DataDome, which answers the webview with its stub page (an inline
-- `var dd={'rt':'i', ..., 'host':'geo.captcha-delivery.com'}` loading a "Device Check"
-- interstitial from that host - hence it in manifest.json's `allowed_domains`) instead of the
-- page. Seen live from the home page on, the interstitial never clears in this webview (still
-- there after a minute), and once its iframe has loaded the page may stop answering `html()`
-- (it then reads back as ""). The script never touches the challenge: when it can see it, it
-- gives a human `CAPTCHA_TIMEOUT_MS` to get past it in a `--visible` window; otherwise it fails
-- with an explicit DataDome error.
local CAPTCHA_TIMEOUT_MS = 120000

local function datadome_shown()
  return page_html():find("captcha-delivery.com", 1, true) ~= nil
end

local function wait_past_datadome(states, timeout_ms)
  local waited = 0
  repeat
    local state = wait_state(states, 1000)
    if state then
      return state
    end
    if datadome_shown() then
      fyde.progress.step("waiting_for_captcha")
      fyde.log.warn("DataDome captcha shown; it must be solved by hand in the browser window (--visible)")
      state = wait_state(states, CAPTCHA_TIMEOUT_MS)
      if not state then
        error("Fnac is blocked by a DataDome captcha - run with --visible and solve it in the browser window")
      end
      return state
    end
    waited = waited + 1000
  until waited >= timeout_ms
  return nil
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.browser:open(SIGNIN_URL)
  sleep(1500)
  if wait_past_datadome({ { "login", selector = "input[type='password'], input[type='email']" } }, 30000) ~= "login" then
    -- FIX_CHECK 1: v3 timed out here with neither the form nor DataDome's marker: what is shown?
    fix_check_page("signin page", page_html())
    if datadome_shown() or page_html() == "" then
      error("Fnac's sign-in page never showed its form: blocked by DataDome's device check (geo.captcha-delivery.com)")
    end
    error("Fnac login form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  -- FIX_CHECK 1: one step ahead - the login form's markup, for the fill/submit selectors.
  local form = fyde.html.select(page_html(), "form")[1]
  fyde.log.info("FIX_CHECK 1: first form = " .. ((form and form.html) or "none"):sub(1, 4000))
  fill_first({ "input[type='email']", "input[name='email']" }, params.username)
  if not present("input[type='password']") then
    click_first({ "button[type='submit']" })
    wait_state({ { "password", selector = "input[type='password']" } }, 20000)
  end
  fyde.browser:fill("input[type='password']", params.password)
  click_first({ "button[type='submit']" })
  local state = wait_state({ { "bad", text = BAD_CREDENTIALS }, { "done", text = { "Mon compte", "Mes commandes", "Bonjour" } } }, 30000)
  if state == "bad" or (state == nil and present("input[type='password']")) then
    fail(INVALID_CREDENTIALS)
  elseif state == nil then
    error("Fnac login did not complete - page says: " .. page_text():sub(1, 300))
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  if logged_in_http() then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("downloading_documents")
  for range = 3, 6 do
    local page = fyde.http.get(ORDERS_URL .. range)
    for _, order in ipairs(fyde.html.select(page.body, ".ma-Order")) do
      local link = fyde.html.select(order.html, ".ma-OrderDetails-Link[href^='javascript']")[1]
      local url = link and (link.attrs.href or ""):match("(https.*)'%)$")
      if url then
        local date = fyde.html.select(order.html, ".ma-OrderTop>div>div>span:nth-child(1)")[1]
        date = date and trim(date.text) or ""
        save_pdf(url, sanitize(date) .. "_Fnac_" .. (order.attrs["data-order-id"] or "commande") .. ".pdf", {
          name = "Facture Fnac " .. date,
        })
      end
    end
  end
  fyde.progress.step("done")
end

return M
