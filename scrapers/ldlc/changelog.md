Scraper for LDLC (ldlc.com), the computer-hardware retailer: downloads order invoices.

- 2026-12-15: set the invoices' `issued_on` (`.cell-date`, the order's), `issuer` (LDLC) and `reference` (`.cell-nb-order`, the order number) — scripts now set documents' attributes, which the app no longer reads off the PDF; the order's date and number stand in for the invoice's, which the site doesn't give
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
