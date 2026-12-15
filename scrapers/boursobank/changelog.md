Scraper for the BoursoBank customer area (clients.boursobank.com, formerly Boursorama Banque / clients.boursorama.com).

- 2026-12-15: set the documents' `issued_on` (the row's date), `issuer` (BoursoBank, except other banks' statements) and `account` (the account cell, never a number) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
