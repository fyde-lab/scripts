-- Scraper for Darty (darty.com), the electronics/home-appliance retailer: downloads the bills
-- of purchased products.
--
-- A
-- session is valid when `/webapp/wcs/stores/controller/ec/products` doesn't redirect to
-- `/espace_client/connexion`. Login: GET then POST `/espace_client/connexion` (email/password,
-- with that page as referer) - HTTP 401 means bad credentials. Products: `ec/products/table`
-- (`?filtre=0&pagination=<n>`, page count from the last `a[data-page]`), one `.item_product`
-- per product with its `data-omniture-*` attributes (date, price, codic) and a
-- `a[data-tracking="bill-product"]` bill link under `/webapp/wcs/stores/controller/`; products
-- whose bill isn't generated yet have an `a[data-token]` (data-num/time/token) to POST to
-- `FactureMagasinGeneration` first, then the page is reloaded. Unverified (see README.md).

local M = {}

local ROOT = "https://www.darty.com"
local LOGIN_URL = ROOT .. "/espace_client/connexion"
local CONTROLLER = ROOT .. "/webapp/wcs/stores/controller/"
local HEADERS = { Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", ["Accept-Language"] = "fr,fr-FR;q=0.8" }

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local fail = helpers.fail
local trim = helpers.trim
local sanitize = helpers.sanitize
local has = helpers.has
local save_pdf = helpers.save_pdf

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(LOGIN_URL, HEADERS)
  -- FIX_CHECK 1: which antibot answers the 403 (DataDome stub and its `rt` challenge type, or
  -- Akamai's block page), so the next iteration knows whether moving to fyde.browser can pass.
  local body = page.body or ""
  fyde.log.info("FIX_CHECK 1: login page status = " .. tostring(page.status) .. ", url = " .. tostring(page.url)
    .. ", body length = " .. #body)
  for _, marker in ipairs({ "captcha-delivery.com", "dd={", "'rt':'c'", "'rt':'i'", "datadome", "Access Denied",
    "Reference #", "akamai", "maintenance", "type=\"password\"" }) do
    fyde.log.info("FIX_CHECK 1: marker " .. marker .. " = " .. tostring(body:lower():find(marker:lower(), 1, true) ~= nil))
  end
  fyde.log.info("FIX_CHECK 1: login page body = " .. body:sub(1, 4000))
  if page.status >= 400 or not has(page, "input[type='password'], input[name='password']") then
    error("Darty login form not found on " .. page.url .. " (HTTP " .. page.status .. ")")
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local resp = fyde.http.post_form(LOGIN_URL, { email = params.username, password = params.password }, {
    referer = LOGIN_URL,
    Accept = HEADERS.Accept,
  })
  if resp.status == 401 or resp.url:find("/espace_client/connexion", 1, true) and has(resp, "input[name='password']") then
    fail(INVALID_CREDENTIALS, "HTTP " .. resp.status)
  end
end

local function table_page(n)
  return fyde.http.get(CONTROLLER .. "ec/products/table?filtre=0&pagination=" .. n, HEADERS)
end

function M.run(params)
  fyde.progress.step("checking_session")
  local check = fyde.http.get(CONTROLLER .. "ec/products", HEADERS)
  if check.status == 200 and not check.url:find("/espace_client/connexion", 1, true) then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
  end

  fyde.progress.step("downloading_documents")
  local first = table_page(1)
  local pages = 1
  for _, a in ipairs(fyde.html.select(first.body, "a[data-page]")) do
    pages = math.max(pages, tonumber(a.attrs["data-page"]) or 1)
  end
  for n = 1, pages do
    local page = n == 1 and first or table_page(n)
    local generated = false
    for _, product in ipairs(fyde.html.select(page.body, ".item_product")) do
      local gen = fyde.html.select(product.html, "a[data-token]")[1]
      if gen then
        fyde.http.post_form(CONTROLLER .. "FactureMagasinGeneration?numCmd=" .. (gen.attrs["data-num"] or "")
          .. "&placeOrderTime=" .. (gen.attrs["data-time"] or "") .. "&token=" .. (gen.attrs["data-token"] or ""), {})
        generated = true
      end
    end
    if generated then
      page = table_page(n)
    end
    for _, product in ipairs(fyde.html.select(page.body, ".item_product")) do
      local bill = fyde.html.select(product.html, "a[data-tracking='bill-product']")[1]
      local href = bill and bill.attrs.href or ""
      if href:find("^/webapp/wcs/stores/controller/") then
        local date = (product.attrs["data-omniture-date"] or ""):match("(%d%d/%d%d/%d%d%d%d)") or ""
        local d, m, y = date:match("(%d+)/(%d+)/(%d+)")
        local label = fyde.html.select(product.html, "a[href^='/nav/codic/']")[1]
        save_pdf(ROOT .. href, (y and (y .. "-" .. m .. "-" .. d) or "") .. "-" .. sanitize(label and label.text or (product.attrs["data-omniture-codic"] or "produit")) .. ".pdf", {
          name = "Facture Darty " .. (label and trim(label.text) or ""),
          -- The purchase's date: the site states no other for its bill.
          issued_on = helpers.iso_date(date),
          attributes = { issuer = helpers.string_value("Darty") },
        })
      end
    end
  end
  fyde.progress.step("done")
end

return M
