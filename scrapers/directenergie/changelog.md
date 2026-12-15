Scraper for TotalEnergies' customer area (totalenergies.fr, ex Direct Énergie): downloads the electricity/gas bills and the contract.

- 2026-12-15: set the bills' and the contract's `issuer` attribute (TotalEnergies) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
