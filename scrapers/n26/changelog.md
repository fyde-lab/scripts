Scraper for N26 (n26.com), the mobile bank: downloads the monthly account statements.

- 2026-12-15: set the statements' `issuer` (N26) and `period_start`/`period_end` (the statement's `year`/`month`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
