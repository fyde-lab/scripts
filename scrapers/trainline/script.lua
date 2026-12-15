-- Scraper for Trainline (thetrainline.com): downloads the expense receipts of completed bookings.
--
-- The old JSON API (`api/v5_1/account/signin`, `api/v5_1/pnrs`, token in an `Authorization`
-- header) is gone: both answer HTTP 404 (seen in a run report and with a plain GET). The login
-- is now the `/my-account/login` SPA (its bundle `common-pages-LoginPage.*.chunk.js`), which
-- talks to a cookie-based login service, read from its JS bundles:
-- - `POST /login-service/api/login` with JSON `{"email", "password"}`: any 2xx is a success
--   (the session lives in cookies), HTTP 403 is "badCredentials", anything else a server error.
--   DataDome (`dd.thetrainline.com/tags.js`) also answers 403, with a captcha-delivery.com body:
--   that one is reported as a block, not as bad credentials.
-- - `GET /login-service/v6/user`: HTTP 204 when logged out (seen live), the user as JSON (a
--   string `email`, a numeric `id`) when logged in: the session check.
-- None of this has been run against the live site yet (no runner binary at hand when it was
-- written), nor with a real account.
--
-- Ported from woob's trainline module (2026-12-15, all unconfirmed): it signs in through the
-- same `/login-service/api/login`, and also takes an HTTP 400 (or 403) whose JSON `message`
-- mentions `invalid_grant` as bad credentials (browser.py `do_login`). Documents
-- (pages.py `DocumentsPage`): `GET /my-account/api/bookings/past` lists bookings under
-- `pastBookings.results`, each with an `order` (`id`, `state`, `orderDate`) and a `booking`
-- (`origin`, `destination`); only orders whose state contains `COMPLETE` are kept, Ouigo ones
-- show up twice (deduplicated by order id), and each order's receipt is
-- `/fr/my-account/order/<order id>/expense-receipt` (whether it's a PDF isn't known: anything
-- else is skipped by `save_pdf`, with its content type logged). woob lists no pagination.
-- (The `/my-account/bookings/past` page's own bundle also downloads VAT invoices from
-- `/my-account/api/vat-invoice/orders/<orderId>/products/<productId>/documents/<documentId>`,
-- where the product/document ids come from isn't known: not used.)
-- Not ported: woob's Akamai `sensor_data` replay (a canned payload; the site is now behind
-- DataDome, which no replay gets through).

local M = {}

local BASE = "https://www.thetrainline.com"
local LOGIN_PAGE_URL = BASE .. "/fr/my-account/login"
local LOGIN_URL = BASE .. "/login-service/api/login"
local USER_URL = BASE .. "/login-service/v6/user"
local BOOKINGS_URL = BASE .. "/my-account/api/bookings/past"
local JSON = { Accept = "application/json" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local json_or_nil = helpers.json_or_nil
local contains = helpers.contains
local trim = helpers.trim
local save_pdf = helpers.save_pdf

local function blocked(body)
  local text = tostring(body or "")
  return text:find("captcha-delivery.com", 1, true) or text:lower():find("datadome", 1, true)
end

local function current_user()
  local resp = fyde.http.get(USER_URL, JSON)
  local user = resp.status == 200 and json_or_nil(resp.body)
  if user and type(user.email) == "string" then
    return user
  end
  return nil
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_PAGE_URL)
  if blocked(page.body) then
    error("Trainline's login page is behind a DataDome challenge (HTTP " .. page.status .. ")")
  end
  if page.status ~= 200 or not tostring(page.body):find("LoginPage", 1, true) then
    error("Trainline login page not found (HTTP " .. page.status .. " from " .. LOGIN_PAGE_URL .. ")")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = fyde.http.post_json(LOGIN_URL, { email = params.username, password = params.password }, JSON)
  if blocked(resp.body) then
    error("Trainline sign-in was blocked by DataDome (HTTP " .. resp.status .. ")")
  end
  if resp.status == 403 then
    fail(INVALID_CREDENTIALS)
  end
  -- woob (browser.py) also reads a 400 whose JSON `message` mentions `invalid_grant` as bad
  -- credentials.
  local answer = json_or_nil(resp.body)
  if resp.status == 400 and type(answer) == "table" and contains(tostring(answer.message), "invalid_grant") then
    fail(INVALID_CREDENTIALS, answer.message)
  end
  if resp.status < 200 or resp.status >= 300 then
    error("Trainline sign-in answered HTTP " .. resp.status .. " from " .. LOGIN_URL)
  end
  local user = current_user()
  if not user then
    error("Trainline sign-in succeeded but " .. USER_URL .. " shows no signed-in user")
  end
  return user
end

-- woob's `DocumentsPage`: every past booking, under `pastBookings.results`.
local function list_bookings()
  local resp = fyde.http.get(BOOKINGS_URL, JSON)
  if blocked(resp.body) then
    error("Trainline's bookings listing was blocked by DataDome (HTTP " .. resp.status .. ")")
  end
  local data = resp.status == 200 and json_or_nil(resp.body)
  local results = type(data) == "table" and type(data.pastBookings) == "table" and data.pastBookings.results
  if type(results) ~= "table" then
    error("no past bookings in Trainline's answer (HTTP " .. resp.status .. " from " .. BOOKINGS_URL .. ")")
  end
  return results
end

local function text(value)
  return type(value) == "string" and trim(value) or ""
end

function M.run(params)
  fyde.progress.step("checking_session")
  if current_user() then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("listing_documents")
  local bookings = list_bookings()
  fyde.progress.step("downloading_documents")
  local seen = {}
  for _, entry in ipairs(bookings) do
    local order = type(entry.order) == "table" and entry.order or {}
    local booking = type(entry.booking) == "table" and entry.booking or {}
    local id = order.id ~= nil and tostring(order.id) or ""
    if id ~= "" and not seen[id] and contains(tostring(order.state), "COMPLETE") then
      seen[id] = true
      local route = text(booking.origin)
      if text(booking.destination) ~= "" then
        route = trim(route .. " - " .. text(booking.destination))
      end
      local label = trim(route .. " " .. text(order.orderDate):sub(1, 10))
      save_pdf(BASE .. "/fr/my-account/order/" .. helpers.url_encode(id) .. "/expense-receipt",
        "trainline-" .. id .. ".pdf", { name = "Justificatif Trainline " .. (label ~= "" and label or id) })
    end
  end
  fyde.progress.step("done")
end

return M
