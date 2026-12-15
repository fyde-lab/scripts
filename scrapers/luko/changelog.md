Scraper for Luko (luko.eu), the home insurer: downloads the invoices and contract documents.

- 2026-12-15: set the invoices' `issued_on` (`date`) and `total_amount` (`amount`, in cents) and every document's `issuer` (Luko) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
