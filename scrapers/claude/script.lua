-- Claude (https://claude.ai, Anthropic): the invoices of a claude.ai subscription (Pro, Max,
-- Team...).
--
-- Login: fyde.browser. claude.ai has no password: the user types an email, gets a six-digit
-- code by email and types it back (`POST /api/auth/send_magic_link` then `verify_magic_link`).
-- Both calls carry an hCaptcha token the page's JS computes, so they can't be replayed as plain
-- HTTP. The session is the `sessionKey` cookie (28 days, per the HAR).
--
-- Session check and listing: claude.ai's own JSON API, opened as pages in the webview (it
-- carries the session cookies and passes Cloudflare): `GET /api/organizations` (an array of the
-- account's organizations when signed in, an error object otherwise), then for each one
-- `GET /api/stripe/<org uuid>/invoices?limit=12&page=<next_page>`, whose entries carry an
-- `invoice_pdf_url` on pay.stripe.com: a capability URL needing no claude.ai cookie, downloaded
-- with fyde.http.
--
-- BLOCKED (2026-11-24): claude.ai's invisible hCaptcha (Enterprise, `hsw` proof) rejects the
-- fyde.browser webview. The iframe loads, but submitting the email always ends in "Impossible
-- de vérifier votre navigateur. Réessayez." ("couldn't verify your browser"), even 3 s after the
-- iframe shows up and over three retries, so no code is ever emailed. Nothing past the email
-- step has run.
-- Possibly a false positive (2026-12-04, report of v1): the rejection was matched on
-- `helpers.page_text`, which keeps inline <script> text (where a Next.js page carries its
-- translations), 1 s after the first click, and by the third attempt a second `#code` form had
-- appeared in the DOM. `wait_code_page` now matches messages on the text without scripts/styles
-- and takes a new `#code` field as the code step (FIX_CHECK 1 tells where the message really is).
--
-- Confirmed from a HAR capture: the login API calls (email + code, hCaptcha), the invoices
-- listing and its fields. Confirmed by a run: `/api/organizations` answers a
-- `permission_error` object through the webview without a session, and the login page's
-- controls (`#email`, `#code`, `#mfa-code`, all present in the DOM from the start). Not
-- confirmed: telling the code step apart from the email step (`wait_code_page` waits for the
-- email field to leave the DOM, which may never happen if the page only hides it), the
-- signed-in `/api/organizations` array, the invoices listing through the webview, an account
-- with more than 12 invoices (`has_more`/`next_page`), the Stripe PDF download.
local M = {}

local helpers = fyde.helpers
local fail = helpers.fail

local BASE = "https://claude.ai"
local API = BASE .. "/api"

-- The login page keeps every step's form in the DOM at once (email, emailed code, MFA code, all
-- with `data-testid="continue"` submit buttons), so each control is scoped to its own form.
local EMAIL_INPUT = { "input#email" }
local CODE_INPUT = { "input#code" }
local EMAIL_SUBMIT = { 'form:has(#email) button[type="submit"]' }
local CODE_SUBMIT = { 'form:has(#code) button[type="submit"]' }

local CHALLENGE = { "Just a moment", "Verify you are human", "Vérifiez que vous êtes un humain", "Un instant" }
local HCAPTCHA = 'iframe[src*="hcaptcha"]'
local UNVERIFIED = { "verify your browser", "vérifier votre navigateur" }
local BAD_EMAIL = { "valid email", "adresse e-mail valide", "e-mail invalide" }
local BAD_CODE = { "Invalid code", "invalid verification code", "code is invalid", "code has expired", "Code invalide" }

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

