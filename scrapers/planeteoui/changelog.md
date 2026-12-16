Scraper for Planète OUI's customer area, now Mint Énergie's (client.mint-energie.com): downloads the electricity/gas bills.

- 2026-12-15: set the bills' `issued_on` (`div.colA b`) and `total_amount` (`div.colB b`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
