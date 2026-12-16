Scraper for TAG & Pass (tag.fr), Grenoble's public-transport mobility account: downloads the monthly invoices.

- 2026-12-15: set the invoices' `issuer` (TAG), `reference` (`numero`) and `total_amount` (`montant`, in cents) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: pass the invoice's date as `fyde.save_document`'s `issued_on` (through `helpers.iso_date`) — a document's issue date is now a field of its own the app sorts and filters on, set by scripts rather than read off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
