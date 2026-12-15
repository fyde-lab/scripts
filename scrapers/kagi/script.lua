-- Kagi (https://kagi.com): subscription invoices (full history).
--
-- Login: kagi.com delegates to its Zitadel SSO at account.kagi.com (`/oauth2?service=zitadel`),
-- whose login UI is SvelteKit with plain `<form method="POST">` actions (`/loginname?/email`,
-- `/loginname?/password`), so it runs over `fyde.http`. SvelteKit rejects form POSTs whose
-- `Origin` doesn't match, hence the explicit `Origin` header. `login_hint` skips the e-mail step
-- for a known account (an unknown one is sent back to it, and rejected there). Kagi's own session
-- cookies rotate: replaying an older jar (after a run that failed past login, so never saved
-- the new ones) is treated as revoked, and a login on top of it bounces through /signup back to
-- the login page, so login() drops them first. MFA is handled generically (untested).
--
-- Documents: kagi.com/billing/portal 302s to a one-time Stripe customer portal URL
-- (billing.stripe.com/p/session?secret=...), a client-rendered app, opened in `fyde.browser`
-- (needs no kagi.com cookie). Its "Invoice history" rows link Stripe hosted invoices
-- (invoice.stripe.com/i/<acct>/<token>), whose PDF is pay.stripe.com/invoice/<acct>/<token>/pdf.
-- The token embeds an expiry and changes on every page load, so documents are deduplicated on the
-- invoice secret it encodes (base64 "<acct>,<invoice secret>,<expiry>"). Rows show "Nov 19"
-- without a year: years are counted back from /settings/billing's last payment date. If the
-- portal fails, /settings/billing's own link to the latest invoice is used instead.

local M = {}

local helpers = fyde.helpers
local fail = helpers.fail
local contains = helpers.contains
local trim = helpers.trim

local BASE = "https://kagi.com"
local BILLING = BASE .. "/settings/billing"
local SSO = "https://account.kagi.com"
local FORM_HEADERS = { Origin = SSO, Referer = SSO .. "/" }
local INVOICE_LINK = 'a[href*="invoice.stripe.com/i/"]'
local VIEW_MORE = '[data-testid="view-more-button"]'

local MONTHS = {
  "janvier", "février", "mars", "avril", "mai", "juin",
  "juillet", "août", "septembre", "octobre", "novembre", "décembre",
}
local MONTH_INDEX = {
  Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6,
  Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12,
}

local function is_logged_in(page)
  return page.status == 200
    and page.url:find("^https://kagi%.com/settings/billing") ~= nil
    and contains(page.body, 'href="/logout"')
end

local function on_sso(page)
  return page.url:find("^https://account%.kagi%.com/") ~= nil
end

local function page_error(page)
  for _, sel in ipairs({ '[role="alert"]', ".text-accent-error", ".text-red-500", ".error" }) do
    local node = fyde.html.select(page.body, sel)[1]
    if node and trim(node.text) ~= "" then
      return trim(node.text)
    end
  end
  return nil
end

-- Posts the first form on `page` that has an input named `input_name`, with `values` filled in
-- over its own fields (unchecked checkboxes left out, like a browser).
local function submit(page, input_name, values)
  for _, form in ipairs(fyde.html.select(page.body, "form")) do
    if helpers.has(form.html, 'input[name="' .. input_name .. '"]') then
      local fields = {}
      for _, input in ipairs(fyde.html.select(form.html, "input[name]")) do
        local kind = (input.attrs.type or "text"):lower()
        if (kind ~= "checkbox" and kind ~= "radio") or input.attrs.checked then
          fields[input.attrs.name] = input.attrs.value or ""
        end
      end
      for name, value in pairs(values) do
        fields[name] = value
      end
      local action = helpers.absolute(page.url, form.attrs.action)
      local resp = fyde.http.post_form(action, fields, FORM_HEADERS)
      fyde.log.debug(string.format("POST %s -> %d %s", action, resp.status, resp.url))
      return resp
    end
  end
  error("no form with a '" .. input_name .. "' field on " .. page.url)
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.http.set_cookie(BASE, "kagi_session=; Domain=kagi.com; Path=/; Max-Age=0")
  fyde.http.set_cookie(BASE, "_kagi_search_=; Path=/; Max-Age=0")
  local page = fyde.http.get(
    BASE .. "/oauth2?service=zitadel&login_hint=" .. helpers.url_encode(params.username) .. "&r=/settings/billing"
  )
  if not on_sso(page) then
    error("expected the account.kagi.com login page, got " .. page.status .. " " .. page.url)
  end

  -- E-mail step (skipped when login_hint is honoured).
  if not helpers.has(page, 'input[name="password"]') and helpers.has(page, 'input[name="loginName"]') then
    fyde.log.info("LOGIN_PAGE_FOUND")
    page = submit(page, "loginName", { loginName = params.username })
    if on_sso(page) and not helpers.has(page, 'input[name="password"]') then
      fyde.log.warn("e-mail step rejected: " .. tostring(page_error(page)))
      fail(helpers.INVALID_CREDENTIALS)
    end
  end

  if not helpers.has(page, 'input[name="password"]') then
    error("no password form on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  page = submit(page, "password", {
    loginName = params.username,
    password = params.password,
    rememberMe = "on",
  })

  if on_sso(page) and helpers.has(page, 'input[name="password"]') then
    fyde.log.warn("password rejected: " .. tostring(page_error(page)))
    fail(helpers.INVALID_CREDENTIALS)
  end

  -- One-time code (TOTP/e-mail/SMS).
  if on_sso(page) and helpers.has(page, 'input[name="code"]') then
    fyde.progress.step("waiting_for_verification_code")
    local code = helpers.ask_code("Code de vérification Kagi")
    page = submit(page, "code", { code = code })
    if on_sso(page) and helpers.has(page, 'input[name="code"]') then
      fail(helpers.MFA_FAILED)
    end
  end

  if not is_logged_in(page) then
    page = fyde.http.get(BILLING)
  end
  if not is_logged_in(page) then
    error("login did not reach the billing page: " .. page.status .. " " .. page.url)
  end
  return page
