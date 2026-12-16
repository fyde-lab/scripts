-- Scraper for Sosh (Orange's online brand) customer area (espace-client.orange.fr?sosh=): downloads
-- the mobile and internet bills of every Sosh contract.
--
-- Sosh shares Orange's login and bills logic, so it drives `fyde.browser` too and
-- this is the `orange` scraper with Sosh's home URL. Login on login.orange.fr is a two-step React form: `#login` (then submit), then `#password` (then submit), with possible
-- detours the original implementation handled - "choose other account" (`[data-testid=choose-other-account]`),
-- "stay connected" (`button[data-testid="button-keepconnected"]`), a reload button, a captcha
-- (`div[class*="captcha_responseContainer"]`, not solvable here) or Mobile Connect
-- (`button[data-testid="submit-mc"]`, an approval on the phone). Contracts are listed on
-- `/accueil` (`ecm-section-bill`); each has `/facture-paiement/<cid>` whose
-- "historique des factures" lists the PDFs (`/ecd_wp/facture/v1.0/pdf...`). The original implementation read
-- those lists from intercepted API answers; this port clicks the download links instead.
-- Unverified (see README.md).
--
-- Ported from woob's orange module (browser.py, pages/bills.py; it covers Sosh accounts too),
-- unconfirmed by a live run:
--   - when the login page shows the captcha, it is reloaded once before waiting for a human:
--     woob's `go_on_login_page` says the first answer sets "trust"/datadome cookies that let
--     the retry through;
--   - bills from Orange's JSON APIs through `fyde.http` (`X-Orange-Caller-Id: ECQ`): active
--     contracts (`cid`, `offerName`) from `/ecd_wp/portfoliomanager/contracts/users/current`,
--     each one's `billsHistory.billList` (`date`, `amount` in cents, `hrefPdf`) from
--     `/ecd_wp/facture/v2.0/billsAndPaymentInfos/users/current/contracts/<cid>` (412: the user
--     doesn't own it), the PDF at `/ecd_wp/facture/v1.0/pdf<hrefPdf>` (404 without the header).
--     Only for contracts whose "historique des factures" page listed no PDF link. `fyde.http`
--     only holds the webview's cookies from the previous run's end, so this can only work on a
--     run that reused a session; otherwise it logs why and stops.

local M = {}

local LOGIN_URL = "https://login.orange.fr/"
local HOME_URL = "https://espace-client.orange.fr/accueil?sosh="
local CLIENT = "https://espace-client.orange.fr"
local BRAND = "Sosh"
local BAD_CREDENTIALS = { "non reconnu", "mot de passe incorrect", "identifiant ou mot de passe", "identifiant incorrect", "n'est pas reconnu", "compte est bloqu" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local contains_any = helpers.contains_any
local trim = helpers.trim
local sanitize = helpers.sanitize
local ask_code = helpers.ask_code
local sleep = helpers.sleep
local page_html = helpers.page_html
local present = helpers.present
local page_text = helpers.page_text
local wait_state = helpers.wait_state
local open_and_wait = helpers.open_and_wait
local click_first = helpers.click_first
local browser_save = helpers.browser_save
local already_saved = helpers.already_saved
local mark_saved = helpers.mark_saved
local absolute = helpers.absolute
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf

local LOGGED_IN = { "logged_in", selector = "ecm-section-bill, a[href*='/facture-paiement/']" }

-- `#btnSubmit` is a web component wrapping the real button: clicking it doesn't submit.
local function submit()
  click_first({ "button[data-testid='submit-login']", "button[data-testid='submit-password']", "button[type='submit']", "#btnSubmit" })
end

-- A refused identifier/password only shows in the page title (e.g. "Identifiant non reconnu -
-- Identification Orange"), which `wait_state`'s text check (the body) doesn't see.
local function wait_step(states, timeout_ms)
  local waited = 0
  repeat
    local state = wait_state(states, 1000)
    if state then
      return state
    end
    local title = fyde.html.select(page_html(), "title")[1]
    if title and contains_any(title.text, BAD_CREDENTIALS) then
      return "bad"
    end
    waited = waited + 1000
  until waited >= timeout_ms
  return nil
end

-- login.orange.fr answers a fresh session with its visual anti-robot check ("Contrôle
-- anti-robots visuel": pick the images of a category) before the login form. The script never
-- touches it: it gives a human `CAPTCHA_TIMEOUT_MS` to solve it in a `--visible` window, then
-- carries on with the login form, or fails with an explicit captcha error.
local CAPTCHA = { "captcha", selector = "div[class*='captcha_responseContainer']" }
local CAPTCHA_TIMEOUT_MS = 120000

local function wait_past_captcha(states, timeout_ms)
  local all = { CAPTCHA }
  for _, state in ipairs(states) do
    all[#all + 1] = state
  end
  local state = wait_state(all, timeout_ms)
  if state ~= "captcha" then
    return state
  end
  -- woob's `go_on_login_page`: reloading once, with the cookies the first answer set, may get
  -- past the captcha without solving it (unconfirmed here).
  fyde.log.info("captcha shown: reloading the login page once before asking for a human")
  fyde.browser:open(LOGIN_URL)
  sleep(1500)
  state = wait_state(all, timeout_ms)
  if state and state ~= "captcha" then
    return state
  end
  fyde.progress.step("waiting_for_captcha")
  fyde.log.warn(BRAND .. " shows a visual captcha; it must be solved by hand in the browser window (--visible)")
  state = wait_state(states, CAPTCHA_TIMEOUT_MS)
  if not state then
    error(BRAND .. " asks for a captcha - run with --visible and solve it in the browser window")
  end
  return state
end

local function login(params)
  fyde.progress.step("logging_in")
  fyde.browser:open(LOGIN_URL)
  sleep(1500)
  local state = wait_past_captcha({
    { "other", selector = "[data-testid='choose-other-account']" },
    { "login", selector = "#login" },
    { "password", selector = "#password" },
  }, 30000)
  if state == "other" then
    fyde.browser:click("[data-testid='choose-other-account']")
    state = wait_state({ { "login", selector = "#login" } }, 20000)
  end
  if not state then
    error(BRAND .. " login form not found")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  if present("#didomi-notice-disagree-button") then
    fyde.browser:click("#didomi-notice-disagree-button")
  end
  if state == "login" then
    fyde.browser:fill("#login", params.username)
    submit()
    state = wait_step({
      { "password", selector = "#password" },
      { "mobile_connect", selector = "button[data-testid='submit-mc']" },
      { "bad", text = BAD_CREDENTIALS },
      { "captcha", selector = "div[class*='captcha_responseContainer']" },
    }, 30000)
  end
  if state == "bad" then
    fail(INVALID_CREDENTIALS, "login refused")
  elseif state == "captcha" then
    error(BRAND .. " asks for a captcha")
  elseif state == "mobile_connect" then
    fyde.browser:click("button[data-testid='submit-mc']")
    ask_code("Validez la connexion Mobile Connect sur votre téléphone, puis répondez OK")
  elseif state == "password" then
    fyde.browser:fill("#password", params.password)
    if present("#remember") then
      fyde.browser:click("#remember")
    end
    submit()
  else
    error(BRAND .. " login did not show the password step")
  end
  state = wait_step({
    { "keep", selector = "button[data-testid='button-keepconnected']" },
    { "bad", text = BAD_CREDENTIALS },
    { "captcha", selector = "div[class*='captcha_responseContainer']" },
    { "done", text = { "Espace client", "Mon compte" } },
  }, 30000)
  if state == "bad" then
    fail(INVALID_CREDENTIALS, "password refused")
  elseif state == "captcha" then
    error(BRAND .. " asks for a captcha")
  elseif state == "keep" then
    fyde.browser:click("button[data-testid='button-keepconnected']")
  end
  if open_and_wait(HOME_URL, { LOGGED_IN, { "login", selector = "#login, #password" } }, 45000) ~= "logged_in" then
    if state == "mobile_connect" then
      fail(MFA_FAILED, "Mobile Connect was not approved")
    end
    if present("#password") then
      fail(INVALID_CREDENTIALS, "still on the password step")
    end
    error(BRAND .. " login did not complete - page says: " .. page_text():sub(1, 300))
  end
end

-- Bills: each contract's "historique des factures"; returns how many PDF links it listed.
local function save_bills(cid)
  open_and_wait(CLIENT .. "/facture-paiement/" .. cid .. "/historique-des-factures", { { "bills", selector = "a[href*='pdf'], button[data-e2e*='download']" } }, 30000)
  for _ = 1, 10 do
    if not present("button[data-e2e='bh-more-bills'], #plus-de-factures") then
      break
    end
    click_first({ "button[data-e2e='bh-more-bills']", "#plus-de-factures" })
    sleep(2000)
  end
  local links = fyde.html.select(page_html(), "a[href*='pdf']")
  for i, link in ipairs(links) do
    local href = link.attrs.href
    if already_saved(href) or already_saved(absolute(CLIENT, href)) then
      fyde.log.debug("skipping bill " .. href .. ": already saved by a previous run")
    else
      local label = trim(link.text) ~= "" and trim(link.text) or tostring(i)
      if browser_save("a[href='" .. href .. "']", cid .. "_" .. sanitize(label) .. "_" .. BRAND:lower() .. ".pdf", {
        name = "Facture " .. BRAND .. " " .. label,
        -- Sosh is Orange's brand: its bills are Orange's.
        attributes = { issuer = helpers.string_value("Orange") },
      }) then
        mark_saved(href)
      end
    end
  end
  return #links
end

-- woob's orange module (unconfirmed, see the header): bills through Orange's JSON APIs.
local API_HEADERS = { Accept = "application/json", ["X-Orange-Caller-Id"] = "ECQ" }
local CONTRACTS_API = CLIENT .. "/ecd_wp/portfoliomanager/contracts/users/current?filter=telco,security"
local BILLS_API = CLIENT .. "/ecd_wp/facture/v2.0/billsAndPaymentInfos/users/current/contracts/"
local PDF_PATH = "/ecd_wp/facture/v1.0/pdf"

local function id_string(value)
  return type(value) == "number" and string.format("%d", value) or trim(tostring(value or ""))
end

local function api_json(url, headers)
  local ok, resp = pcall(fyde.http.get, url, headers)
  if not ok then
    fyde.log.info("Orange API " .. url .. " failed: " .. tostring(resp))
    return nil, nil
  end
  return json_or_nil(resp.body), resp.status
end

-- woob's `ContractsApiPage`: active (`status` "actif") contracts; PRO ones use other APIs.
local function api_contracts()
  local doc, status = api_json(CONTRACTS_API, {
    Accept = "application/json;version=1",
    ["X-Orange-Caller-Id"] = "ECQ",
    ["X-Orange-Origin-ID"] = "ECQ",
  })
  if type(doc) ~= "table" or type(doc.contracts) ~= "table" then
    fyde.log.info("Orange contracts API gave no contract list (HTTP " .. tostring(status) .. ")")
    return nil
  end
  local contracts = {}
  for _, contract in ipairs(doc.contracts) do
    contract = type(contract) == "table" and contract or {}
    local telco = type(contract.telco) == "table" and contract.telco or {}
    if contract.cid ~= nil and tostring(contract.status or ""):lower() == "actif" and telco.marketType ~= "PRO" then
      contracts[#contracts + 1] = {
        cid = id_string(contract.cid),
        offer = type(contract.offerName) == "string" and trim(contract.offerName) or "",
      }
    end
  end
  return contracts
end

local function euros(cents)
  cents = tonumber(cents)
  return cents and (string.format("%.2f", cents / 100):gsub("%.", ",") .. " €") or nil
end

-- woob's `BillsApiParPage`: one contract's bill history; each PDF needs the caller-id header.
local function save_api_bills(cid, offer)
  local doc, status = api_json(BILLS_API .. cid, API_HEADERS)
  if status == 412 then
    fyde.log.info("contract " .. cid .. ": its bills belong to another account holder")
    return
  end
  local history = type(doc) == "table" and type(doc.billsHistory) == "table" and doc.billsHistory or {}
  if type(history.billList) ~= "table" then
    fyde.log.info("contract " .. cid .. ": the bills API gave no bill list (HTTP " .. tostring(status) .. ")")
    return
  end
  fyde.log.info("contract " .. cid .. ": " .. #history.billList .. " bill(s) listed by the API")
  for _, bill in ipairs(history.billList) do
    local href = type(bill) == "table" and type(bill.hrefPdf) == "string" and bill.hrefPdf or nil
    local url = href and CLIENT .. PDF_PATH .. href
    if url and not already_saved(PDF_PATH .. href) then
      local date = type(bill.date) == "string" and bill.date:match("^(%d%d%d%d%-%d%d%-%d%d)") or ""
      local amount = euros(bill.amount)
      local name = "Facture " .. BRAND .. (offer ~= "" and " " .. offer or "")
        .. (date ~= "" and " du " .. date or "") .. (amount and " - " .. amount or "")
      local ok, err = pcall(save_pdf, url, sanitize(cid .. "_" .. (date ~= "" and date or "facture") .. "_" .. BRAND:lower()) .. ".pdf", {
        name = name,
        attributes = { issuer = helpers.string_value("Orange") },
      }, { ["X-Orange-Caller-Id"] = "ECQ" })
      if not ok then
        fyde.log.warn("could not download the " .. date .. " bill of contract " .. cid .. ": " .. tostring(err))
      end
    end
  end
end

-- Bills of every contract whose browser page listed no PDF (`found[cid]` 0), or that the home
-- page didn't list at all.
local function save_bills_from_api(cids, found)
  local contracts = api_contracts()
  if not contracts then
    return
  end
  local offers, todo = {}, {}
  for _, cid in ipairs(cids) do
    if found[cid] == 0 then
      todo[#todo + 1] = cid
    end
  end
  for _, contract in ipairs(contracts) do
    offers[contract.cid] = contract.offer
    if found[contract.cid] == nil then
      found[contract.cid] = 0
      todo[#todo + 1] = contract.cid
    end
  end
  for _, cid in ipairs(todo) do
    save_api_bills(cid, offers[cid] or "")
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  if open_and_wait(HOME_URL, { LOGGED_IN, { "login", selector = "#login, #password, [data-testid='choose-other-account']" } }, 45000) == "logged_in" then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("downloading_documents")
  sleep(3000)
  local contracts, seen = {}, {}
  for _, link in ipairs(fyde.html.select(page_html(), "a[href*='/facture-paiement/']")) do
    local cid = (link.attrs.href or ""):match("/facture%-paiement/([%w%-]+)")
    if cid and not seen[cid] then
      seen[cid] = true
      contracts[#contracts + 1] = cid
    end
  end
  local found = {}
  for _, cid in ipairs(contracts) do
    found[cid] = save_bills(cid)
  end
  -- Never fails the run: the page path above has already run.
  local ok, err = pcall(save_bills_from_api, contracts, found)
  if not ok then
    fyde.log.warn("Orange bills API path failed: " .. tostring(err))
  end
  fyde.progress.step("done")
end

return M
