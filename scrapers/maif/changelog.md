Scraper for MAIF (maif.fr), the mutual insurer: meant to save the member's documents.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
