Scraper for Médecins Sans Frontières' donor area (don.msf.fr): downloads the tax receipts ("reçus fiscaux") of donations.

- 2026-12-15: set the tax receipts' `issuer` attribute (Médecins Sans Frontières) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
