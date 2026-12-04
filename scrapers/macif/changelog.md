Scraper for MACIF's customer area (macif.fr), the mutual insurer: downloads the payment notices ("avis d'échéance") and certificates ("attestations").

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
