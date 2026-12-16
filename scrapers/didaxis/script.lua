-- Scraper for the "Eolys by Didaxis" employee portal (eolys.didaxis.fr).
--
-- Mirrors the reference Playwright script (doc-downloaders/scrapers/didaxis), but drives
-- everything over plain HTTP + HTML parsing instead of a real browser: login is a single POST
-- to the site's authentication endpoint, and each of the four document sections is a GET
-- whose `table#scroll` rows link to the site's readfile.php?file=<base64 path> downloads.
-- `fyde.http` runs no JS, so the DataTable's "show 100 rows" <select> and the year-tab
-- clicks from the browser-driven version aren't replayed - this script scrapes whatever the
-- section page renders server-side on first load (every row so far, 95 documents).
--
-- Names come only from each row's cells, read by column header, never from the PDFs (names
-- carry no contract/invoice number):
-- - payslips: "Période" (MM/YYYY);
-- - contracts: one row per contract (n°, "Dates", "Nature" CDD/CDI/"CDD - Avenant"), linking
--   up to four documents: the URSSAF's DPAE acknowledgement ("D.U.E"), the contract to sign,
--   the signed contract and the Pôle emploi employer certificate (covering the contract dates);
-- - bills: Didaxis's invoices to the client ("Nom du client", "Période");
-- - personal documents: "Intitulé" (the title, sometimes with a "du ... au ..." period).
-- The issuer is "Didaxis" throughout: the legal entity (Didaxis Expertise Construction, Novea
-- Technologies, Didaxis Technologies...) is only printed in the PDFs.
--
-- Every capability this script uses comes from the `fyde` host table, implemented by
-- fyde-sdk's scrapers domain (see ../sdk/src/domains/scrapers/host/*.rs):
-- fyde.log, fyde.http, fyde.html, fyde.progress, fyde.save_document, fyde.helpers.

local M = {}

local helpers = fyde.helpers
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved
local trim = helpers.trim
local sanitize = helpers.sanitize
local absolute = helpers.absolute

local BASE = "https://eolys.didaxis.fr"
local ISSUER = "Didaxis"

local MONTHS = {
  "janvier", "février", "mars", "avril", "mai", "juin",
  "juillet", "août", "septembre", "octobre", "novembre", "décembre",
}

