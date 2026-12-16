Downloads the bills of the products bought from Darty (darty.com), the electronics/home-appliance retailer, from its customer area.

- 2026-12-15: set the bills' `issued_on` (the product's `data-omniture-date`, its purchase date) and `issuer` (Darty) — scripts now set documents' attributes, which the app no longer reads off the PDF; the purchase date stands in for the bill's, which the site doesn't give
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: added FIX_CHECK 1 on the login page (status, url, antibot markers, first 4 KB of the body), no behaviour change — the v2 and v3 reports both stop at HTTP 403 on every plain-HTTP request (session check and login page) with nothing telling which antibot answers, needed to decide whether a move to fyde.browser can pass
