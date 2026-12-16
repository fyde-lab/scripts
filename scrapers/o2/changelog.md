Scraper for O2 (o2.fr), the home-services company (cleaning, child care): downloads the monthly invoices.

- 2026-12-15: set the invoices' `issuer` (O2) and `period_start`/`period_end` (the calendar month of the link's `endDate`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
