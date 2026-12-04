Scraper for Enercoop's customer area (mon-espace.enercoop.fr), the cooperative green electricity supplier: downloads the bills.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
