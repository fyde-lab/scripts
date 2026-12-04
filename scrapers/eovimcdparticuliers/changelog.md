Scraper for Eovi MCD Mutuelle's members, now Aésio mutuelle's member area (adherent.aesio.fr): meant to download the health reimbursement statements.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
