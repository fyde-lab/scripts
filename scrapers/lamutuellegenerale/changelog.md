Scraper for La Mutuelle Générale's member area (adherent.lamutuellegenerale.fr): downloads the health documents (reimbursement statements, certificates).

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
