Scraper for Deliveroo (deliveroo.fr), the food-delivery platform: downloads the receipts of delivered orders.

- 2026-12-15: set the receipts' `issued_on` (the order's `legacySubmittedDate`), `issuer` (Deliveroo) and `reference` (the order id) — scripts now set documents' attributes, which the app no longer reads off the PDF; the order's date and number stand in for the invoice's, which the site doesn't give
- 2026-12-15: receipts are also tried at `/fr/order/receipt/<id>` when `/order/receipt/<id>` gives no PDF (unconfirmed) — ported from woob's deliveroo module (pages.py `obj_url`); its paginated orders API needs a cookie value `fyde.http` can't read, so it isn't ported
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
