Scraper for E.Leclerc Drive (leclercdrive.fr): downloads the order forms ("bons de commande") of past orders.

- 2026-12-15: set the order forms' `issued_on` (the order info's date), `issuer` (E.Leclerc Drive) and `reference` (the order number) — scripts now set documents' attributes, which the app no longer reads off the PDF; a bon de commande is the order itself
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
