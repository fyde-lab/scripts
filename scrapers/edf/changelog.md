Downloads the electricity bills from EDF's customer area (particulier.edf.fr), through fyde.browser, with the verification code if asked.

- 2026-12-15: set the documents' `issued_on` (the row's day + the selected year, read by `helpers.iso_date`'s French month names) and `issuer`, plus bills' `total_amount` (the row's price) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: fill each login step until its button is enabled, end on XUI's own failure displays, and report the page's visible text — two app runs stayed on the e-mail step: a fill made before the page's JS was bound never enabled "Suivant"
