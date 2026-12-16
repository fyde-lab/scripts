Downloads the electricity bills from EDF's customer area (particulier.edf.fr), through fyde.browser, with the verification code if asked.

- 2026-12-15: on a restored session, open `/services/rest/checkuserstatus/getUserStatus` and `/services/rest/openid/checkAuthenticate` in the webview before the bills page (unconfirmed) — ported from woob's edfparticulier module (browser.py `do_login`: it makes both calls after login, or the site rejects its REST calls as an "invalid session"), a possible cause of the restored session's hanging bill downloads
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: fill each login step until its button is enabled, end on XUI's own failure displays, and report the page's visible text — two app runs stayed on the e-mail step: a fill made before the page's JS was bound never enabled "Suivant"
