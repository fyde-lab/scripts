-- Scraper for Trainline (thetrainline.com): login only for now, documents not ported yet.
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
-- Documents: bookings are listed by the authenticated `/my-account/bookings/past` page (not
-- visible without an account); its bundle downloads VAT invoices from
-- `/my-account/api/vat-invoice/orders/<orderId>/products/<productId>/documents/<documentId>`,
-- but where those ids come from isn't known - not ported: a successful login stops with an
-- explicit error. See README.md.

local M = {}

local BASE = "https://www.thetrainline.com"
local LOGIN_PAGE_URL = BASE .. "/fr/my-account/login"
local LOGIN_URL = BASE .. "/login-service/api/login"
local USER_URL = BASE .. "/login-service/v6/user"
local JSON = { Accept = "application/json" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local json_or_nil = helpers.json_or_nil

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
  if resp.status < 200 or resp.status >= 300 then
    error("Trainline sign-in answered HTTP " .. resp.status .. " from " .. LOGIN_URL)
  end
  local user = current_user()
  if not user then
    error("Trainline sign-in succeeded but " .. USER_URL .. " shows no signed-in user")
  end
  return user
end

function M.run(params)
  fyde.progress.step("checking_session")
  if current_user() then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end
  error("signed in to Trainline, but its bookings/documents API isn't ported yet - see this "
    .. "script's header comment", 0)
end

return M
