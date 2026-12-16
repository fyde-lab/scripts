Scraper for Gaz de Bordeaux's customer area (espaceclient.gazdebordeaux.fr): downloads the gas/electricity bills.

- 2026-12-15: set the bills' `issued_on` (the card's date) and `issuer` (Gaz de Bordeaux) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
