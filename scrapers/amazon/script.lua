-- Scraper for Amazon.fr: downloads the invoices of the orders.
--
-- Drives `fyde.browser`. The home page shows `#nav-greeting-name` with a session, else
-- the sign-in (`/ap/signin`, opened directly): `#ap_email_login` (formerly `#ap_email`) ->
-- `#continue` -> `#ap_password` (with `[name="rememberMe"]`) -> `#signInSubmit`. Amazon's own outcomes are recognised: the
-- `#auth-error-message-box` alert (bad e-mail/password), the "Cet e-mail est nouveau pour nous"
-- page an unknown e-mail now gets (checked live), an OTP step (`#auth-mfa-otpcode`, sent
-- with `#auth-signin-button`; a code refused again = MFA_FAILED) and captchas (not solvable).
-- Orders: "Vos commandes" (`/gp/css/order-history`), one period per `#time-filter` option,
-- `.js-order-card` cards paginated by `.a-last > a`; each card's invoice popover
-- (`.a-popover-trigger` -> `data-a-popover` url) lists `a[href*="invoice.pdf"]` links, which are
-- downloaded through the browser. Unverified (see README.md).
--
-- Ported from woob's amazon module (2026-12-15, all unconfirmed live): its extra wrong-password
-- messages, and a "Saisissez les caractères" error box (a wrong/needed captcha, not bad
-- credentials); the `/errors/validateCaptcha` bot-check page and `img[alt=captcha]` as
-- captchas; the account switcher (`#ap-account-switcher-container`) the sign-in can show
-- instead of the e-mail field, left through its "add account" link; the new-device check
-- (`#auth-select-device-form` / `form[action=verify]`: pick SMS if offered, send the code, then
-- the OTP step); the app approval page (`/ap/cvf/approval`, `#pollingForm`), waited on for up
-- to 10 minutes like woob; order history URLs with woob's `opt=ab&digitalOrders=1&
-- unifiedOrders=1` (digital orders too), a business account's "all orders" B2B group
-- (`selectedB2BGroupKey`), `div.a-box-group.order` cards and "Facture <n>" links as fallbacks.

local M = {}

local BASE = "https://www.amazon.fr"
local ORDERS_URL = BASE .. "/gp/css/order-history"
-- The home page's `#nav-link-accountList` no longer reliably leads to the sign-in from the
-- webview, so the sign-in page is opened directly.
local SIGNIN_URL = BASE .. "/ap/signin?openid.pape.max_auth_age=0&openid.return_to=https%3A%2F%2Fwww.amazon.fr%2F%3Fref_%3Dnav_signin"
  .. "&openid.identity=http%3A%2F%2Fspecs.openid.net%2Fauth%2F2.0%2Fidentifier_select&openid.assoc_handle=frflex"
  .. "&openid.mode=checkid_setup&openid.claimed_id=http%3A%2F%2Fspecs.openid.net%2Fauth%2F2.0%2Fidentifier_select"
  .. "&openid.ns=http%3A%2F%2Fspecs.openid.net%2Fauth%2F2.0"
