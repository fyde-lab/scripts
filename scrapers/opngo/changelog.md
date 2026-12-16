Scraper for OPnGO (opngo.com), the parking app: downloads the invoices of paid parking sessions.

- 2026-12-15: set the invoices' `issuer` (OPnGO) and `total_amount` (the session's `totalCharge`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
