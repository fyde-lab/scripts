Scaleway (scaleway.com, the cloud provider): logs in through api.scaleway.com's account API and downloads the paid invoices as PDFs.

- 2026-12-15: set the invoices' `issuer` (Scaleway) and `period_start` (the invoice's `start_date`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: landed the 2026-12-03 fix replacing FIX_CHECK 1: log in with the two-step v3 flow (account/v3/login-session then account/v3/login, authenticator code as `otp`), a 404/405/429/5xx being an API failure, not a wrong password — account/v2/login answers 404
- 2026-12-04: only a 401/403 login refusal raises INVALID_CREDENTIALS, any other status a plain error naming it, and no LOGIN_PAGE_FOUND on a 404; FIX_CHECK 1 added (login status/url/message/body excerpt, answer keys on success, credential-less GETs on candidate login routes) — reports of v2-v3 showed POST /account/v2/login answering 404 "Not Found", misreported as INVALID_CREDENTIALS
