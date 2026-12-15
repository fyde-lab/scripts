Scraper for Materiel.net (materiel.net), the computer-hardware retailer: downloads the invoices of completed orders.

- 2026-12-15: set the invoices' `issued_on` (the order's date), `issuer` (Materiel.net) and `reference` (the order reference) — scripts now set documents' attributes, which the app no longer reads off the PDF; the order's date and number stand in for the invoice's, which the site doesn't give
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
