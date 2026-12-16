Kagi (https://kagi.com): subscription invoices (full history).

- 2026-12-15: set the invoices' `issued_on` (the portal row's date), `issuer` (Kagi) and `total_amount` (the row's "$12.00", in USD) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
