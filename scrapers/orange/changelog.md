Scraper for Orange's customer area (espace-client.orange.fr, Sosh accounts included): downloads the bills of every contract and the account's contract documents ("Correspondance contrat", "Mandat SEPA", insurances...).

- 2026-12-15: set every document's `issuer` (the brand) and the contract documents' `issued_on` (`.document-date`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
