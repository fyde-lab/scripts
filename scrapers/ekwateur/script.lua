-- Scraper for ekWateur's customer area (mon-espace.ekwateur.fr), a green energy supplier:
-- downloads the bills, the other documents and the proof of residence ("justificatif de
-- domicile").
--
-- A Symfony login - `/se_connecter`
-- gives `_csrf_token`, then `/login_check` takes _username/_password/_mode=cXI4cE93PT0 (the
-- original implementation's own comment: "Why ? I don't know") and _csrf_token; the original implementation treated an HTTP
-- 500 as bad credentials (the login form being shown again is checked too). Bills: the rows
-- of `/mes_factures_et_acomptes` (date in the first cell, `td.table__body__price`, PDF in
-- `td.table__body__file > a`). The proof of residence is `/client/justificatif_de_domicile`.
-- Unverified (see README.md).
--
-- UNCONFIRMED, ported from woob's ekwateur module (2026-12-15, pages.py/browser.py), never run
-- live: the login form's other hidden inputs are posted along (woob submits the whole form);
-- `.menu__user__infos` also marks a logged-in page; the bills table is `#dataHistorique`, its
-- columns named by its header ("Date", "Type", "Montant", "Statut") and the PDF in the 5th
-- cell, a row's "Type" naming the document; `/documents` lists other documents in
-- `#otherDocuments` (Date, Type, PDF in the 3rd cell) plus a "CGV" link under
-- `.table__foot__adobe-reader__link`. Rows are now re-wrapped in a `<table>` before their cells
-- are read: a bare `<tr>` parses to nothing, so no bill could have been found before.

local M = {}

local BASE = "https://mon-espace.ekwateur.fr"
local LOGIN_URL = BASE .. "/se_connecter"
local BILLS_URL = BASE .. "/mes_factures_et_acomptes"
local DOCUMENTS_URL = BASE .. "/documents"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local trim = helpers.trim
local sanitize = helpers.sanitize
local absolute = helpers.absolute
local has = helpers.has
local save_pdf = helpers.save_pdf

-- The login form's own inputs (woob's LoginPage submits the whole form), from the form holding
-- `_csrf_token`.
local function login_form_fields(page)
  for _, form in ipairs(fyde.html.select(page.body, "form")) do
    if #fyde.html.select(form.html, "input[name='_csrf_token']") > 0 then
      local fields = {}
      for _, input in ipairs(fyde.html.select(form.html, "input[type='hidden'][name]")) do
        fields[input.attrs.name] = input.attrs.value or ""
      end
      return fields
    end
  end
  return {}
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_URL)
  local csrf = fyde.html.select(page.body, "input[name='_csrf_token']")[1]
  if not csrf then
    error("ekWateur login form not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local fields = login_form_fields(page)
  fields._username = params.username
  fields._password = params.password
  fields._mode = fields._mode or "cXI4cE93PT0"
  fields._csrf_token = csrf.attrs.value or ""
  local resp = fyde.http.post_form(BASE .. "/login_check", fields)
  if resp.status == 500 or has(resp, "input[name='_password']") then
    fail(INVALID_CREDENTIALS, "HTTP " .. resp.status)
  end
end

-- A lone <tr> parses to nothing outside a <table>: re-wraps it before reading its cells.
local function wrapped(row)
  return "<table><tbody>" .. row.html .. "</tbody></table>"
end

local function cells_of(row)
  return fyde.html.select(wrapped(row), "td")
end

-- Column index by lowercased header text ("date", "type", "montant", ...) of `table_selector`.
local function columns(body, table_selector)
  local index = {}
  for i, cell in ipairs(fyde.html.select(body, table_selector .. " thead td, " .. table_selector .. " thead th")) do
    index[trim(cell.text):lower()] = i
  end
  return index
end

local function cell_text(cells, i)
  return i and cells[i] and trim(cells[i].text) or ""
end

local function save_bills(page)
  local rows = fyde.html.select(page.body, "#dataHistorique tbody tr")
  if #rows == 0 then
    rows = fyde.html.select(page.body, "tr")
  end
  local col = columns(page.body, "#dataHistorique")
  for _, row in ipairs(rows) do
    local cells = cells_of(row)
    local link = fyde.html.select(wrapped(row), "td.table__body__file a[href]")[1]
    if not link and cells[5] then
      link = fyde.html.select(cells[5].html, "a[href]")[1]
    end
    if link and cells[1] then
      local date = cell_text(cells, col["date"] or 1)
      local kind = cell_text(cells, col["type"])
      if kind == "" then
        kind = "Facture"
      end
      save_pdf(absolute(BASE, trim(link.attrs.href)), sanitize(date) .. "_ekwateur.pdf", {
        name = kind .. " ekWateur " .. date,
        issued_on = helpers.iso_date(date),
        attributes = { issuer = helpers.string_value("ekWateur") },
      })
    end
  end
end

-- `/documents` (woob's DocumentsPage): `#otherDocuments` rows, then the CGV link.
local function save_other_documents()
  local page = fyde.http.get(DOCUMENTS_URL)
  local col = columns(page.body, "#otherDocuments")
  for _, row in ipairs(fyde.html.select(page.body, "#otherDocuments tbody tr")) do
    local cells = cells_of(row)
    local link = cells[3] and fyde.html.select(cells[3].html, "a[href]")[1]
    if link then
      local date = cell_text(cells, col["date"] or 1)
      local kind = cell_text(cells, col["type"] or 2)
      if kind == "" then
        kind = "Document"
      end
      save_pdf(absolute(page.url, trim(link.attrs.href)), sanitize(kind .. " " .. date) .. "_ekwateur.pdf", {
        name = kind .. " ekWateur " .. date,
        attributes = { issuer = helpers.string_value("ekWateur") },
      })
    end
  end
  for _, link in ipairs(fyde.html.select(page.body, ".table__foot__adobe-reader__link a[href]")) do
    local url = absolute(page.url, trim(link.attrs.href))
    if link.text:find("CGV", 1, true) then
      -- Only ekwateur.fr hosts are allowed: a CGV hosted elsewhere would fail the whole run.
      local host = url:match("^https?://([^/:]+)") or ""
      if host == "ekwateur.fr" or host:sub(-#".ekwateur.fr") == ".ekwateur.fr" then
        save_pdf(url, "CGV_ekwateur.pdf", {
          name = "Conditions générales de vente ekWateur",
          attributes = { issuer = helpers.string_value("ekWateur") },
        })
      else
        fyde.log.warn("skipping the CGV hosted outside ekwateur.fr: " .. url)
      end
    end
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(BILLS_URL)
  if has(page, "td.table__body__file, #dataHistorique, .menu__user__infos, a[href*='deconnexion'], a[href*='logout']") then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
    fyde.http.get(BASE)
    page = fyde.http.get(BILLS_URL)
  end

  fyde.progress.step("downloading_documents")
  save_bills(page)
  local ok, err = pcall(save_other_documents)
  if not ok then
    fyde.log.warn("could not fetch ekWateur's other documents: " .. tostring(err))
  end
  save_pdf(BASE .. "/client/justificatif_de_domicile", "attestation de contrat (justificatif de domicile).pdf", {
    name = "Justificatif de domicile ekWateur",
    attributes = { issuer = helpers.string_value("ekWateur") },
  }, nil, { refresh = true }) -- a fixed URL serving a certificate dated today: always re-fetch
  fyde.progress.step("done")
end

return M