end

-- { acct, token, id } for a Stripe hosted-invoice link, `id` being the invoice secret encoded
-- in the token (stable across page loads, unlike the token itself).
local function parse_invoice_link(href)
  href = (href or ""):gsub("&amp;", "&")
  local acct, token = href:match("^https://invoice%.stripe%.com/i/([^/]+)/([^/?#]+)")
  if not acct then
    return nil
  end
  -- token = "live_" .. base64("<acct>,<invoice secret>,<expiry>") .. checksum
  local encoded = token:match("^%a+_(.+)$") or token
  local id = helpers.base64url_decode(encoded):match("^acct_%w+,([%w_]+),")
  if not id then
    fyde.log.warn("could not decode a Stripe invoice token, it may be downloaded again next run")
  end
  return { acct = acct, token = token, id = id or token }
end

-- The billing page's "Last payment was ... on YYYY-MM-DD" (or next renewal) date.
local function anchor_date(billing_html)
  local y, m, d = billing_html:match("Last payment was.-on%s*<b>(%d%d%d%d)%-(%d%d)%-(%d%d)</b>")
  if not y then
    y, m, d = billing_html:match("Next renewal is%s*<b>(%d%d%d%d)%-(%d%d)%-(%d%d)</b>")
  end
  if not y then
    return nil
  end
  return { year = tonumber(y), month = tonumber(m), day = tonumber(d) }
end

