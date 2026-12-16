-- Scraper for GitHub (github.com): downloads the billing receipts of the account (or of an
-- organization).
--
-- A session is valid when `/pulls`
-- answers. Login posts the page's `form` (login/password) from
-- `/login`; landing on `/sessions/two-factor` means a 2FA code is required (posted as
-- `app_otp` from that page's form - landing back on `https://github.com/` means success, so
-- anything else is MFA_FAILED), landing on `https://github.com/` means logged in, anything
-- else bad credentials. GitHub may also send a device-verification e-mail code
-- (`/sessions/verified-device`, `otp` field), handled the same way. An account using GitHub
-- Mobile lands on `/sessions/two-factor/mobile` instead (seen in a 2026-11-22 report): no code
-- there, the page polls `#github-mobile-authenticate-form` to the `data-poll-url` element's URL
-- (POST, JSON `status`: STATUS_ACTIVE pending, STATUS_APPROVED, STATUS_EXPIRED/REJECTED), then
-- reloads itself with `redirect=true` once approved (from GitHub's public core JS bundle). The
-- user approves in the app and answers the question, which is then polled; an answer that is a
-- 6-digit code goes to the authenticator-app page (`/sessions/two-factor/app`) instead. The
-- mobile flow was built from the JS alone and is unverified (no real account). Receipts:
-- `/account/billing/history` (or `/organizations/<org>/billing/history` when the optional
-- `organization` parameter names an org the account follows), `.payment-history .succeeded` and
-- `.refunded` rows (`td.id code`, `td.date time[title]`, `td.receipt a`). GitHub's billing
-- pages have since been redesigned, so these selectors may be outdated. Unverified (see
-- README.md).

local M = {}

local BASE = "https://github.com"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local trim = helpers.trim
local ask_code = helpers.ask_code
local submit_form = helpers.submit_form
local has = helpers.has
local save_pdf = helpers.save_pdf
local read_form = helpers.read_form
local absolute = helpers.absolute
local json_or_nil = helpers.json_or_nil
local url_encode = helpers.url_encode

local function handle_code(page)
  local path = page.url:match("^https://github%.com(/sessions/[%w%-]+)")
  local field = path == "/sessions/verified-device" and "otp" or "app_otp"
  local code = ask_code("Code de vérification GitHub")
  local resp = submit_form(page, "form[action*='" .. path .. "'], form", { [field] = code })
  if resp.url ~= BASE .. "/" then
    fail(MFA_FAILED, "landed on " .. resp.url)
  end
end

local function meta(page, name)
  local tag = fyde.html.select(page.body, "meta[name='" .. name .. "']")[1]
  return tag and tag.attrs.content or nil
end

-- GitHub Mobile approval (`/sessions/two-factor/mobile`), as its page's JS does it: POST the
-- form to the poll URL with the page's fetch headers, read `status`, and on approval reload the
-- page with `redirect=true`, which ends the login. Without a sleep in plain HTTP, each poll waits
-- on the user's answer to the question; a 6-digit answer is an authenticator-app code instead.
local function handle_mobile(page)
  local action, fields = read_form(page, "#github-mobile-authenticate-form, form[action*='mobile_poll']")
  if not action then
    error("GitHub Mobile approval form not found on " .. page.url)
  end
  local poller = fyde.html.select(page.body, "[data-poll-url]")[1]
  local poll_url = poller and absolute(page.url, poller.attrs["data-poll-url"]) or action
  local csrf = fyde.html.select(page.body, "#github-mobile-authenticate-form .js-data-url-csrf")[1]
  local headers = {
    ["Accept"] = "application/json",
    ["X-Requested-With"] = "XMLHttpRequest",
    ["Scoped-CSRF-Token"] = csrf and csrf.attrs.value or fields.authenticity_token,
    ["X-Fetch-Nonce"] = meta(page, "fetch-nonce"),
    ["X-GitHub-Client-Version"] = meta(page, "release"),
  }
  local prompt = fyde.html.select(page.body, "#github-mobile-authenticate-prompt")[1]
  local number = prompt and prompt.text:match("%f[%d](%d%d?%d?)%f[%D]")
  local question = "Approuvez la connexion dans l'application GitHub Mobile"
    .. (number and (" (nombre " .. number .. ")") or "")
    .. ", puis répondez OK, ou saisissez un code de votre application d'authentification"
  for _ = 1, 5 do
    local ok, answer = pcall(fyde.input.ask, question)
    if not ok or type(answer) ~= "string" then
      fail(MFA_FAILED, "GitHub Mobile approval unanswered")
    end
    answer = answer:gsub("%s", "")
    if answer:match("^%d%d%d%d%d%d$") then
      local link = fyde.html.select(page.body, "a[href*='/sessions/two-factor/app']")[1]
      local app = fyde.http.get(link and absolute(page.url, link.attrs.href) or (BASE .. "/sessions/two-factor/app"))
      if not has(app, "input[name='app_otp']") then
        fail(MFA_FAILED, "no authenticator-app code form on " .. app.url)
      end
      local resp = submit_form(app, "form[action*='/sessions/two-factor'], form", { app_otp = answer })
      if resp.url ~= BASE .. "/" then
        fail(MFA_FAILED, "landed on " .. resp.url)
      end
      return
    end
    local poll = fyde.http.post_form(poll_url, fields, headers)
    local status = poll.status == 200 and (json_or_nil(poll.body) or {}) or {}
    if status.status == "STATUS_APPROVED" then
      local url = page.url .. (page.url:find("?", 1, true) and "&" or "?") .. "redirect=true"
      if status.sign_in_method then
        url = url .. "&sign_in_method=" .. url_encode(status.sign_in_method)
      end
      local resp = fyde.http.get(url)
      if resp.url ~= BASE .. "/" then
        fail(MFA_FAILED, "landed on " .. resp.url .. " after GitHub Mobile approval")
      end
      return
    elseif status.status == "STATUS_EXPIRED" or status.status == "STATUS_REJECTED" then
      fail(MFA_FAILED, "GitHub Mobile answered " .. status.status)
    end
    fyde.log.info("GitHub Mobile approval pending (" .. tostring(status.status or poll.status) .. ")")
  end
  fail(MFA_FAILED, "GitHub Mobile approval never came through")
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(BASE .. "/login")
  if not has(page, "input[name='password']") then
    error("GitHub login form not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = submit_form(page, "form[action='/session'], form", { login = params.username, password = params.password })
  if has(resp, "#github-mobile-authenticate-form") or resp.url:find("/sessions/two-factor/mobile", 1, true) then
    fyde.progress.step("waiting_for_verification_code")
    handle_mobile(resp)
  elseif resp.url:find("/sessions/two-factor", 1, true) or resp.url:find("/sessions/verified-device", 1, true) then
    fyde.progress.step("waiting_for_verification_code")
    handle_code(resp)
  elseif resp.url ~= BASE .. "/" then
    fail(INVALID_CREDENTIALS, "landed on " .. resp.url)
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local pulls = fyde.http.get(BASE .. "/pulls")
  if pulls.status == 200 and not pulls.url:find("/login", 1, true) then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("downloading_documents")
  local path = "/account/billing/history"
  if params.organization and params.organization ~= "" then
    local profile = fyde.http.get(BASE .. "/" .. params.username)
    for _, org in ipairs(fyde.html.select(profile.body, "a[data-hovercard-type=organization][itemprop=follows]")) do
      if org.attrs.href == "/" .. params.organization then
        path = "/organizations/" .. params.organization .. "/billing/history"
      end
    end
  end
  local page = fyde.http.get(BASE .. path)
  for _, row in ipairs(fyde.html.select(page.body, ".payment-history .succeeded, .payment-history .refunded")) do
    local id = fyde.html.select(row.html, "td.id code")[1]
    local time = fyde.html.select(row.html, "td.date time")[1]
    local receipt = fyde.html.select(row.html, "td.receipt a")[1]
    if receipt and receipt.attrs.href then
      local date = time and (time.attrs.title or ""):sub(1, 10) or ""
      save_pdf(BASE .. receipt.attrs.href, date .. "_Github_" .. (id and trim(id.text) or "receipt") .. ".pdf", {
        name = "Reçu GitHub " .. date,
        issued_on = helpers.iso_date(date),
        attributes = {
          issuer = helpers.string_value("GitHub"),
          reference = id and helpers.string_value(id.text) or nil,
        },
      })
    end
  end
  fyde.progress.step("done")
end

return M
