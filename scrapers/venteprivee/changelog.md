Scraper for Veepee (ex vente-privee.com, veepee.fr): downloads order invoices.

- 2026-12-15: set the invoices' `issuer` (Veepee) and `reference` (the order id) — scripts now set documents' attributes, which the app no longer reads off the PDF; the order id stands in for the invoice number, which the site doesn't give
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