-- The UTC year, month and day of a Unix timestamp (the sandbox has no `os.date`).
local function civil_date(epoch)
  local z = math.tointeger(epoch // 86400) + 719468
  local era = z // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local day = doy - (153 * mp + 2) // 5 + 1
  local month = mp < 10 and mp + 3 or mp - 9
  local year = yoe + era * 400 + (month <= 2 and 1 or 0)
  return year, month, day
end

-- "3 novembre 2026" for a Unix timestamp (UTC).
local function format_date(epoch)
  local year, month, day = civil_date(epoch)
  return string.format("%d %s %d", day, MONTHS[month], year)
end

-- "2026-11-03" for a Unix timestamp (UTC), as `fyde.save_document`'s `issued_on` takes it.
local function iso_day(epoch)
  return string.format("%04d-%02d-%02d", civil_date(epoch))
end

local function any_of(selectors)
  return table.concat(selectors, ", ")
end

-- Logs what the page shows (inputs, buttons, text), for a wait that ended in no known state.
local function describe_page(context)
  local html = helpers.page_html()
  local controls = {}
  for _, el in ipairs(fyde.html.select(html, "input, button, iframe")) do
    if #controls < 30 then
      local attrs = {}
      for _, name in ipairs({ "type", "name", "id", "autocomplete", "inputmode", "data-testid", "aria-label", "src" }) do
        if el.attrs[name] then
          table.insert(attrs, name .. "=" .. el.attrs[name]:sub(1, 60))
        end
      end
      table.insert(controls, "[" .. table.concat(attrs, " ") .. " | " .. helpers.trim(el.text):sub(1, 40) .. "]")
    end
  end
  local cleaned = html:gsub("<style.-</style>", ""):gsub("<script.-</script>", "")
  local body = fyde.html.select(cleaned, "body")[1]
  local text = helpers.trim(((body and body.text) or ""):gsub("%s+", " "))
  fyde.log.warn(context .. " — controls: " .. table.concat(controls, " ") .. " — text: " .. text:sub(1, 600))
end

-- Opens a claude.ai API URL as a page and returns its decoded JSON body, or nil when no JSON
-- shows up within `timeout_ms` (a login redirect, a Cloudflare challenge that never clears).
local function browser_json(url, timeout_ms)
  fyde.browser:open(url)
  local waited, challenged = 0, false
  local text
  repeat
    text = helpers.trim(helpers.page_text())
    local first = text:sub(1, 1)
    if first == "{" or first == "[" then
      local value = helpers.json_or_nil(text)
      if value ~= nil then
        return value
      end
    end
    if not challenged and helpers.contains_any(text, CHALLENGE) then
      fyde.log.warn("Cloudflare challenge on " .. url)
      fyde.progress.step("waiting_for_captcha")
      challenged = true
      timeout_ms = 120000
    end
    helpers.sleep(1000)
    waited = waited + 1000
  until waited >= (timeout_ms or 15000)
  fyde.log.warn("no JSON at " .. url .. ": " .. text:sub(1, 300))
  return nil
end

-- The account's organizations when the webview is signed in, nil otherwise (claude.ai answers
-- an error object, not an array, without a session).
local function organizations()
  local orgs = browser_json(API .. "/organizations")
  if type(orgs) == "table" and orgs[1] ~= nil then
    return orgs
  end
  if type(orgs) == "table" and orgs.error then
    fyde.log.info("not signed in: " .. tostring(orgs.error.type or orgs.error.message))
  end
  return nil
end