-- Opens the Stripe customer portal in the webview, expands the whole invoice history ("View more
-- invoices" until it disappears) and returns
-- its rendered HTML, or nil if it can't be reached.
local function portal_html(params)
  local resp = fyde.http.get(BASE .. "/billing/portal")
  if on_sso(resp) and helpers.has(resp, 'input[name="password"]') then
    fyde.log.info("billing portal asks to re-authenticate")
    resp = submit(resp, "password", { loginName = params.username, password = params.password })
  end
  if not resp.url:find("^https://billing%.stripe%.com/p/session") then
    fyde.log.warn("billing portal not reached: " .. resp.status .. " " .. resp.url)
    return nil
  end
  if not helpers.open_and_wait(resp.url, { { "invoices", selector = INVOICE_LINK } }, 30000) then
    fyde.log.warn("no invoice link in the billing portal")
    return nil
  end
  -- "View more invoices" appends the next page of rows; click it until it's gone.
  local html = helpers.page_html()
  for _ = 1, 50 do
    if not helpers.has(html, VIEW_MORE) then
      break
    end
    local rows = #fyde.html.select(html, INVOICE_LINK)
    fyde.browser:click(VIEW_MORE)
    local grown = false
    for _ = 1, 15 do
      helpers.sleep(1000)
      html = helpers.page_html()
      if #fyde.html.select(html, INVOICE_LINK) > rows then
        grown = true
        break
      end
    end
    if not grown then
      fyde.log.warn("'View more invoices' added no row, stopping at " .. rows)
      break
    end
  end
  return html
end

-- Portal rows ("Nov 19 $12.00 Paid Kagi Professional", newest first) -> invoices with dates.
local function portal_invoices(html, anchor)
  local invoices = {}
  local year = anchor and anchor.year
  local prev_month = anchor and anchor.month
  for _, link in ipairs(fyde.html.select(html, INVOICE_LINK)) do
    local inv = parse_invoice_link(link.attrs.href)
    local text = trim(link.text)
    local mon, day = text:match("^(%a%a%a)%a*%.?%s+(%d%d?)")
    local month = mon and MONTH_INDEX[mon]
    local explicit_year = text:match("^%a+%.?%s+%d%d?,%s*(%d%d%d%d)")
    -- "$12.00": Kagi bills in US dollars.
    local dollars = text:match("%$%s*([%d,]*%d%.?%d*)")
    if inv and dollars then
      inv.amount = helpers.amount((dollars:gsub(",", "")), "USD")
    end
    if inv and month then
      if explicit_year then
        year = tonumber(explicit_year)
      elseif year and prev_month and month > prev_month then
        year = year - 1
      end
      prev_month = month
      if year then
        inv.date = { year = year, month = month, day = tonumber(day) }
      end
      table.insert(invoices, inv)
    elseif inv then
      fyde.log.warn("invoice row without a date: " .. text)
      table.insert(invoices, inv)
    end
  end
  return invoices
end

local function save_invoice(inv)
  local key = "stripe-invoice:" .. inv.id
  if helpers.already_saved(key) then
    fyde.log.debug("skipping invoice " .. inv.id .. ": already saved by a previous run")
    return
  end
  local name, file = "Facture Kagi", "kagi_" .. inv.id:sub(1, 12)
  if inv.date then
    name = "Facture Kagi " .. MONTHS[inv.date.month] .. " " .. inv.date.year
    file = string.format("kagi_%04d-%02d-%02d", inv.date.year, inv.date.month, inv.date.day)
  end
  local url = "https://pay.stripe.com/invoice/" .. inv.acct .. "/" .. inv.token .. "/pdf?s=ap"
  local resp = fyde.http.download(url)
  if resp.status == 200 and (resp.body or ""):sub(1, 4) == "%PDF" then
    fyde.save_document(helpers.sanitize(file .. ".pdf"), resp.body, {
      name = name,
      issued_on = inv.date and helpers.iso_date(string.format("%d/%d/%d", inv.date.day, inv.date.month, inv.date.year)) or nil,
      attributes = {
        issuer = helpers.string_value("Kagi"),
        total_amount = inv.amount,
      },
    })
    helpers.mark_saved(key)
  else
    fyde.log.warn(string.format("skipping %s (status %d, content-type %s)", file, resp.status, tostring(resp.content_type)))
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local page = fyde.http.get(BILLING)
  if is_logged_in(page) then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    page = login(params)
  end

  fyde.progress.step("listing_documents")
  local anchor = anchor_date(page.body)
  local invoices = {}
  local portal = portal_html(params)
  if portal then
    invoices = portal_invoices(portal, anchor)
  end
  if #invoices == 0 then
    local link = fyde.html.select(page.body, "a.billing_box_invoice_link")[1]
    local inv = link and parse_invoice_link(link.attrs.href)
    if inv then
      inv.date = anchor
      invoices = { inv }
    end
  end
  fyde.log.info(#invoices .. " invoice(s) found")

  fyde.progress.step("downloading_documents")
  for i, inv in ipairs(invoices) do
    fyde.progress.update(i - 1, #invoices)
    save_invoice(inv)
  end
  fyde.progress.update(#invoices, #invoices)

  fyde.progress.step("done")
end

return M
