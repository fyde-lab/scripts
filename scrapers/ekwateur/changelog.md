Scraper for ekWateur's customer area (mon-espace.ekwateur.fr), a green energy supplier: downloads the bills and the proof of residence ("justificatif de domicile").

- 2026-12-15: set the bills' `issued_on` (the row's date) and every document's `issuer` (ekWateur) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
