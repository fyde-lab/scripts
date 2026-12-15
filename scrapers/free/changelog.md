Scraper for Free's internet (Freebox) customer area (adsl.free.fr): downloads the monthly bills.

- 2026-12-15: set the bills' `issuer` (Free) and `reference` (the link's `no_facture`) attributes — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
