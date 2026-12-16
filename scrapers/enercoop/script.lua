-- Scraper for Enercoop's customer area (mon-espace.enercoop.fr), the cooperative green
-- electricity supplier: downloads the bills.
--
-- A Rails/Devise
-- login - `/clients/sign_in`'s `#new_ecppp_client` form (authenticity_token,
-- `ecppp_client[email]`, `ecppp_client[password]`, `ecppp_client[remember_me]`). The original implementation
-- treated any non-200 answer as LOGIN_FAILED; Devise also re-renders the form with a flash
-- message on bad credentials, which is checked too. Bills: `/factures` has one link per year
-- (`div.dropdown.dropdown-top a`); each year page has `.table-line-collapse > .row` rows reading
-- "<year> - <month>Réf. Facture<ref>Total TTC<amount>", the PDF being
-- `/invoice/<ref>/pdf?invoice_type=factures`. Unverified (see README.md).
--
-- UNCONFIRMED, ported from woob's enercoop module (2026-12-15, pages.py `BillsPage`), never run
-- live: `/factures` itself lists a year's bills (it was only used for its year links), and each
-- year page links the previous one (`a[title="Année précédente"]`), now followed too; a bill is
-- a `#facture-table .js-accordion-container` whose own PDF link (`a[href*='pdf']`) is preferred
-- over the built URL, and whose row columns (2nd: reference, 3rd: amount "12,34", 4th:
-- "dd/mm/yyyy" date) are read when the row text doesn't match the pattern above.

local M = {}

local BASE = "https://mon-espace.enercoop.fr"
local LOGIN_URL = BASE .. "/clients/sign_in"
local BILLS_URL = BASE .. "/factures"
local LOGIN_FORM = "#new_ecppp_client"
local MAX_PAGES = 30 -- bounds the year pages followed, in case "Année précédente" loops
local MONTHS = { "janvier", "f\195\169vrier", "mars", "avril", "mai", "juin", "juillet", "ao\195\187t", "septembre", "octobre", "novembre", "d\195\169cembre" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local absolute = helpers.absolute
local submit_form = helpers.submit_form
local has = helpers.has
local save_pdf = helpers.save_pdf

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_URL)
  if not has(page, LOGIN_FORM) then
    error("Enercoop login form not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = submit_form(page, LOGIN_FORM, {
    ["ecppp_client[email]"] = params.username,
    ["ecppp_client[password]"] = params.password,
    ["ecppp_client[remember_me]"] = "true",
    commit = "Se connecter",
  })
  if resp.status ~= 200 or has(resp, LOGIN_FORM) then
    fail(INVALID_CREDENTIALS, "HTTP " .. resp.status)
  end
end

local function month_number(month)
  for i, name in ipairs(MONTHS) do
    if name == month then
      return i
    end
  end
  return 0
end

-- Saves the bills listed on one year page of `/factures`.
local function save_bills(page)
  local bills = fyde.html.select(page.body, "#facture-table .js-accordion-container")
  if #bills == 0 then
    bills = fyde.html.select(page.body, "div.table-line.table-line-collapse.js-accordion-trigger")
  end
  for _, bill in ipairs(bills) do
    local line = fyde.html.select(bill.html, ".table-line")[1]
    local row = fyde.html.select(bill.html, "div.table-line > div.row")[1] or (line and fyde.html.select(line.html, ".table-line > div")[1])
    local text = (row and row.text or bill.text):gsub("%s+", "")
    local year, month, ref, amount = text:match("^(%d%d%d%d)%-(.-)R\195\169f%.Facture([%u%d%-]*)TotalTTC([%d,]*)")
    local filename, name
    if ref and ref ~= "" then
      filename = string.format("%s%02d_enercoop_%s.pdf", year, month_number(month), ref)
      name = "Facture Enercoop " .. month .. " " .. year .. " (" .. amount .. " €)"
    elseif line then
      -- woob's columns (`./div[has-class("table-line")]/div/div[n]`): 2nd the reference (after
      -- its "Réf. Facture" label), 3rd the amount, 4th the date.
      local cols = fyde.html.select(line.html, ".table-line > div > div")
      ref = cols[2] and cols[2].text:gsub("R\195\169f%.%s*Facture", ""):match("[%w%-]+")
      amount = cols[3] and cols[3].text:match("%d+,%d+")
      local date = cols[4] and cols[4].text:match("%d+/%d+/%d+")
      if ref and date then
        local d, m, y = date:match("(%d+)/(%d+)/(%d+)")
        filename = string.format("%s%02d%02d_enercoop_%s.pdf", y, tonumber(m), tonumber(d), ref)
        name = "Facture Enercoop " .. date .. (amount and (" (" .. amount .. " €)") or "")
      end
    end
    if filename then
      local link = fyde.html.select(bill.html, "a[href*='pdf']")[1]
      local url = link and absolute(page.url, link.attrs.href) or (BASE .. "/invoice/" .. ref .. "/pdf?invoice_type=factures")
      save_pdf(url, filename, {
        name = name,
        attributes = {
          issuer = helpers.string_value("Enercoop"),
          reference = helpers.string_value(ref),
          total_amount = amount and helpers.amount(amount) or nil,
        },
      })
    end
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(BILLS_URL)
  if has(page, "a[href*='sign_out'], div.dropdown.dropdown-top") then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
    page = fyde.http.get(BILLS_URL)
  end

  fyde.progress.step("downloading_documents")
  -- `/factures` itself, its year links, and every "Année précédente" link found on the way.
  local queue, seen = { page }, { [page.url] = true }
  for _, year_link in ipairs(fyde.html.select(page.body, "div.dropdown.dropdown-top a[href]")) do
    local url = absolute(page.url, year_link.attrs.href)
    if not seen[url] then
      seen[url] = true
      queue[#queue + 1] = url
    end
  end
  local i = 1
  while queue[i] and i <= MAX_PAGES do
    local year_page = queue[i]
    if type(year_page) == "string" then
      year_page = fyde.http.get(year_page)
    end
    save_bills(year_page)
    local previous = fyde.html.select(year_page.body, "a[title='Ann\195\169e pr\195\169c\195\169dente'][href]")[1]
    if previous then
      local url = absolute(year_page.url, previous.attrs.href)
      if not seen[url] then
        seen[url] = true
        queue[#queue + 1] = url
      end
    end
    i = i + 1
  end
  fyde.progress.step("done")
end

return M
