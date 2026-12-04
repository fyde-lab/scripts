Downloads the trip invoices of an Uber rider account (riders.uber.com).

- 2026-12-04: added FIX_CHECK 1 logs (no behaviour change) describing the login page (status, URL without query values, title, forms/inputs/scripts, JS-app and antibot markers, `<body>` excerpt) and the signed-out trips page's redirect — the v3 report shows login.uber.com/login now redirects to auth.uber.com/v2 with no `_csrf_token` input, and doesn't show what that page serves.
