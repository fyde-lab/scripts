Scraper for Sosh (Orange's online brand) customer area (espace-client.orange.fr?sosh=): downloads the mobile and internet bills of every Sosh contract.

- 2026-12-15: set the bills' `issuer` attribute (Orange, whose brand Sosh is) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
