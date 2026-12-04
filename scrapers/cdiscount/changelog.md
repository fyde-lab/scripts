Scraper for Cdiscount (cdiscount.com), the online retailer: downloads order invoices (or proofs of purchase when an order has no invoice).

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
