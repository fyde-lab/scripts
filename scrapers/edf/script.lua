-- Scraper for EDF's customer area (particulier.edf.fr): downloads the electricity bills.
--
-- Drives `fyde.browser` (Akamai Bot Manager; the plain HTTP client isn't an option). Login is a
-- ForgeRock/OpenAM XUI journey on espace-client.edf.fr: `#email` then `#username-next-button`,
-- then `#password2-password-field` and `#password2-next-button`; a `.field-container--error`
-- after either step means bad credentials. A new device then gets a one-time code:
-- HOTPcust3 (`#title-hotp3`) lists the account's e-mail/phone as radios whose labels hold the
-- masked contact (an e-mail one contains "@") - the `otp_channel` parameter picks one - and
-- `#hotpcust3-next-button` sends it; HOTPcust4 takes the code in `#code-seizure__field` and
-- `#hotpcust4-next-button`, a refused/expired code or the send limit being MFA_FAILED
-- (confirmed from a 2026-11 HAR). Every step submits through a hidden OpenAM form: see
-- `fill_step`. Logged in, `mes-documents.html#/factures` is an Angular view listing the bills
-- (`li.edoc-invoice_item`, one `#factureSelection` option per year, a row's date having no
-- year); each row is clicked and its PDF captured through the webview (confirmed 2026-11-19).
-- BROKEN on a restored session: the session is recognised (no second login) and the bills are
-- listed, but each row's `getBillPDF` GET (`/services/rest/document/getDocumentGetXByData`)
-- never answers and the row stays on "Téléchargement..." - only a run that just logged in
-- downloads. Entering via `sasServlet?processus=TDB` instead of the dashboard didn't help.
-- UNCONFIRMED (2026-12): two app runs on 2026-11-22 stayed on the e-mail step after both
-- clicks, with no field error; the report's page text was only the `<noscript>` block, so why
-- is unknown. Each field is now filled until its step's "Suivant" is enabled
-- (`fill_until_enabled`), and XUI's own failure displays (`REFUSED`) end the run with the
-- page's visible text.
-- UNCONFIRMED (2026-12-15, ported from woob's edfparticulier module, browser.py `do_login`): woob
-- ends every login with GETs of `/services/rest/checkuserstatus/getUserStatus` then
-- `/services/rest/openid/checkAuthenticate`, its comment saying the site otherwise answers its
-- REST calls with "invalid session". A restored session never goes through the login journey
-- that makes them, so `prime_rest_session` now opens both in the webview before the bills page,
-- in case that is why the restored session's `getBillPDF` calls hang. Not tested live.

local M = {}

local BASE = "https://particulier.edf.fr"
local HOME_URL = BASE .. "/fr/accueil/espace-client/tableau-de-bord.html"
local BILLS_URL = BASE .. "/fr/accueil/espace-client/mes-documents.html#/factures"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local trim = helpers.trim
local ask_code = helpers.ask_code
local sleep = helpers.sleep
local page_html = helpers.page_html
local page_text = helpers.page_text
local present = helpers.present
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local click_first = helpers.click_first
local browser_save = helpers.browser_save
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved

local LOGGED_IN = { "logged_in", selector = "a.accessPage[href*='factures-et-paiements.html'], a[href*='moduleopenidc.html?logout'], .timeline-header__download" }
local OTP_CHOICE = { "otp_choice", selector = ".auth #title-hotp3" }
local OTP_CODE = { "otp_code", selector = "#code-seizure__field" }
local BAD = { "bad", selector = ".field-container--error" }
-- XUI (main.js) reports a failed REST call as a `#messages` alert and, past the first stage,
-- routes to its failure view (ReturnToLoginTemplate's `data-return-to-login-page` link).
local REFUSED = { "refused", selector = "#messages .alert-danger, [data-return-to-login-page]" }

-- The page's visible text. Every XUI page's body starts with a `<noscript>` "JavaScript requis"
-- block that the HTML parser reads as text, so `page_text` only ever shows that.
local function visible_text()
  local html = page_html():gsub("<noscript.-</noscript>", ""):gsub("<script.-</script>", "")
  local body = fyde.html.select(html, "body")[1]
  return body and body.text or ""
end

-- "email" or "sms" (a few aliases accepted), from the `otp_channel` parameter.
local function otp_channel(params)
  local channel = trim(params.otp_channel or ""):lower()
  if channel == "email" or channel == "e-mail" or channel == "mail" then
    return "email"
  end
  if channel == "sms" or channel == "phone" or channel == "telephone" or channel == "téléphone" then
    return "sms"
  end
  error("EDF: the otp_channel parameter must be \"email\" or \"sms\", got \"" .. tostring(params.otp_channel) .. "\"")
end

-- Each XUI step's visible field is copied by the page's JS into the hidden OpenAM `#idToken1`
-- (with jQuery `.val()`, no event) before it clicks the hidden `#idToken3_0` submit - which
-- XUI's ValidatorsManager keeps `disabled` until `#idToken1` validates on a keyup/change. A
-- real user's keystrokes don't reach it either; filling it ourselves fires that `change`.
local function fill_step(selector, value)
  fyde.browser:fill(selector, value)
  fyde.browser:fill("#idToken1", value)
end

-- A step's "Suivant" does nothing while it has the `disabled` class, which the step's JS
-- (username2.js, password2.js) only drops on an input event from its field: a fill made before
-- that JS is bound leaves it disabled for good. Fills again until it's enabled.
local function fill_until_enabled(selector, value, button)
  for _ = 1, 10 do
    fill_step(selector, value)
    if present(button .. ":not(.disabled)") then
      return
    end
    sleep(1000)
  end
  fyde.log.warn(button .. " is still disabled after filling " .. selector)
end

-- HOTPcust3: picks the radio matching `channel` and sends the code.
local function send_code(channel)
  if wait_state({ { "choices", selector = ".atomx-group-container label[for]" } }, 15000) ~= "choices" then
    fail(MFA_FAILED, "EDF verification page shows no contact to send the code to: " .. visible_text():sub(1, 200))
  end
  local offered = {}
  for _, label in ipairs(fyde.html.select(page_html(), ".atomx-group-container label[for]")) do
    local is_email = label.text:find("@", 1, true) ~= nil
    offered[#offered + 1] = trim(label.text)
    if is_email == (channel == "email") then
      fyde.browser:click("label[for='" .. label.attrs["for"] .. "']")
      fyde.log.info("sending the EDF verification code by " .. channel)
      fyde.browser:click("#hotpcust3-next-button")
      return
    end
  end
  fail(MFA_FAILED, "EDF offers no " .. channel .. " contact for the code (offered: " .. table.concat(offered, ", ") .. ")")
end

-- HOTPcust4: asks for the code and submits it.
local function enter_code()
  fyde.progress.step("waiting_for_verification_code")
  local code = ask_code("Code de vérification EDF")
  fill_step("#code-seizure__field", code)
  fyde.browser:click("#hotpcust4-next-button")
  local state = wait_state({
    LOGGED_IN,
    BAD,
    { "expired", selector = "#msgError3:not(.hide)" },
    { "locked", selector = "#max-tentative:not(.hide)" },
  }, 45000)
  if state ~= "logged_in" then
    fail(MFA_FAILED, "EDF refused the code (" .. tostring(state) .. ")")
  end
end

local function login(params)
  local channel = otp_channel(params)
  fyde.progress.step("logging_in")
  if wait_state({ { "email", selector = ".auth #email, #email" } }, 30000) ~= "email" then
    error("EDF login form not found (bot protection?)")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  -- The XUI form is in the DOM before its JS is wired up: a click that early does nothing.
  sleep(3000)
  if present("#popin_tc_privacy_button") then
    fyde.browser:click("#popin_tc_privacy_button") -- cookie popin: "Continuer sans accepter"
  end
  local after_email = { { "password", selector = "#password2-password-field" }, OTP_CHOICE, BAD, REFUSED }
  fill_until_enabled("#email", params.username, "#username-next-button")
  click_first({ "#username-next-button > span", "#username-next-button" })
  local state = wait_state(after_email, 10000)
  if not state and present("#email") then
    fill_until_enabled("#email", params.username, "#username-next-button")
    click_first({ "#username-next-button > span", "#username-next-button" })
    state = wait_state(after_email, 30000)
  end
  if state == "bad" then
    fail(INVALID_CREDENTIALS, "unknown e-mail")
  end
  if state == "password" then
    fill_until_enabled("#password2-password-field", params.password, "#password2-next-button")
    click_first({ "#password2-next-button > span", "#password2-next-button" })
    state = wait_state({ LOGGED_IN, OTP_CHOICE, OTP_CODE, BAD, REFUSED }, 45000)
    if state == "bad" then
      fail(INVALID_CREDENTIALS)
    end
  end
  if state == "refused" then
    error("EDF refused the login - page says: " .. visible_text():sub(1, 300))
  end
  if state == "otp_choice" then
    send_code(channel)
    state = wait_state({ OTP_CODE, { "locked", selector = ".atomx-notification--error:not(.hide)" } }, 30000)
    if state ~= "otp_code" then
      fail(MFA_FAILED, "EDF did not send the code: " .. visible_text():sub(1, 200))
    end
  end
  if state == "otp_code" then
    enter_code()
  elseif state ~= "logged_in" then
    error("EDF login did not complete - page says: " .. visible_text():sub(1, 300))
  end
end

-- A restored session skips the login journey, and with it the two REST calls woob's
-- edfparticulier (browser.py `do_login`) makes once logged in: `getUserStatus`, then
-- `checkAuthenticate`, without which it says the site rejects later REST calls as an "invalid
-- session". Opens both in the webview (GETs, sharing its cookies); a failure only logs.
local function prime_rest_session()
  for _, path in ipairs({ "/services/rest/checkuserstatus/getUserStatus", "/services/rest/openid/checkAuthenticate" }) do
    local ok, err = pcall(function()
      fyde.browser:open(BASE .. path)
      sleep(1500)
    end)
    if not ok then
      fyde.log.warn("could not open " .. path .. ": " .. tostring(err))
    end
  end
end

-- Saves every bill listed for the currently selected `year` (a row's date has no year: "24 Mars").
local function save_listed_bills(year)
  local html = page_html()
  local saved = 0
  for index, item in ipairs(fyde.html.select(html, "li.edoc-invoice_item")) do
    local kind = fyde.html.select(item.html, ".sublabel")[1]
    local date = fyde.html.select(item.html, ".label")[1]
    local amount = fyde.html.select(item.html, ".price")[1]
    kind = kind and trim(kind.text) or "Facture"
    date = (date and trim(date.text) or tostring(index)) .. (year ~= "" and (" " .. year) or "")
    local key = "edf:" .. kind .. ":" .. date .. ":" .. (amount and trim(amount.text) or "")
    if not already_saved(key) then
      local name = kind .. " EDF " .. date
      local fields = {
        name = name,
        issued_on = helpers.iso_date(date),
        attributes = {
          issuer = helpers.string_value("EDF"),
          -- A bill's price is what it charges; other kinds' (a payment schedule...) isn't a total.
          total_amount = kind:lower():find("^facture") and amount and helpers.amount(amount.text) or nil,
        },
      }
      if browser_save("li.edoc-invoice_item:nth-of-type(" .. index .. ")", name .. ".pdf", fields) then
        mark_saved(key)
        saved = saved + 1
      end
    end
  end
  return saved
end

function M.run(params)
  fyde.progress.step("checking_session")
  if open_and_wait(HOME_URL, { LOGGED_IN, { "login", selector = "#email" } }, 45000) == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
    prime_rest_session()
  else
    login(params)
  end

  fyde.progress.step("listing_documents")
  if open_and_wait(BILLS_URL, { { "bills", selector = "li.edoc-invoice_item" } }, 45000) ~= "bills" then
    fyde.log.warn("no EDF bill listed - page says: " .. page_text():sub(1, 300))
    fyde.progress.step("done")
    return
  end
  -- One option per year, the first (selected on load) being the latest.
  local years = {}
  for _, option in ipairs(fyde.html.select(page_html(), "#factureSelection option")) do
    years[#years + 1] = { value = option.attrs.value, label = (option.text .. " " .. (option.attrs.value or "")):match("%d%d%d%d") or "" }
  end

  fyde.progress.step("downloading_documents")
  local saved = save_listed_bills(years[1] and years[1].label or "")
  for i = 2, #years do
    fyde.browser:fill("#factureSelection", years[i].value)
    sleep(3000)
    wait_state({ { "bills", selector = "li.edoc-invoice_item" } }, 15000)
    saved = saved + save_listed_bills(years[i].label)
  end
  fyde.log.info("saved " .. saved .. " new EDF bill(s)")
  fyde.progress.step("done")
end

return M
