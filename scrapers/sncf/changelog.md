SNCF Connect (sncf-connect.com), via fyde.browser: logs into the account and downloads the trip proofs ("justificatifs de voyage") of past trips.

- 2026-12-15: set the trip proofs' `issuer` attribute (SNCF Connect) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: landed the 2026-12-03 fix, reversing the stop: open the BFF's /bff/api/v2/authenticate URL, fill Mon Identifiant's Auth0 form (monidentifiant.sncf allowed), tell signed in from the header's account control, past trips under #nav-tab-PASSED — the redesigned /account renders no login card (Datadome may still block some runs)
- 2026-12-04: manifest status set to blocked, script unchanged (fix-script stopped) — v3's report shows Datadome's interactive captcha on the first page load, which nobody can solve in an installed run's invisible webview.
