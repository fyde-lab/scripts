-- Scraper for Free's internet (Freebox) customer area (adsl.free.fr): downloads the monthly
-- bills.
--
-- Credentials are posted
-- to `subscribe.free.fr/login/do_login.pl` (login/pass), which redirects to the console with
-- `?id=...&idt=...` session parameters in the URL - no redirect, or one to an `error` page,
-- means LOGIN_FAILED. Bills are listed by
-- `adsl.free.fr/liste-factures.pl?<same parameters>` ("Session invalide" when they expired):
-- one `.pane li` per bill with its PDF link (`...&mois=YYYYMM&no_facture=<id>`); bills before
-- 2012 have no file. The session parameters are kept in fyde.session so the next run can
-- reuse them instead of logging in again. Unverified (see README.md).
--
-- Ported from woob's free module (browser.py/pages.py), unconfirmed by a live run:
--   - the login posts the page's own `#log_form` (hidden fields included; the bare
--     login/pass post stays as fallback);
--   - a refused login lands back on subscribe.free.fr/login, with `error=1` and a trailing
--     `$flink` that hides the message until the URL is reloaded without it; the message is in
--     `div.loginalert` ("... reeconnecter ..." is a site-side error, not a wrong password);
--   - `/accesgratuit/console/console.pl` is a signed-in account without any Freebox
--     subscription and `suivi.pl` a subscription still being processed: no bills, not a login
--     failure;
--   - a bill's label is its `.pane li`'s second `span` (month and year), used when its link
--     has no `mois=`;
--   - the subscription's contract documents (CGV...) are listed on `afficher-cgv.pl?<same
--     parameters>` as `div.monabo ul.no_arrow li:not([class]) a` PDF links.

local M = {}

local LOGIN_URL = "https://subscribe.free.fr/login/do_login.pl"
local LOGIN_PAGE = "https://subscribe.free.fr/login/"
local BILLS_URL = "https://adsl.free.fr/liste-factures.pl"
local CONTRACTS_URL = "https://adsl.free.fr/afficher-cgv.pl"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local contains = helpers.contains
local trim = helpers.trim
local sanitize = helpers.sanitize
local absolute = helpers.absolute
local has = helpers.has
local submit_form = helpers.submit_form
local save_pdf = helpers.save_pdf

local function bills_page()
  if not fyde.session.free_params then
    return nil
  end
  local page = fyde.http.get(BILLS_URL .. "?" .. fyde.session.free_params)
  if page.status ~= 200 or contains(page.body, "Session invalide") or not has(page, ".pane") then
    return nil
  end
  return page
end

-- woob's `do_login`: a refused login redirects back to the login page; with `error=1` and
-- `$flink` in its URL the message only shows once reloaded without `$flink`.
local function login_error(resp)
  local page = resp
  if resp.url:find("error=1", 1, true) and resp.url:find("$flink", 1, true) then
    local ok, reloaded = pcall(fyde.http.get, (resp.url:gsub("%$flink", "")))
    if ok then
      page = reloaded
    end
  end
  local alert = fyde.html.select(page.body or "", "div.loginalert")[1]
  return alert and trim(alert.text:gsub("%s+", " ")) or ""
end

-- Returns true when logged in with bills to fetch, false for an account with nothing to fetch.
local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_PAGE)
  if not has(page, "input[name='pass'], input[name='login']") then
    error("Free login form not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp
  if has(page, "form#log_form") then
    resp = submit_form(page, "form#log_form", { login = params.username, pass = params.password })
  else
    resp = fyde.http.post_form(LOGIN_URL, { login = params.username, pass = params.password })
  end
  if resp.url:find("subscribe.free.fr/login", 1, true) then
    local message = login_error(resp)
    if contains(message, "reeconnecter") then
      error("Free login failed on its side: " .. message)
    end
    fail(INVALID_CREDENTIALS, message ~= "" and message or ("redirected to " .. resp.url))
  end
  if resp.url:find("error", 1, true) then
    fail(INVALID_CREDENTIALS, "redirected to " .. resp.url)
  end
  if resp.url:find("/accesgratuit/console/console.pl", 1, true) then
    fyde.log.warn("signed in, but the account has no Freebox subscription (free access console): no bill to fetch")
    return false
  end
  if resp.url:find("/suivi.pl", 1, true) then
    fyde.log.warn("signed in, but the Freebox subscription is still being processed (suivi.pl): no bill to fetch yet")
    return false
  end
  local query = resp.url:match("%?(.*)$")
  if not query then
    fail(INVALID_CREDENTIALS, "redirected to " .. resp.url)
  end
  fyde.session.free_params = query
  return true
end

local function save_bills(page)
  for _, item in ipairs(fyde.html.select(page.body, ".pane li")) do
    local link = fyde.html.select(item.html, "a")[1]
    local href = link and link.attrs.href or ""
    local month = href:match("mois=(%d%d%d%d%d%d)")
    local id = href:match("no_facture=([^&]+)")
    local spans = fyde.html.select(item.html, "span")
    local label = spans[2] and trim(spans[2].text:gsub("%s+", " ")) or ""
    if month and tonumber(month:sub(1, 4)) > 2011 then
      save_pdf("https://adsl.free.fr/" .. href:gsub("^/", ""), month .. "_free.pdf", {
        name = "Facture Free " .. month:sub(5, 6) .. "/" .. month:sub(1, 4),
        attributes = {
          issuer = helpers.string_value("Free"),
          reference = helpers.string_value(id),
        },
      })
    elseif id and not month and label ~= "" then
      save_pdf(absolute(BILLS_URL, href), sanitize(label .. "_" .. id .. "_free") .. ".pdf", {
        name = "Facture Free " .. label,
        attributes = {
          issuer = helpers.string_value("Free"),
          reference = helpers.string_value(id),
        },
      })
    elseif id then
      fyde.log.info("bill " .. id .. " predates 2012 and has no file")
    end
  end
end

-- woob's `ContractPage`: the subscription's contract documents (CGV, ...), dated by the
-- section's `strong span.red`.
local function save_contracts()
  local page = fyde.http.get(CONTRACTS_URL .. "?" .. fyde.session.free_params)
  if page.status ~= 200 then
    fyde.log.info("contract documents page answered HTTP " .. page.status)
    return
  end
  for _, section in ipairs(fyde.html.select(page.body, "div.monabo")) do
    local date = fyde.html.select(section.html, "strong span.red")[1]
    date = date and trim(date.text) or ""
    for _, item in ipairs(fyde.html.select(section.html, "ul.no_arrow li:not([class])")) do
      local link = fyde.html.select(item.html, "a")[1]
      local href = link and link.attrs.href or ""
      local file = href:match("([^/?#]+)%.pdf")
      if file then
        local label = trim(item.text:gsub("%s+", " "))
        if label == "" then
          label = file
        end
        save_pdf(absolute(page.url, href), sanitize(file .. "_" .. date:gsub("/", "-") .. "_free") .. ".pdf", {
          name = "Free - " .. label .. (date ~= "" and " (" .. date .. ")" or ""),
        })
      end
    end
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = bills_page()
  if page then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    if not login(params) then
      fyde.progress.step("done")
      return
    end
    page = bills_page()
    if not page then
      error("logged in, but the bills page reports an invalid session")
    end
  end

  fyde.progress.step("downloading_documents")
  save_bills(page)
  local ok, err = pcall(save_contracts)
  if not ok then
    fyde.log.warn("could not fetch the contract documents: " .. tostring(err))
  end
  fyde.progress.step("done")
end

return M
