Scraper for Numericable's customer area (moncompte.numericable.fr): downloads the bills.

- 2026-12-15: set the bills' `issued_on` (the block title's date) and `issuer` (Numericable) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