--- The first `DD/MM/YYYY` date in `text`, as `YYYY-MM-DD` (nil if there's none).
local function iso_date(text)
  local day, month, year = text:match("(%d%d)/(%d%d)/(%d%d%d%d)")
  return day and string.format("%s-%s-%s", year, month, day)
end

--- `"01/04/2021 au 30/04/2023"` (anywhere in `text`) as two `YYYY-MM-DD` dates.
local function date_range(text)
  local from, to = text:match("(%d%d/%d%d/%d%d%d%d) au (%d%d/%d%d/%d%d%d%d)")
  if from then
    return iso_date(from), iso_date(to)
  end
end

--- "juin 2023" for a `YYYY-MM-DD` date.
local function month_label(iso)
  return MONTHS[tonumber(iso:sub(6, 7))] .. " " .. iso:sub(1, 4)
end

-- `period_start`/`period_end` attributes for `YYYY-MM-DD` dates (either may be nil).
local function period(from, to)
  return helpers.date_value(from), helpers.date_value(to)
end

-- `employment_contract_type`'s options (a select attribute), in the SDK's documented order.
local CONTRACT_TYPES = { "permanent", "fixed_term", "temp_work", "apprenticeship", "internship" }
local CONTRACT_TYPE_OF = { CDI = "permanent", CDD = "fixed_term" }

local function payslip_documents(row)
  local label = row["Période"].text
  local month, year = label:match("^(%d%d)/(%d%d%d%d)$")
  local period_start, period_end = helpers.month_period(year, month)
  if month then
    label = MONTHS[tonumber(month)] .. " " .. year
  end
  return {
    {
      href = row["Fichier"].href,
      name = "Bulletin de paie " .. ISSUER .. " " .. label,
      attributes = {
        issuer = helpers.string_value(ISSUER),
        employer = helpers.string_value(ISSUER),
        period_start = period_start,
        period_end = period_end,
      },
    },
  }
end

local function contract_documents(row)
  -- "CDI", "CDD" or "CDD - Avenant" (a renewal of the CDD).
  local nature = row["Nature"].text
  local renewed = nature:match("^(.-) %- Avenant$")
  local title = renewed and ("Avenant " .. renewed) or ("Contrat " .. nature)
  -- Named by its dates, not by the contract number.
  local dates = row["Dates"].text:match("%d%d/%d%d/%d%d%d%d au %d%d/%d%d/%d%d%d%d")
  local of_dates = ISSUER .. (dates and (" du " .. dates) or "")
  local contract = title .. " " .. of_dates
  local of_contract = " - contrat " .. of_dates
  local period_start, period_end = period(date_range(row["Dates"].text))
  local kind = CONTRACT_TYPE_OF[renewed or nature]
  local contract_attributes = {
    issuer = helpers.string_value(ISSUER),
    employer = helpers.string_value(ISSUER),
    period_start = period_start,
    period_end = period_end,
    employment_contract_type = kind and { type = "select", value = { selected = kind, options = CONTRACT_TYPES } },
  }
  return {
    {
      href = row["D.U.E"].href,
      name = "Déclaration préalable à l'embauche (URSSAF)" .. of_contract,
      attributes = {
        issuer = helpers.string_value("URSSAF"),
        employer = helpers.string_value(ISSUER),
      },
    },
    {
      href = row["Contrat à signer"].href,
      name = contract .. " (à signer)",
      attributes = contract_attributes,
    },
    {
      href = row["Contrat"].href,
      name = contract .. " (signé)",
      attributes = contract_attributes,
    },
    {
      href = row["Pôle emploi"].href,
      name = "Attestation employeur Pôle emploi" .. of_contract,
      attributes = {
        issuer = helpers.string_value(ISSUER),
        employer = helpers.string_value(ISSUER),
        period_start = period_start,
        period_end = period_end,
      },
    },
  }
end

local function bill_documents(row)
  local from, to = date_range(row["Période"].text)
  local parts = { "Facture " .. ISSUER }
  local client = row["Nom du client"].text
  if client ~= "" then
    table.insert(parts, client)
  end
  if from and from:sub(1, 7) == to:sub(1, 7) then
    table.insert(parts, month_label(from))
  elseif row["Période"].text ~= "" then
    table.insert(parts, "du " .. row["Période"].text)
  end
  local period_start, period_end = period(from, to)
  return {
    {
      href = row["Facture"].href,
      name = table.concat(parts, " - "),
      attributes = {
        issuer = helpers.string_value(ISSUER),
        period_start = period_start,
        period_end = period_end,
      },
    },
  }
end

local function personal_documents(row)
  local title = row["Intitulé"].text
  -- Some titles carry the period they cover ("... du 01/04/2021 au 30/04/2023").
  local period_start, period_end = period(date_range(title))
  return {
    {
      href = row["Fichier"].href,
      name = (title ~= "" and title or "Document") .. " - " .. ISSUER,
      attributes = {
        issuer = helpers.string_value(ISSUER),
        period_start = period_start,
        period_end = period_end,
      },
    },
  }
end

-- `documents(row)` maps a `table#scroll` row (cells keyed by column header) to the documents
-- it links; one whose cell has no link (a "-") is skipped.
local SECTIONS = {
  {
    slug = "payslip",
    url = BASE .. "/mon-espace/payslip.php",
    documents = payslip_documents,
  },
  {
    slug = "employment_contract",
    url = BASE .. "/mon-espace/employment_contract.php",
    documents = contract_documents,
  },
  {
    slug = "bills",
    url = BASE .. "/mon-espace/bills.php",
    documents = bill_documents,
  },
  {
    slug = "personal_documents",
    url = BASE .. "/mon-espace/personal_documents.php",
    documents = personal_documents,
  },
}

-- Never follow anything that looks like a logout.
local FORBIDDEN_PATTERNS = { "logout", "deconnexion", "signout", "/deco" }

local function matches_any(haystack, patterns)
  local lower = haystack:lower()
  for _, pattern in ipairs(patterns) do
    if lower:find(pattern, 1, true) then
      return true
    end
  end
  return false
end

--- Mirrors the reference script's `is_logged_out`: logged out if the page still shows a
--- "Se connecter" link without a "Déconnexion" one, or we're sitting on the login page.
local function is_logged_in(html)
  if matches_any(html, FORBIDDEN_PATTERNS) and html:find("login") then
    return false
  end
  local has_login_link = html:find("Se connecter", 1, true) ~= nil
  local has_logout_link = html:find("D\195\169connexion", 1, true) ~= nil -- "Déconnexion" (UTF-8)
  if has_login_link and not has_logout_link then
    return false
  end
  return true
end

local NO_CELL = { text = "" }

--- The rows of `html`'s `table#scroll`, each a table of `{ text, href }` cells keyed by column
--- header (`href`: the cell's readfile.php link, if any); a missing column reads as `NO_CELL`.
local function parse_rows(html)
  local headers = {}
  for i, th in ipairs(fyde.html.select(html, "table#scroll thead th")) do
    headers[i] = trim(th.text)
  end
  local rows = {}
  for _, tr in ipairs(fyde.html.select(html, "table#scroll tbody tr")) do
    local row = setmetatable({}, { __index = function() return NO_CELL end })
    -- A lone <tr> parses to nothing outside a <table>.
    for i, td in ipairs(fyde.html.select("<table>" .. tr.html .. "</table>", "td")) do
      local link = fyde.html.select(td.html, 'a[href*="readfile.php"]')[1]
      if headers[i] then
        row[headers[i]] = { text = trim(td.text), href = link and link.attrs.href }
      end
    end
    table.insert(rows, row)
  end
  return rows
end

local used_filenames = {}
-- Leaves room for " (n).pdf" within the usual 255-byte filename limit.
local MAX_FILENAME_BYTES = 150

--- `name` as a `.pdf` filename no other document of this run has (the dev documents client
--- writes files by name, so two equal names would overwrite each other).
local function unique_filename(name)
  local base = sanitize(name)
  if #base > MAX_FILENAME_BYTES then
    -- Drops the last, possibly cut, multi-byte UTF-8 character.
    base = trim((base:sub(1, MAX_FILENAME_BYTES):gsub("[\192-\255][\128-\191]*$", "")))
  end
  local filename, n = base, 1
  while used_filenames[filename] do
    n = n + 1
    filename = string.format("%s (%d)", base, n)
  end
  used_filenames[filename] = true
  return filename .. ".pdf"
end

local function login(username, password)
  return fyde.http.post_form(BASE .. "/", {
    action = "authenticate",
    login = username,
    password = password,
    submit = "Se connecter",
  })
end

function M.run(params)
  local username = params.username
  local password = params.password

  -- fyde.http's cookie jar is restored from the previous run's saved cookies (see
  -- ../sdk/src/domains/scrapers/cookies/) before this script even starts, so a still-valid
  -- cookie can land us on an already-authenticated section page here, skipping the login POST
  -- entirely.
  fyde.progress.step("checking_session")
  local check = fyde.http.get(SECTIONS[1].url)
  if is_logged_in(check.body) then
    fyde.log.info("restored session is still valid, skipping login")
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    if not check.body:find("Se connecter", 1, true) then
      error("didaxis login page not found on " .. check.url)
    end
    fyde.log.info("LOGIN_PAGE_FOUND")
    fyde.progress.step("logging_in")
    local login_resp = login(username, password)
    if login_resp.status >= 400 then
      error("login request failed with HTTP status " .. login_resp.status)
    end

    check = fyde.http.get(SECTIONS[1].url)
    if not is_logged_in(check.body) then
      -- The login POST went through but we're still logged out: the credentials were refused.
      fyde.log.warn("login failed: still showing a login page after authenticating")
      error("INVALID_CREDENTIALS", 0)
    end
    fyde.log.info("login succeeded")
  end

  fyde.progress.step("downloading_documents")
  for i, section in ipairs(SECTIONS) do
    local page
    if i == 1 then
      page = check
    else
      page = fyde.http.get(section.url)
    end

    if not is_logged_in(page.body) then
      fyde.log.warn("session was logged out while browsing " .. section.slug .. ", stopping")
      break
    end

    local docs, extracted = {}, {}
    for _, row in ipairs(parse_rows(page.body)) do
      for _, doc in ipairs(section.documents(row)) do
        if doc.href then
          table.insert(docs, doc)
          extracted[doc.href] = true
        end
      end
    end
    fyde.log.info(string.format("%s: %d document(s) found", section.slug, #docs))

    -- Rows are read by column header: a renamed column or table would otherwise drop its
    -- documents without a trace.
    local missed = {}
    for _, link in ipairs(fyde.html.select(page.body, 'a[href*="readfile.php"]')) do
      local href = link.attrs.href
      if not extracted[href] then
        extracted[href] = true
        table.insert(missed, href)
      end
    end
    if #missed > 0 then
      local message = string.format(
        "%s: %d readfile.php link(s) outside any known column (page layout changed?), e.g. %s",
        section.slug, #missed, missed[1]
      )
      if #docs == 0 then
        error(message)
      end
      fyde.log.warn(message)
    end

    for j, doc in ipairs(docs) do
      fyde.progress.update(j, #docs)

      local url = absolute(section.url, doc.href)
      if already_saved(url) then
        fyde.log.debug("skipping '" .. doc.name .. "': already saved by a previous run")
      else
        local download = fyde.http.download(url)

        if download.status == 200 and not download.content_type:find("html", 1, true) then
          fyde.save_document(unique_filename(doc.name), download.body, {
            name = doc.name,
            attributes = doc.attributes,
          })
          mark_saved(url)
        else
          fyde.log.warn(string.format(
            "failed to download '%s' (status %d, content-type %s)",
            doc.name, download.status, download.content_type
          ))
        end
      end
    end
  end

  fyde.progress.step("done")
end

return M
