-- Scraper for MAE (Mutuelle Assurance de l'Éducation, www.mae.fr), espace adhérent
-- (espace-adherent.mae.fr): downloads the school-insurance certificates ("attestations
-- scolaires") and member cards ("cartes adhérent") of every insured child, and the premium
-- notices ("avis d'échéance").
--
-- Plain HTTP throughout (built from a HAR of a real login, 2026-11-24). Login is a classic
-- form POST to `/espaceadherent/connexion` (`codeAdherent`, `mdp`, hidden `csrf_connexion`),
-- redirecting to `/espaceadherent/mes-offres`; the session is a PHP `PHPSESSID` cookie. The
-- reCAPTCHA in the HAR is only loaded on www.mae.fr, not on the login form. A rejected login
-- shows the form again with a `.errorMessage` ("Code adhérent inconnu" for an unknown code;
-- the message for a known code with a wrong password wasn't seen).
--
-- Documents: `/espaceadherent/mes-attestations-scolaires` lists one contract per child
-- (`/espaceadherent/contrat/scolaire/<contract>/<year>`), whose page links each certificate
-- (`.../attestation/<kind>/<id>`). Those downloads are asynchronous: `GET <link>?async=1`
-- answers 202, then `GET /espaceadherent/imprimante` answers 204 while the PDF is generated
-- and 200 with it (201: an HTML error page, the site then e-mails the document instead), as
-- the site's async-printer JS does - polled back to back, the sandbox has no sleep.
-- `/espaceadherent/mes-avis-echeances` links plain PDFs
-- (`/mes-avis-echeances/telechargement/<kind>/<year>/<n>`). Only the year selected by
-- default is fetched (each page's year `<select>` had a single option on the test account).
-- Generic contract documents (IPID, notice, statuts under `/ressources/documents/`) are
-- skipped.
--
-- Verified 2026-11-24: login, the restored session skipping login on the next run, the
-- certificates, cards and notice of a two-child account downloaded, fake credentials failing
-- with INVALID_CREDENTIALS. Re-downloading the certificates minutes later got the 201 "problème
-- technique, envoi par e-mail sous 24h" page (the cards still worked): the site seems to
-- limit how often a certificate can be generated.

local M = {}

local BASE = "https://espace-adherent.mae.fr"
local ROOT = BASE .. "/espaceadherent"
local LOGIN_URL = ROOT .. "/connexion"
local HOME_URL = ROOT .. "/mes-offres"
local ATTESTATIONS_URL = ROOT .. "/mes-attestations-scolaires"
local AVIS_URL = ROOT .. "/mes-avis-echeances"
local PRINTER_URL = ROOT .. "/imprimante"
local MAX_POLLS = 40

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local trim = helpers.trim
local has = helpers.has
local absolute = helpers.absolute
local read_form = helpers.read_form
local sanitize = helpers.sanitize
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved
local save_pdf = helpers.save_pdf

local LOGIN_FORM = "form[name=connexionform]"
local LOGGED_IN_MARKER = 'a[href="/espaceadherent/deconnexion"]'

local function is_logged_in(page)
  return page.status == 200 and has(page, LOGGED_IN_MARKER) and not has(page, LOGIN_FORM)
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_URL)
  local action, fields = read_form(page, LOGIN_FORM)
  if not action then
    error("login form not found on " .. tostring(page.url) .. " (status " .. page.status .. ")")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")

  -- The browser doesn't send the submit button (its JS disables it on submit).
  fields.valider = nil
  fields.codeAdherent = trim(params.username)
  fields.mdp = params.password
  local resp = fyde.http.post_form(action, fields, { Referer = LOGIN_URL, Origin = BASE })
  if is_logged_in(resp) then
    return resp
  end
  -- The form comes back with e.g. `<ul class="errorMessage"><li>Code adhérent inconnu</li>`.
  local message = fyde.html.select(resp.body or "", LOGIN_FORM .. " .errorMessage")[1]
  if message then
    fail(INVALID_CREDENTIALS, trim(message.text))
  end
  if has(resp, LOGIN_FORM) then
    fail(INVALID_CREDENTIALS, "login form shown again without an error message")
  end
  error("unexpected page after login: " .. tostring(resp.url) .. " (status " .. resp.status .. ")")
end

local function is_pdf(resp)
  return (resp.content_type or ""):find("pdf", 1, true) or (resp.body or ""):sub(1, 4) == "%PDF"
end

-- Runs the site's async print flow for `url`; returns the PDF bytes or nil and a reason.
local function fetch_pdf(url)
  local resp = fyde.http.download(url .. "?async=1", { Referer = ATTESTATIONS_URL })
  for _ = 1, MAX_POLLS do
    if resp.status == 200 and is_pdf(resp) then
      return resp.body
    end
    if resp.status == 201 then
      local body = fyde.html.select(resp.body or "", "body")[1]
      return nil, "print error: " .. trim(body and body.text or resp.body)
    end
    if resp.status ~= 202 and resp.status ~= 204 then
      return nil, "status " .. resp.status .. ", content-type " .. tostring(resp.content_type)
    end
    resp = fyde.http.download(PRINTER_URL, { Referer = ATTESTATIONS_URL })
  end
  return nil, "PDF still not ready after " .. MAX_POLLS .. " polls"
end

-- Certificates and member cards, one contract page per insured child.
local function list_attestations(docs)
  local listing = fyde.http.get(ATTESTATIONS_URL)
  for _, block in ipairs(fyde.html.select(listing.body, ".attestationBlockContrat")) do
    local child = trim((fyde.html.select(block.html, "h3")[1] or {}).text)
    local link = fyde.html.select(block.html, "a[href]")[1]
    if link then
      local contract = fyde.http.get(absolute(listing.url, (link.attrs.href:gsub("#.*$", ""))))
      for _, a in ipairs(fyde.html.select(contract.body, "a.openAsyncPrintingPopup[href]")) do
        local url = absolute(contract.url, a.attrs.href)
        local year, kind = url:match("/contrat/[^/]+/[^/]+/(%d+)/attestation/([^/]+)/")
        if year then
          local label = trim(a.text)
          if kind:find("^attestation") and not label:lower():find("attestation", 1, true) then
            label = "Attestation " .. label
          end
          local y = tonumber(year)
          local period = y and string.format("%d-%d", y - 1, y) or year
          docs[#docs + 1] = { url = url, async = true, title = string.format("%s %s %s", label, child, period) }
        end
      end
    end
  end
end

-- Premium notices ("avis d'échéance"): plain PDF links, one per contract kind and year.
local function list_avis(docs)
  local page = fyde.http.get(AVIS_URL)
  local periods = {}
  for _, option in ipairs(fyde.html.select(page.body, "#selectYear option")) do
    periods[option.attrs.value or ""] = trim(option.text):gsub("/", "-")
  end
  for _, a in ipairs(fyde.html.select(page.body, 'a.linkContract[href*="/mes-avis-echeances/telechargement/"]')) do
    local url = absolute(page.url, a.attrs.href)
    local year = url:match("/telechargement/[^/]+/(%d+)/")
    local period = periods[year or ""] or year or ""
    docs[#docs + 1] = { url = url, title = trim(string.format("Avis d'échéance %s %s", trim(a.text), period)) }
  end
end

local function list_documents()
  fyde.progress.step("listing_documents")
  local docs = {}
  list_attestations(docs)
  list_avis(docs)
  fyde.log.info(string.format("found %d documents", #docs))
  return docs
end

local function download_documents(docs)
  fyde.progress.step("downloading_documents")
  for i, doc in ipairs(docs) do
    fyde.progress.update(i - 1, #docs)
    local filename = sanitize(doc.title) .. ".pdf"
    local fields = { name = doc.title, attributes = { issuer = helpers.string_value("MAE") } }
    if not doc.async then
      save_pdf(doc.url, filename, fields)
    elseif already_saved(doc.url) then
      fyde.log.debug("skipping " .. filename .. ": already saved by a previous run")
    else
      local ok, body, reason = pcall(fetch_pdf, doc.url)
      if ok and body then
        fyde.save_document(filename, body, fields)
        mark_saved(doc.url)
      else
        fyde.log.warn("skipping " .. filename .. ": " .. tostring(ok and reason or body))
      end
    end
  end
  fyde.progress.update(#docs, #docs)
end

function M.run(params)
  fyde.progress.step("checking_session")
  if is_logged_in(fyde.http.get(HOME_URL)) then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  download_documents(list_documents())
  fyde.progress.step("done")
end

return M
