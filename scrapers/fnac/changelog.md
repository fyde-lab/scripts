Logs into the Fnac customer account (fnac.com) through `fyde.browser` and downloads the order invoices.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: added FIX_CHECK 1 logs (session-check 403 page and sign-in page: title, form/input/iframe counts, iframe and script srcs, body excerpt; the login form's markup once found), no behaviour change — v2 and v3 reports both fail with "Fnac login form not found" after 30s on the sign-in page, with no form and no DataDome marker in the HTML, and show nothing about what the page is instead.
