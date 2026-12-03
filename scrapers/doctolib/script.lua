-- Scraper for Doctolib (doctolib.fr), the medical appointment platform: downloads the
-- documents shared with the patient (prescriptions, reports...).
--
-- `/sessions/new` gives the
-- `meta[name=csrf-token]`, then `/login.json` takes a JSON body with that `x-csrf-token` -
-- HTTP 401 means bad credentials. The site's own JS (`609082.login`, checked 2026-12-03) never
-- sends the password on www.doctolib.fr: it sends `hash`, base64(BLAKE2b-256(password ..
-- PASSWORD_PEPPER)), with `username` and `is_patient: true`, which is what this script does
-- (BLAKE2b below, checked against hashlib's test vectors; the sandbox has no crypto). Documents
-- come from `/account/documents.json?page=1` (`documents[]` with `url`, `name`, `shared_at`,
-- `created_by`). A second factor (e-mail/SMS code, new devices) makes `/login.json` answer 200
-- with `two_factor_auth_response`: the site then POSTs `/api/accounts/send_auth_code`
-- (`two_factor_auth_method`, "email" by default) and the code to `/login/challenge`
-- (`two_factor_auth_method`, `auth_code`), as this script does (from the JS). Neither the
-- hashed login nor the second factor has been run against a real account yet (see README.md).

local M = {}

local BASE = "https://www.doctolib.fr"

local helpers = fyde.helpers
local INVALID_CREDENTIALS = helpers.INVALID_CREDENTIALS
local MFA_FAILED = helpers.MFA_FAILED
local fail = helpers.fail
local ask_code = helpers.ask_code
local json_or_nil = helpers.json_or_nil
local save_pdf = helpers.save_pdf

local function documents()
  local resp = fyde.http.get(BASE .. "/account/documents.json?page=1", { Accept = "application/json" })
  local data = resp.status == 200 and json_or_nil(resp.body)
  return data and data.documents
end

-- BLAKE2b (RFC 7693), unkeyed, `outlen`-byte digest, on Lua 5.4's wrapping 64-bit integers.
local BLAKE2B_IV = {
  0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
  0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
}
local BLAKE2B_SIGMA = {
  { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 },
  { 14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3 },
  { 11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4 },
  { 7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8 },
  { 9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13 },
  { 2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9 },
  { 12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11 },
  { 13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10 },
  { 6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5 },
  { 10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0 },
}

local function rotr64(x, n)
  return (x >> n) | (x << (64 - n))
end

local function blake2b_compress(h, block, counter, last)
  local m = {}
  for i = 0, 15 do
    m[i] = string.unpack("<i8", block, 8 * i + 1)
  end
  local v = {}
  for i = 0, 7 do
    v[i] = h[i + 1]
    v[i + 8] = BLAKE2B_IV[i + 1]
  end
  v[12] = v[12] ~ counter
  if last then
    v[14] = ~v[14]
  end
  local function g(a, b, c, d, x, y)
    v[a] = v[a] + v[b] + x
    v[d] = rotr64(v[d] ~ v[a], 32)
    v[c] = v[c] + v[d]
    v[b] = rotr64(v[b] ~ v[c], 24)
    v[a] = v[a] + v[b] + y
    v[d] = rotr64(v[d] ~ v[a], 16)
    v[c] = v[c] + v[d]
    v[b] = rotr64(v[b] ~ v[c], 63)
  end
  for round = 0, 11 do
    local s = BLAKE2B_SIGMA[round % 10 + 1]
    g(0, 4, 8, 12, m[s[1]], m[s[2]])
    g(1, 5, 9, 13, m[s[3]], m[s[4]])
    g(2, 6, 10, 14, m[s[5]], m[s[6]])
    g(3, 7, 11, 15, m[s[7]], m[s[8]])
    g(0, 5, 10, 15, m[s[9]], m[s[10]])
    g(1, 6, 11, 12, m[s[11]], m[s[12]])
    g(2, 7, 8, 13, m[s[13]], m[s[14]])
    g(3, 4, 9, 14, m[s[15]], m[s[16]])
  end
  for i = 1, 8 do
    h[i] = h[i] ~ v[i - 1] ~ v[i + 7]
  end
end

local function blake2b(data, outlen)
  local h = table.move(BLAKE2B_IV, 1, 8, 1, {})
  h[1] = h[1] ~ 0x01010000 ~ outlen
  local len = #data
  local offset = 0
  while len - offset > 128 do
    offset = offset + 128
    blake2b_compress(h, data:sub(offset - 127, offset), offset, false)
  end
  local tail = data:sub(offset + 1)
  blake2b_compress(h, tail .. string.rep("\0", 128 - #tail), len, true)
  local out = {}
  for i = 1, 8 do
    out[i] = string.pack("<i8", h[i])
  end
  return table.concat(out):sub(1, outlen)
end

local BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64_encode(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    local chunk = {}
    for j = 1, 4 do
      local k = (n >> (6 * (4 - j))) & 63
      chunk[j] = BASE64:sub(k + 1, k + 1)
    end
    if not b then
      chunk[3] = "="
    end
    if not c then
      chunk[4] = "="
    end
    out[#out + 1] = table.concat(chunk)
  end
  return table.concat(out)
end

-- The site's own JS (`441247.z`) appends this fixed string to the password before hashing it.
local PASSWORD_PEPPER = "2NsxLuBPL7JanD2SIjb9erBgVHjMFh"

local function password_hash(password)
  return base64_encode(blake2b(password .. PASSWORD_PEPPER, 32))
end

local function csrf_token(page)
  local meta = fyde.html.select(page.body or "", "meta[name='csrf-token']")[1]
  return meta and meta.attrs.content
end

local function second_factor(headers, redirection)
  -- The two-factor page carries a fresh csrf-token for this half-signed-in session.
  local url = redirection or "/account/two-factor"
  local page = fyde.http.get(url:match("^https?://") and url or BASE .. url)
  headers["x-csrf-token"] = csrf_token(page) or headers["x-csrf-token"]
  local method = "email"
  local sent = fyde.http.post_json(BASE .. "/api/accounts/send_auth_code", { two_factor_auth_method = method }, headers)
  if sent.status >= 400 then
    fail(MFA_FAILED, "sending the code answered HTTP " .. sent.status)
  end
  fyde.progress.step("waiting_for_verification_code")
  local code = ask_code("Code de vérification Doctolib (reçu par e-mail)")
  local challenge = fyde.http.post_json(BASE .. "/login/challenge", {
    two_factor_auth_method = method,
    auth_code = code,
  }, headers)
  if challenge.status >= 400 then
    local body = json_or_nil(challenge.body) or {}
    fail(MFA_FAILED, "HTTP " .. challenge.status .. " " .. tostring(body.error))
  end
end

local function login(params)
  fyde.progress.step("logging_in")
  local page = fyde.http.get(BASE .. "/sessions/new")
  local csrf = csrf_token(page)
  if not csrf then
    error("Doctolib login page (csrf-token) not found on " .. page.url)
  end
  fyde.log.info("LOGIN_PAGE_FOUND")
  local headers = { ["x-csrf-token"] = csrf, Referer = BASE .. "/sessions/new", Accept = "application/json" }
  local resp = fyde.http.post_json(BASE .. "/login.json", {
    username = params.username,
    hash = password_hash(params.password),
    remember = true,
    remember_username = true,
    is_patient = true,
  }, headers)
  local body = json_or_nil(resp.body) or {}
  if resp.status == 401 or body.error == "bad_credentials" then
    fail(INVALID_CREDENTIALS)
  end
  if resp.status >= 400 then
    error("Doctolib login answered HTTP " .. resp.status .. " " .. tostring(body.error))
  end
  if body.two_factor_auth_response then
    second_factor(headers, body.redirection)
  end
end

function M.run(params)
  fyde.progress.step("checking_session")
  local docs = documents()
  if docs then
    fyde.log.info("ALREADY_LOGGED_IN")
  else
    login(params)
    docs = documents() or {}
  end

  fyde.progress.step("downloading_documents")
  for _, doc in ipairs(docs) do
    if doc.url then
      save_pdf(BASE .. doc.url, tostring(doc.shared_at) .. "_" .. tostring(doc.name) .. "_" .. tostring(doc.created_by) .. ".pdf", {
        name = tostring(doc.name),
      })
    end
  end
  fyde.progress.step("done")
end

return M
