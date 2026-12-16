-- Proton (https://proton.me): the invoices of a Proton account's subscription (Proton Mail,
-- Pass, VPN, Drive, Unlimited...).
--
-- Login: fyde.browser. It's Proton's SRP exchange (bcrypt + 2048-bit modular arithmetic run by
-- the page's JS, plus the `challenge/v4` anti-abuse payload), which can't be replayed as plain
-- HTTP: username + password on account.proton.me/login, then a TOTP code (`#totp`, six boxes
-- that split a pasted code) when two-factor authentication is on. The webview is incognito and
-- Proton keeps its web session in localStorage, so a browser login never survives to the next
-- run.
--
-- Later runs: plain HTTP on Proton's API, which needs an `x-pm-uid` header next to the
-- `AUTH-<uid>` cookie (401 without it). The uid only lives in localStorage and in that cookie's
-- *name*, neither readable here, but Proton Mail's inbox puts it in its sender-logo URLs
-- (`/api/core/v4/images/logo?...&UID=<uid>`): after a browser login the script opens the inbox
-- once and keeps the mail session's uid in fyde.session. Access tokens last 30 minutes, so each
-- run first refreshes it (`POST /api/auth/refresh`, the refresh token being a cookie).
--
-- Documents: `GET /api/payments/v5/invoices` (JSON list) and `/api/payments/v5/invoices/<id>`
-- (the PDF). On a browser-login run, the browser's cookies only reach fyde.http after the run,
-- so that run downloads them through the billing page's own "Download" action instead.
--
-- Confirmed from a HAR capture: field ids, the invoice table's `data-testid`s, the API calls.
-- Not confirmed: an inbox without any sender logo (no uid: every run then logs in with the
-- browser), credit notes (not fetched), the browser path past the table's first 10 invoices.
local M = {}

local helpers = fyde.helpers
local fail = helpers.fail

local BASE = "https://account.proton.me"
local MAIL = "https://mail.proton.me"
local API = MAIL .. "/api"
local APP_VERSION = "web-mail@5.0.142.3"
local PAGE_SIZE = 50

local LOGGED_IN = 'a[href*="/u/"]'
local LOGIN_FORM = "#username"
local INVOICE_ROW_MARKER = '[data-testid="invoice-amount"]'
local ROW_ACTIONS = '[data-testid="dropdownActions:dropdown"]'
local DOWNLOAD_ACTION = '[data-testid="downloadInvoice"]'
local INVOICE_TABLE = 'table:has([data-testid="invoice-amount"])'

-- Proton words some of them server-side, in the page's language ("Cette adresse e-mail
-- n'existe pas." for an unknown account).
local BAD_CREDENTIALS = {
  "Incorrect login credentials",
  "identifiants de connexion ne sont pas corrects",
  "does not exist",
  "doesn't exist",
  "n'existe pas",
  "n’existe pas",
  "Incorrect password",
  "Mot de passe incorrect",
}
local BAD_CODE = {
  "Incorrect code",
  "Invalid code",
  "Incorrect login credentials",
  "identifiants de connexion ne sont pas corrects",
  "Code incorrect",
  "Code invalide",
}
local HUMAN_VERIFICATION = { "Human verification", "Vérification que vous n'êtes pas un robot" }

local MONTHS = {
  "janvier",
  "février",
  "mars",
  "avril",
  "mai",
  "juin",
  "juillet",
  "août",
  "septembre",
  "octobre",
  "novembre",
  "décembre",
}

-- "22 mars 2026" for a Unix timestamp (UTC; the sandbox has no `os.date`).
local function format_date(epoch)
  local z = math.tointeger(epoch // 86400) + 719468
  local era = z // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local day = doy - (153 * mp + 2) // 5 + 1
  local month = mp < 10 and mp + 3 or mp - 9
  local year = yoe + era * 400 + (month <= 2 and 1 or 0)
  return string.format("%d %s %d", day, MONTHS[month], year)
end

-- Invoices billed by Proton's newer billing system (`IsExternal`) are under v5, older ones
-- under v4 (as the web app does).
local function invoice_url(id, external)
  return API .. "/payments/" .. (external and "v5" or "v4") .. "/invoices/" .. id
end

-- The browser path doesn't know which API version an invoice is under: it checks both URLs,
-- and marks both once saved, so the plain-HTTP runs skip it either way.
local function invoice_saved(id)
  return helpers.already_saved(invoice_url(id, true)) or helpers.already_saved(invoice_url(id, false))
end

local function invoice_title(date, id)
  if date and date ~= "" then
    return "Facture Proton du " .. date
  end
  return "Facture Proton n° " .. id
end

-- ---------------------------------------------------------------------------------------------
-- Plain HTTP, with the mail session's uid kept from a previous run
-- ---------------------------------------------------------------------------------------------

local function api_headers()
  return {
    ["x-pm-uid"] = fyde.session.uid,
    ["x-pm-appversion"] = APP_VERSION,
    Accept = "application/vnd.protonmail.v1+json",
  }
end

local function api_session_ok()
  local resp = fyde.http.get(API .. "/core/v4/users", api_headers())
  return resp.status == 200
end

-- Whether the saved session still works (refreshing its access token if it expired).
local function restore_http_session()
  if not fyde.session.uid then
    return false
  end
  if api_session_ok() then
    return true
  end
  local refreshed = fyde.http.post_json(API .. "/auth/refresh", {
    ResponseType = "token",
    GrantType = "refresh_token",
    RedirectURI = "https://protonmail.com",
  }, api_headers())
  if refreshed.status == 200 and api_session_ok() then
    return true
  end
  fyde.log.info("the saved Proton session is no longer valid (refresh status " .. refreshed.status .. ")")
  fyde.session.uid = nil
  return false
end

local function download_invoices_http()
  fyde.progress.step("listing_documents")
  local invoices = {}
  local page = 0
  while true do
    local url = API .. "/payments/v5/invoices?Page=" .. page .. "&PageSize=" .. PAGE_SIZE .. "&Owner=0&Document=invoice"
    local resp = fyde.http.get(url, api_headers())
    local data = helpers.json_or_nil(resp.body)
    if resp.status ~= 200 or type(data) ~= "table" or type(data.Invoices) ~= "table" then
      error("listing the invoices failed (status " .. resp.status .. ")")
    end
    for _, invoice in ipairs(data.Invoices) do
      table.insert(invoices, invoice)
    end
    if #data.Invoices < PAGE_SIZE or #invoices >= (data.Total or 0) then
      break
    end
    page = page + 1
  end
  fyde.log.info(string.format("%d invoice(s) on the account", #invoices))

  fyde.progress.step("downloading_documents")
  for n, invoice in ipairs(invoices) do
    fyde.progress.update(n - 1, #invoices)
    local id = tostring(invoice.ID)
    local date = invoice.CreateTime and format_date(invoice.CreateTime)
    helpers.save_pdf(invoice_url(id, invoice.IsExternal), "Proton_Invoice_" .. id .. ".pdf", {
      name = invoice_title(date, id),
      issued_on = date and helpers.iso_date(date) or nil,
      attributes = {
        issuer = helpers.string_value("Proton"),
        -- The API's `Amount` is in cents of `Currency`.
        total_amount = type(invoice.Currency) == "string" and helpers.minor_amount(invoice.Amount, invoice.Currency) or nil,
      },
    }, api_headers())
  end
  fyde.progress.update(#invoices, #invoices)
end

-- ---------------------------------------------------------------------------------------------
-- Browser login
-- ---------------------------------------------------------------------------------------------

-- The local session id in the logged-in app's links (`/u/<id>/...`, relative or absolute).
local function local_id()
  return helpers.page_html():match('href="[^"]-/u/(%d+)/')
end

-- Logs what the page shows, for a wait that ended in no known state.
local function describe_page(context)
  local html = helpers.page_html()
  local hrefs = {}
  for _, link in ipairs(fyde.html.select(html, "a[href]")) do
    if #hrefs < 25 then
      table.insert(hrefs, link.attrs.href)
    end
  end
  local body = fyde.html.select(html:gsub("<style.-</style>", ""):gsub("<script.-</script>", ""), "body")[1]
  fyde.log.debug(context .. " | text: " .. (body and body.text or ""):gsub("%s+", " "):sub(1, 1500))
  fyde.log.debug(context .. " | links: " .. table.concat(hrefs, " "))
end

local function submit()
  helpers.click_first({ 'button[type="submit"]' })
end

local function wait_after_login(timeout_ms)
  return helpers.wait_state({
    { "logged_in", selector = LOGGED_IN },
    { "totp", selector = "#totp" },
    { "mailbox_password", selector = "#mailboxPassword" },
    { "invalid", text = BAD_CREDENTIALS },
    { "captcha", text = HUMAN_VERIFICATION },
  }, timeout_ms)
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.browser:fill(LOGIN_FORM, params.username)
  if not helpers.present("#password") then
    -- A username-first variant of the form: the password field comes after a first submit.
    submit()
    if helpers.wait_state({ { "password", selector = "#password" } }, 15000) == nil then
      error("the password field never appeared after submitting the username")
    end
  end
  fyde.browser:fill("#password", params.password)
  submit()

  local state = wait_after_login(45000)
  if state == "captcha" then
    -- Proton's human verification can't be solved unattended; give a visible window time.
    fyde.progress.step("waiting_for_captcha")
    fyde.log.warn("Proton asked for a human verification")
    repeat
      state = wait_after_login(300000)
    until state ~= "captcha"
  end
  if state == "invalid" then
    fail(helpers.INVALID_CREDENTIALS, "Proton rejected the username or password")
  end
  if state == "mailbox_password" then
    error("this account uses a second (mailbox) password, which is not supported")
  end
  if state == "totp" then
    fyde.progress.step("waiting_for_verification_code")
    local code = helpers.ask_code("Code de votre application d'authentification Proton (6 chiffres)")
    fyde.browser:fill("#totp", code)
    -- The six-box input may auto-submit once full; a submit click on a page that already left
    -- is harmless.
    pcall(submit)
    state = helpers.wait_state({
      { "logged_in", selector = LOGGED_IN },
      { "invalid", text = BAD_CODE },
    }, 45000)
    if state ~= "logged_in" then
      describe_page("after submitting the code (state: " .. tostring(state) .. ")")
      fail(helpers.MFA_FAILED, "Proton rejected the one-time code")
    end
  end
  if state ~= "logged_in" then
    describe_page("after the login")
    error("the login didn't reach the account dashboard (state: " .. tostring(state) .. ")")
  end
end

-- Polls until no row's actions menu is open (it closes itself after a click on an action).
local function wait_menu_closed()
  for _ = 1, 8 do
    if not helpers.present(DOWNLOAD_ACTION) then
      return true
    end
    helpers.sleep(250)
  end
  return false
end

local function open_billing(id)
  local state = helpers.open_and_wait(BASE .. "/u/" .. id .. "/mail/subscription#invoices", {
    { "rows", selector = INVOICE_ROW_MARKER },
    { "empty", text = { "You have no invoices", "Vous n'avez aucune facture" } },
  }, 45000)
  -- The empty-list notice can show while the list is still loading.
  if state == "empty" and helpers.wait_state({ { "rows", selector = INVOICE_ROW_MARKER } }, 15000) then
    state = "rows"
  end
  return state
end

local function download_invoices_browser(id)
  fyde.progress.step("listing_documents")
  local state = open_billing(id)
  if state == "empty" then
    describe_page("on the empty billing page")
    fyde.log.info("no invoices on this account")
    return
  end
  if state ~= "rows" then
    describe_page("on the billing page")
    error("the invoice table never showed up")
  end
  helpers.sleep(1000)

  -- Every invoice row carries an amount; they're the only rows of their table, in order. A
  -- `<tr>` parsed on its own loses its cells, so each row is re-wrapped in a table to read its
  -- first cell (the id). The page has other tables: the webview's selectors use `:has`.
  local html = helpers.page_html()
  local invoices = {}
  for _, row in ipairs(fyde.html.select(html, "tr")) do
    if helpers.has(row.html, INVOICE_ROW_MARKER) then
      local wrapped = "<table><tbody>" .. row.html .. "</tbody></table>"
      local cell = fyde.html.select(wrapped, "td")[1]
      local time = fyde.html.select(wrapped, "time")[1]
      table.insert(invoices, {
        row = INVOICE_TABLE .. " tbody > tr:nth-child(" .. (#invoices + 1) .. ") " .. ROW_ACTIONS,
        id = helpers.trim(cell and cell.text or ""):match("(%d+)"),
        date = helpers.trim(time and time.text or ""),
      })
    end
  end
  if #invoices == 0 then
    local at = html:find("invoice-amount", 1, true) or 1
    fyde.log.debug("invoice markup: " .. html:sub(math.max(1, at - 2500), at + 1500))
  end
  fyde.log.info(string.format("%d invoice(s) on the billing page", #invoices))

  fyde.progress.step("downloading_documents")
  local last_bytes
  for n, invoice in ipairs(invoices) do
    fyde.progress.update(n - 1, #invoices)
    if not invoice.id then
      fyde.log.warn("skipping invoice row " .. n .. ": no id in its first cell")
    elseif invoice_saved(invoice.id) then
      fyde.log.debug("skipping invoice " .. invoice.id .. ": already saved by a previous run")
    else
      local ok, err = pcall(function()
        -- The download action is looked up page-wide, so only this row's menu may be open.
        -- Proton leaves a used menu mounted (its closing animation never ends in a hidden
        -- webview): a fresh billing page gets rid of it.
        if not wait_menu_closed() then
          if open_billing(id) ~= "rows" then
            error("the billing page didn't come back")
          end
          helpers.sleep(1000)
        end
        fyde.browser:click(invoice.row)
        fyde.browser:wait_for(DOWNLOAD_ACTION, 10000)
        local bytes = fyde.browser:download(DOWNLOAD_ACTION, 60000)
        if type(bytes) ~= "string" or bytes:sub(1, 4) ~= "%PDF" then
          error("the download is not a PDF")
        end
        if bytes == last_bytes then
          error("got the previous invoice's PDF again")
        end
        last_bytes = bytes
        fyde.save_document("Proton_Invoice_" .. invoice.id .. ".pdf", bytes, {
          name = invoice_title(invoice.date, invoice.id),
          issued_on = helpers.iso_date(invoice.date),
          attributes = { issuer = helpers.string_value("Proton") },
        })
        helpers.mark_saved(invoice_url(invoice.id, true))
        helpers.mark_saved(invoice_url(invoice.id, false))
      end)
      if not ok then
        fyde.log.warn("could not download invoice " .. invoice.id .. ": " .. tostring(err))
      end
    end
  end
  fyde.progress.update(#invoices, #invoices)
end

-- Opens Proton Mail's inbox (forked from the account session) and keeps the mail session's uid
-- from its sender-logo URLs, so the next runs can use the API over plain HTTP.
local function capture_uid(id)
  fyde.browser:open(MAIL .. "/u/" .. id .. "/inbox")
  for _ = 1, 60 do
    local uid = helpers.page_html():match("[?&;]UID=(%w+)")
    if uid then
      fyde.session.uid = uid
      fyde.log.info("kept the mail session's id for the next runs")
      return
    end
    helpers.sleep(1000)
  end
  fyde.log.warn("no sender logo in the inbox to read the session id from: the next run logs in again")
end

function M.run(params)
  fyde.progress.step("checking_session")
  if restore_http_session() then
    fyde.log.info("ALREADY_LOGGED_IN")
    download_invoices_http()
    fyde.progress.step("done")
    return
  end

  local state = helpers.open_and_wait(BASE .. "/login", {
    { "logged_in", selector = LOGGED_IN },
    { "login", selector = LOGIN_FORM },
  }, 45000)
  if state == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  elseif state == "login" then
    fyde.log.info("LOGIN_PAGE_FOUND")
    login(params)
  else
    describe_page("on the session check")
    error("neither the login form nor the account dashboard showed up")
  end

  local id = local_id()
  if not id then
    describe_page("looking for the local session id")
    error("logged in, but found no /u/<id>/ link to the account's pages")
  end
  download_invoices_browser(id)
  local ok, err = pcall(capture_uid, id)
  if not ok then
    fyde.log.warn("could not open the inbox to keep the session: " .. tostring(err))
  end
  fyde.progress.step("done")
end

return M
