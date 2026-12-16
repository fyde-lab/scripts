Scraper for MAX ACTIF (www.maxactif-tgvinoui.sncf), SNCF's TGV INOUI commuter subscription: downloads the subscription's monthly invoices ("Mes factures").

- 2026-12-15: set the invoices' `issued_on` (the API's `billingDate`) and `issuer` (SNCF Voyageurs) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
