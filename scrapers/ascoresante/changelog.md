Scraper for Ascore Santé's member area (ascoregestion.com/assure), a health-insurance (mutuelle) manager: downloads the reimbursement statements ("décomptes").

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