local EMAIL_FIELD = "#ap_email_login, #ap_email"
local BAD_CREDENTIALS = {
  "mot de passe est incorrect", "Impossible de trouver un compte", "adresse e-mail ou num\195\169ro de t\195\169l\195\169phone",
  "password is incorrect", "cannot find an account",
  -- woob's WRONGPASS_MESSAGES (browser.py).
  "adresse e-mail est d\195\169j\195\160 utilis\195\169e", "Num\195\169ro de t\195\169l\195\169phone incorrect",
  "mot de passe \195\169taient incorrects",
}
-- woob's WRONG_CAPTCHA_RESPONSE: the error box Amazon shows next to a captcha to (re)type.
local CAPTCHA_MESSAGES = { "Saisissez les caract\195\168res", "Enter the characters" }
local CAPTCHA = { "captcha", selector = "#auth-captcha-image, #captchacharacters, iframe[src*='arkoselabs'], form[action='/errors/validateCaptcha'], img[alt='captcha']" }
local OTP_FIELDS = { "#auth-mfa-otpcode", "input[name='otpCode']", "input[name='code']" }
-- woob's ApprovalPage: "approve the sign-in" from the Amazon app or an e-mail link.
local APPROVAL = { "approval", selector = "#pollingForm, input[name='transactionApprovalStatus'], #resend-approval-form" }
-- woob's SecurityPage: a new device has to pick where the one-time code goes, then send it.
local SEND_CODE = { "send_code", selector = "#auth-select-device-form, form[action='verify']" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains = helpers.contains
local contains_any = helpers.contains_any
local trim = helpers.trim
local ask_code = helpers.ask_code
local sleep = helpers.sleep
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local fill_first = helpers.fill_first
local click_first = helpers.click_first
local browser_save = helpers.browser_save
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved
local url_encode = helpers.url_encode
local absolute = helpers.absolute

local LOGGED_IN = { "logged_in", selector = "#nav-greeting-name, a[href*='/gp/flex/sign-out']" }

local function answer_otp()
  fyde.progress.step("waiting_for_verification_code")
  local field = fill_first(OTP_FIELDS, ask_code("Code de vérification Amazon"))
  click_first({ "#auth-signin-button", "input[type='submit']", "button[type='submit']" })
  if wait_state({ LOGGED_IN, { "otp", selector = field .. ", #auth-error-message-box" } }, 30000) ~= "logged_in" then
    fail(MFA_FAILED, page_text():sub(1, 200))
  end
end

-- woob's `check_app_validation`: the page polls on its own and moves on once the sign-in is
-- approved; woob gives the user 10 minutes.
local function wait_approval()
  fyde.progress.step("waiting_for_verification_code")
  fyde.log.info("Amazon asks to approve this sign-in from the Amazon app or the e-mail it sent")
  if wait_state({ LOGGED_IN }, 600000) ~= "logged_in" then
    fail(MFA_FAILED, "the sign-in was not approved in time")
  end
end

-- woob's `SecurityPage.send_code`: SMS when offered, then the form's own submit.
local function send_code()
  pcall(function()
    if present("input[name='option'][value='sms']") then
      fyde.browser:click("input[name='option'][value='sms']")
    end
  end)
  click_first({ "#auth-send-code", "#auth-select-device-form input[type='submit']", "form[action='verify'] input[type='submit']", "input[type='submit']" })
  local state = wait_state({
    { "otp", selector = table.concat(OTP_FIELDS, ", ") },
    LOGGED_IN,
    APPROVAL,
    CAPTCHA,
  }, 30000)
  if state == "otp" then
    answer_otp()
  elseif state == "approval" then
    wait_approval()
  elseif state == "captcha" then
    error("Amazon asks for a captcha before sending the verification code, which this scraper can't solve")
  elseif state ~= "logged_in" then
    error("Amazon did not show the verification code step - page says: " .. page_text():sub(1, 300))
  end
end

local function login(params)
  fyde.progress.step("logging_in")
  local state = open_and_wait(SIGNIN_URL, {
    { "email", selector = EMAIL_FIELD },
    { "switcher", selector = "#ap-account-switcher-container" },
  }, 30000)
  if state == "switcher" then
    -- woob's `switch_account`: "add an account" leads back to the plain e-mail sign-in.
    fyde.log.info("Amazon shows its account switcher; adding the account")
    if wait_state({ { "add", selector = "#cvf-account-switcher-add-accounts-link" } }, 15000) == "add" then
      fyde.browser:click("#cvf-account-switcher-add-accounts-link")
      state = wait_state({ { "email", selector = EMAIL_FIELD } }, 30000)
    end
  end
  if state ~= "email" then
    error("Amazon sign-in form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  fill_first({ "#ap_email_login", "#ap_email" }, params.username)
  click_first({ "#continue input[type='submit']", "#ap_login_form input[type='submit']", "#continue" })
  -- An unknown e-mail now lands on "Cet e-mail est nouveau pour nous", offering to register
  -- (`#intent-confirmation-form`, posting to /ap/register) instead of an error box.
  state = wait_state({
    { "password", selector = "#ap_password" },
    { "bad", selector = "#auth-error-message-box, #intent-confirmation-form" },
  }, 30000)
  if state == "bad" then
    fail(INVALID_CREDENTIALS, "unknown account")
  elseif state ~= "password" then
    error("Amazon did not show the password step (captcha?) - page says: " .. page_text():sub(1, 300))
  end
  fyde.browser:fill("#ap_password", params.password)
  if present("[name='rememberMe']") then
    fyde.browser:click("[name='rememberMe']")
  end
  fyde.browser:click("#signInSubmit")
  state = wait_state({
    LOGGED_IN,
    { "otp", selector = table.concat(OTP_FIELDS, ", ") },
    { "bad", selector = "#auth-error-message-box" },
    CAPTCHA,
    APPROVAL,
    SEND_CODE,
  }, 30000)
  if state == "bad" then
    local html = page_html()
    -- woob's `LoginPage.get_error_message`: the error box, else an alert heading.
    local box = fyde.html.select(html, "#auth-error-message-box")[1]
    local message = box and trim(box.text) or ""
    if message == "" then
      local heading = fyde.html.select(html, "#auth-error-message-box h4.a-alert-heading, .a-alert-error h4.a-alert-heading")[1]
      message = heading and trim(heading.text) or ""
    end
    if contains_any(message, BAD_CREDENTIALS) then
      fail(INVALID_CREDENTIALS, message)
    end
    -- An unrecognised error next to a captcha to type is that captcha, not the password.
    if contains_any(message, CAPTCHA_MESSAGES) or #fyde.html.select(html, CAPTCHA.selector) > 0 then
      error("Amazon asks for a captcha, which this scraper can't solve: " .. message)
    end
    if present("#ap_password") then
      fail(INVALID_CREDENTIALS, message)
    end
    error("Amazon refused the login: " .. message)
  elseif state == "captcha" then
    error("Amazon asks for a captcha, which this scraper can't solve")
  elseif state == "otp" then
    answer_otp()
  elseif state == "approval" then
    wait_approval()
  elseif state == "send_code" then
    send_code()
  elseif state ~= "logged_in" then
    error("Amazon login did not complete - page says: " .. page_text():sub(1, 300))
  end
end

-- woob's `InvoiceFilesListPage`: invoice links read "Facture <n>" (or "Facture ou note de
-- crédit <n>", "Invoice <n>"); the "Récapitulatif de commande" summary is HTML, not kept.
local function is_invoice_link(link)
  local href = link.attrs.href or ""
  if href:find("invoice.pdf", 1, true) then
    return true
  end
  local text = trim(link.text)
  return text:match("^Facture.-%d+$") ~= nil or text:match("^Invoice.-%d+$") ~= nil
end

local function order_ref(card)
  local ref = fyde.html.select(card.html, "bdi")[1]
  if ref and trim(ref.text) ~= "" then
    return trim(ref.text)
  end
  -- woob reads the span after "N° de commande"; the id itself is a 3-7-7 (or D01-...) number.
  return (card.text or ""):match("([%dD]%d%d%-%d%d%d%d%d%d%d%-%d%d%d%d%d%d%d)") or "commande"
end

local function save_order_invoices(card)
  local ref = order_ref(card)
  for _, trigger in ipairs(fyde.html.select(card.html, ".a-popover-trigger, [data-a-popover]")) do
    local popover = (trigger.attrs["data-a-popover"] or ""):gsub("&quot;", '"')
    local url = popover:match('"url"%s*:%s*"([^"]*invoice[^"]*)"')
    if url then
      fyde.browser:open(BASE .. url:gsub("\\/", "/"):gsub("&amp;", "&"))
      sleep(2000)
      local i, seen = 0, {}
      for _, link in ipairs(fyde.html.select(page_html(), "a[href]")) do
        local href = link.attrs.href
        if is_invoice_link(link) and not seen[href] then
          seen[href] = true
          i = i + 1
          local key = absolute(BASE, href)
          if already_saved(key) then
            fyde.log.debug("skipping " .. ref .. " invoice " .. i .. ": already saved by a previous run")
          elseif browser_save("a[href='" .. href .. "']", ref .. (i > 1 and ("_" .. i) or "") .. "_amazon.pdf", {
            name = "Facture Amazon " .. ref,
          }) then
            mark_saved(key)
          end
        end
      end
    end
  end
end

local ORDER_CARDS = ".js-order-card"
-- woob's `DocumentsPage` item: `div` with both `order` and `a-box-group` classes.
local WOOB_ORDER_CARDS = "div.a-box-group.order, div.a-box-group.order-card"

local function order_cards(html)
  local cards = fyde.html.select(html, ORDER_CARDS)
  if #cards == 0 then
    cards = fyde.html.select(html, WOOB_ORDER_CARDS)
  end
  return cards
end

function M.run(params)
  fyde.progress.step("checking_session")
  if open_and_wait(BASE, { LOGGED_IN, { "login", selector = "#nav-link-accountList, " .. EMAIL_FIELD } }, 30000) == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("listing_documents")
  open_and_wait(ORDERS_URL, { { "orders", selector = "#time-filter, #orderFilter, " .. ORDER_CARDS .. ", " .. WOOB_ORDER_CARDS } }, 30000)
  local html = page_html()
  -- woob's `HistoryPage.get_b2b_group_key`: a business account lists only the buyer's own
  -- orders unless its "Afficher toutes les commandes" group is selected, then passed along.
  local extra = "&opt=ab&digitalOrders=1&unifiedOrders=1"
  for _, option in ipairs(fyde.html.select(html, "select[name='selectedB2BGroupKey'] option")) do
    local key = option.attrs.value
    if key and contains(option.text, "Afficher toutes les commandes") then
      fyde.log.info("business account: listing every buyer's orders")
      open_and_wait(BASE .. "/gp/your-account/order-history/ref=b2b_yo_dd_oma?opt=ab&digitalOrders=1&unifiedOrders=1&selectedB2BGroupKey=" .. url_encode(key),
        { { "orders", selector = "#time-filter, #orderFilter, " .. ORDER_CARDS .. ", " .. WOOB_ORDER_CARDS } }, 30000)
      extra = extra .. "&selectedB2BGroupKey=" .. url_encode(key:match(":(.*)$") or key)
      break
    end
  end
  local periods = {}
  for _, option in ipairs(fyde.html.select(html, "#time-filter option, #orderFilter option")) do
    if option.attrs.value then
      periods[#periods + 1] = option.attrs.value
    end
  end

  fyde.progress.step("downloading_documents")
  local urls = {}
  for _, period in ipairs(periods) do
    -- woob's order-history URL adds `opt=ab&digitalOrders=1&unifiedOrders=1`: digital orders too.
    urls[#urls + 1] = ORDERS_URL .. "?timeFilter=" .. period .. "&orderFilter=" .. period .. extra
  end
  if #urls == 0 then
    -- No period selector found: at least the default listing.
    urls[1] = ORDERS_URL .. "?" .. extra:sub(2)
  end
  for _, first_url in ipairs(urls) do
    local url = first_url
    for _ = 1, 50 do
      open_and_wait(url, { { "orders", selector = ORDER_CARDS .. ", " .. WOOB_ORDER_CARDS .. ", .num-orders" } }, 30000)
      local page = page_html()
      local next_link = fyde.html.select(page, ".a-last > a")[1]
      for _, card in ipairs(order_cards(page)) do
        save_order_invoices(card)
      end
      if not (next_link and next_link.attrs.href) then
        break
      end
      url = absolute(BASE, next_link.attrs.href)
    end
  end
  fyde.progress.step("done")
end

return M
