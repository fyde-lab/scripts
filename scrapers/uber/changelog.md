Downloads the trip invoices of an Uber rider account (riders.uber.com).

- 2026-12-15: set the trip invoices' `issued_on` (the API's `invoice_date`) and `issuer` (Uber) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: added FIX_CHECK 1 logs (no behaviour change) describing the login page (status, URL without query values, title, forms/inputs/scripts, JS-app and antibot markers, `<body>` excerpt) and the signed-out trips page's redirect — the v3 report shows login.uber.com/login now redirects to auth.uber.com/v2 with no `_csrf_token` input, and doesn't show what that page serves.
