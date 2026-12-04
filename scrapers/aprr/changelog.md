Scraper for APRR's toll-badge customer area, now Fulli (www.fulli.com, which replaced APRR's espaceclient.aprr.fr and Mango Mobilités in 2023): downloads the toll-badge invoices.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