-- The body's text without its <script>/<style> contents. `helpers.page_text` keeps them, and a
-- Next.js page inlines its translations (every step's error messages included) in <script> tags.
local function visible_text(html)
  local cleaned = html:gsub("<style.-</style>", ""):gsub("<script.-</script>", "")
  local body = fyde.html.select(cleaned, "body")[1]
  return (body and body.text) or ""
end

local function code_inputs(html)
  return #fyde.html.select(html, any_of(CODE_INPUT))
end

-- s:sub(i, j) narrowed to whole UTF-8 characters, so a logged excerpt stays valid UTF-8.
local function excerpt(s, i, j)
  i, j = math.max(1, i), math.min(#s, j)
  while i <= j and (s:byte(i) or 0) >= 0x80 and s:byte(i) < 0xC0 do
    i = i + 1
  end
  while j >= i and j < #s and s:byte(j + 1) >= 0x80 and s:byte(j + 1) < 0xC0 do
    j = j - 1
  end
  return s:sub(i, j)
end

-- FIX_CHECK 1: is the "couldn't verify your browser" text in the visible text or only in the
-- raw HTML (an inline <script>, a hidden element), and what surrounds it there?
local function fix_check_unverified(context, html)
  local lower = html:lower()
  for _, needle in ipairs(UNVERIFIED) do
    local i = lower:find(needle:lower(), 1, true)
    fyde.log.info(
      "FIX_CHECK 1: "
        .. context
        .. ": '"
        .. needle
        .. "' in raw html at "
        .. tostring(i)
        .. ", in visible text = "
        .. tostring(helpers.contains_any(visible_text(html), { needle }))
        .. (i and (", around it: " .. excerpt(html, i - 400, i + 200)) or "")
    )
  end
end

-- After submitting the email: "code" once a new code field shows up (the page keeps the email
-- form in the DOM; `codes_before` is how many code fields it had before the click) or the email
-- field is gone, "unverified" when the hCaptcha check failed, "bad_email", or nil after 60 s.
local function wait_code_page(codes_before)
  local waited = 0
  local state
  local html
  while waited < 60000 and not state do
    helpers.sleep(1000)
    waited = waited + 1000
    html = helpers.page_html()
    local text = visible_text(html)
    if helpers.contains_any(text, UNVERIFIED) then
      state = "unverified"
    elseif helpers.contains_any(text, BAD_EMAIL) then
      state = "bad_email"
    elseif
      code_inputs(html) > codes_before
      or (#fyde.html.select(html, any_of(EMAIL_INPUT)) == 0 and code_inputs(html) > 0)
    then
      state = "code"
    end
  end
  -- FIX_CHECK 1: which state the new detection settled on, after how long, and what the code
  -- step's form looks like.
  html = html or ""
  fyde.log.info(
    string.format(
      "FIX_CHECK 1: wait_code_page -> %s after %d ms, code inputs %d (before %d), email inputs %d",
      tostring(state),
      waited,
      code_inputs(html),
      codes_before,
      #fyde.html.select(html, any_of(EMAIL_INPUT))
    )
  )
  fix_check_unverified("after submitting the email", html)
  local forms = fyde.html.select(html, "form:has(#code)")
  for n, form in ipairs(forms) do
    -- Field values dropped: a hidden input could carry a token.
    local outer = form.html:gsub('value="[^"]*"', 'value="-"')
    fyde.log.info("FIX_CHECK 1: code form " .. n .. "/" .. #forms .. ": " .. excerpt(outer, 1, 2500))
  end
  return state
end

local function login(params)
  fyde.progress.step("logging_in")
  local email = helpers.trim(params.username)
  if email == "" then
    error("the username parameter (the claude.ai email address) is required")
  end

  local state = helpers.open_and_wait(BASE .. "/login", {
    { "email", selector = any_of(EMAIL_INPUT) },
    { "challenge", text = CHALLENGE },
  }, 30000)
  if state == "challenge" then
    fyde.progress.step("waiting_for_captcha")
    state = helpers.wait_state({ { "email", selector = any_of(EMAIL_INPUT) } }, 120000)
  end
  if state ~= "email" then
    describe_page("no email field on the login page")
    error("the claude.ai login form didn't show up")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")

  -- The invisible hCaptcha must be loaded before the form is submitted, or the page answers
  -- "couldn't verify your browser".
  if not helpers.wait_state({ { "hcaptcha", selector = HCAPTCHA } }, 15000) then
    fyde.log.warn("no hCaptcha iframe on the login page")
  end
  helpers.sleep(3000)
  describe_page("login page before submitting the email")

  local before = helpers.page_html()
  local codes_before = code_inputs(before)
  fix_check_unverified("before submitting the email", before)

  helpers.fill_first(EMAIL_INPUT, email)
  state = nil
  for attempt = 1, 3 do
    helpers.click_first(EMAIL_SUBMIT)
    state = wait_code_page(codes_before)
    if state ~= "unverified" then
      break
    end
    fyde.log.warn("claude.ai couldn't verify the browser (attempt " .. attempt .. ")")
    helpers.sleep(5000)
  end
  if state == "bad_email" then
    fail(helpers.INVALID_CREDENTIALS, "claude.ai rejected the email address")
  end
  if state == "unverified" then
    describe_page("hCaptcha rejected the webview")
    error("claude.ai's hCaptcha rejected the browser")
  end
  if state ~= "code" then
    describe_page("no code field after submitting the email")
    error("claude.ai didn't ask for the emailed code")
  end
  describe_page("code page")

  fyde.progress.step("waiting_for_verification_code")
  local code = helpers.ask_code("Code à 6 chiffres envoyé par Claude à " .. email)
  helpers.fill_first(CODE_INPUT, code)
  helpers.click_first(CODE_SUBMIT)

  -- Wait for the code form to go away (or an error under it).
  local waited = 0
  while waited < 30000 do
    helpers.sleep(1000)
    waited = waited + 1000
    if helpers.contains_any(helpers.page_text(), BAD_CODE) then
      fail(helpers.MFA_FAILED, "claude.ai rejected the code")
    end
    if not helpers.present(any_of(CODE_INPUT)) then
      break
    end
  end

  local orgs = organizations()
  if not orgs then
    error("the code was accepted but claude.ai didn't open a session")
  end
  return orgs
end

-- Every invoice of every organization the account belongs to, newest first per organization.
local function list_invoices(orgs)
  fyde.progress.step("listing_documents")
  local invoices, seen = {}, {}
  for _, org in ipairs(orgs) do
    local page = ""
    repeat
      local url = API .. "/stripe/" .. org.uuid .. "/invoices?limit=12&page=" .. helpers.url_encode(page)
      local data = browser_json(url)
      if type(data) ~= "table" or type(data.invoices) ~= "table" then
        fyde.log.info("no invoices for organization " .. tostring(org.name))
        break
      end
      for _, invoice in ipairs(data.invoices) do
        local number = invoice.invoice_number
        if number and invoice.invoice_pdf_url and not seen[number] then
          seen[number] = true
          table.insert(invoices, invoice)
        end
      end
      page = data.has_more and data.next_page or nil
    until not page or page == ""
  end
  fyde.log.info(string.format("%d invoice(s) on the account", #invoices))
  return invoices
end

-- Keyed by invoice number: the pay.stripe.com URL may change between listings.
local function download(invoices)
  fyde.progress.step("downloading_documents")
  for n, invoice in ipairs(invoices) do
    fyde.progress.update(n - 1, #invoices)
    local number = invoice.invoice_number
    local key = "claude:invoice:" .. number
    if helpers.already_saved(key) then
      fyde.log.debug("skipping invoice " .. number .. ": already saved by a previous run")
    else
      local ok, resp = pcall(fyde.http.download, invoice.invoice_pdf_url)
      local body = ok and resp.body or ""
      if ok and resp.status == 200 and body:sub(1, 4) == "%PDF" then
        local title = "Facture Claude"
        if invoice.created_ts then
          title = title .. " du " .. format_date(invoice.created_ts)
        end
        fyde.save_document(helpers.sanitize("Claude_" .. number .. ".pdf"), body, {
          name = title,
          issued_on = type(invoice.created_ts) == "number" and iso_day(invoice.created_ts) or nil,
          attributes = {
            issuer = helpers.string_value("Anthropic"),
            reference = helpers.string_value(number),
          },
        })
        helpers.mark_saved(key)
      else
        fyde.log.warn(string.format("skipping invoice %s (%s)", number, ok and ("status " .. resp.status) or tostring(resp)))
      end
    end
  end
  fyde.progress.update(#invoices, #invoices)
end

function M.run(params)
  fyde.progress.step("checking_session")
  local orgs = organizations()
  if orgs then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    orgs = login(params)
  end
  download(list_invoices(orgs))
  fyde.progress.step("done")
end

return M
