-- Finistère Assurance (https://www.finistere-assurance.bzh): every document of the espace
-- sociétaire's "Vos documents" list (espace-societaire.finistere-assurance.com): attestations,
-- courriers, conditions personnelles, fiches conseil.
--
-- Login is a plain Keycloak form (login.finistere-assurance.bzh, realm `societaire`,
-- `form#kc-form-login` with `username` = contract number, `password`), confirmed live.
-- The portal behind it is a PC SOFT WebDev app: every action is a POST of the page's whole
-- `PSOC_ACCUEIL` form to that response's own `action` URL (a per-context token), with
-- `WD_BUTTON_CLICK_` naming the control clicked. "Vos documents" (`A47`) shows a looper
-- (`ALIAS0`) of documents (type `ALIAS1`, date `ALIAS5`, id `ALIAS4`); its `ALIAS2` button
-- answers with the PDF itself. `fyde.http.post_form` would mangle that binary body, but WebDev
-- also triggers a control from a GET `<action>?ALIAS2&ALIAS0=<row>`, which `fyde.http.download`
-- reads intact (confirmed live: a real PDF per row).
--
-- Session: `/espace_societaire/` always restarts the OIDC flow; with Keycloak's SSO cookies
-- (`Path=/realms/societaire/`) restored, Keycloak redirects straight back to the portal with a
-- code instead of showing the login form.
-- Not scraped: "Vos attestations" (`A46`), certificates generated on demand.

local M = {}

local helpers = fyde.helpers
local fail = helpers.fail
local trim = helpers.trim
local has = helpers.has

local PORTAL = "https://espace-societaire.finistere-assurance.com/espace_societaire/"
local LOGIN_FORM = "form#kc-form-login"
local PORTAL_FORM = "form[name=PSOC_ACCUEIL]"

local function is_logged_in(page)
  return page.status == 200 and has(page, PORTAL_FORM)
end

-- Reads a WebDev form like a browser submitting it: every named input (but buttons and
-- unchecked checkboxes/radios) and every select's selected option.
local function read_webdev_form(page)
  local form = fyde.html.select(page.body, PORTAL_FORM)[1]
  if not form then
    error("no WebDev form on " .. tostring(page.url))
  end
  local fields = {}
  for _, input in ipairs(fyde.html.select(form.html, "input[name]")) do
    local kind = (input.attrs.type or "text"):lower()
    local skip = kind == "button" or kind == "submit" or kind == "image"
      or ((kind == "checkbox" or kind == "radio") and not input.attrs.checked)
    if not skip then
      fields[input.attrs.name] = input.attrs.value or ""
    end
  end
  for _, select in ipairs(fyde.html.select(form.html, "select[name]")) do
    local option = fyde.html.select(select.html, "option[selected]")[1]
      or fyde.html.select(select.html, "option")[1]
    fields[select.attrs.name] = option and (option.attrs.value or trim(option.text)) or ""
  end
  return helpers.absolute(page.url, form.attrs.action), fields
end

-- Clicks the WebDev control `control` on `page`, with `values` overriding the form's fields.
local function webdev_click(page, control, values)
  local action, fields = read_webdev_form(page)
  fields.WD_BUTTON_CLICK_ = control
  fields.WD_ACTION_ = ""
  for name, value in pairs(values or {}) do
    fields[name] = value
  end
  return fyde.http.post_form(action, fields)
end

local function login(page, params)
  fyde.log.info("LOGIN_PAGE_FOUND")
  fyde.progress.step("logging_in")
  page = helpers.submit_form(page, LOGIN_FORM, {
    username = trim(params.username),
    password = params.password,
  })
  if is_logged_in(page) then
    return page
  end
  if has(page, LOGIN_FORM) then
    local feedback = fyde.html.select(page.body, "#input-error, .kc-feedback-text, .alert-error")[1]
    fail(helpers.INVALID_CREDENTIALS, feedback and trim(feedback.text) or "still on the login form")
  end
  error(string.format("unexpected page after login: %s (status %d)", tostring(page.url), page.status))
end

local function cell(html, row, control)
  local found = fyde.html.select(html, "#tzzrl_" .. row .. "_" .. control)[1]
  return found and trim(found.text) or ""
end

local function list_documents(page)
  local docs = {}
  local row = 1
  while has(page, "#zrl_" .. row .. "_ALIAS2") do
    docs[#docs + 1] = {
      row = row,
      kind = cell(page.body, row, "ALIAS1"),
      date = cell(page.body, row, "ALIAS5"),
      id = cell(page.body, row, "ALIAS4"),
    }
    row = row + 1
  end
  return docs
end

local function save(action, doc)
  -- The download URL's token changes every session: key saved documents by their id instead.
  local key = PORTAL .. "documents/" .. (doc.id ~= "" and doc.id or (doc.kind .. "/" .. doc.date))
  if helpers.already_saved(key) then
    fyde.log.debug("skipping document " .. doc.id .. ": already saved by a previous run")
    return
  end
  local resp = fyde.http.download(action .. "?ALIAS2&ALIAS0=" .. doc.row)
  if resp.status ~= 200 or (resp.body or ""):sub(1, 4) ~= "%PDF" then
    fyde.log.warn(string.format("skipping document %s (status %d, content-type %s)", doc.id, resp.status,
      tostring(resp.content_type)))
    return
  end
  local d, m, y = doc.date:match("^(%d%d)/(%d%d)/(%d%d%d%d)$")
  local iso = y and (y .. "-" .. m .. "-" .. d) or doc.date
  local filename = string.format("finistere-assurance_%s_%s_%s.pdf", doc.kind, iso, doc.id)
  local name = "Finistère Assurance - " .. doc.kind .. (doc.date ~= "" and (" du " .. doc.date) or "")
  fyde.save_document(helpers.sanitize(filename), resp.body, {
    name = name,
    issued_on = helpers.iso_date(doc.date),
    attributes = { issuer = helpers.string_value("Finistère Assurance") },
  })
  helpers.mark_saved(key)
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(PORTAL)
  if is_logged_in(page) then
    fyde.log.info("ALREADY_LOGGED_IN")
  elseif has(page, LOGIN_FORM) then
    page = login(page, params)
  else
    error(string.format("neither the portal nor the login form at %s (status %d)", tostring(page.url), page.status))
  end

  fyde.progress.step("listing_documents")
  page = webdev_click(page, "A47")
  if not is_logged_in(page) then
    error(string.format("'Vos documents' didn't return a portal page: %s (status %d)", tostring(page.url), page.status))
  end
  local docs = list_documents(page)
  fyde.log.info(string.format("%d documents listed", #docs))
  local action = read_webdev_form(page)

  fyde.progress.step("downloading_documents")
  for i, doc in ipairs(docs) do
    fyde.progress.update(i, #docs)
    local ok, err = pcall(save, action, doc)
    if not ok then
      fyde.log.warn("could not save document " .. doc.id .. ": " .. tostring(err))
    end
  end

  fyde.progress.step("done")
end

return M
