Scraper for Free's internet (Freebox) customer area (adsl.free.fr): downloads the monthly bills.

- 2026-12-15: set the bills' `issuer` (Free) and `reference` (the link's `no_facture`) attributes — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: download the subscription's contract documents from `afficher-cgv.pl` (`div.monabo ul.no_arrow li:not([class]) a` PDFs) — ported from woob's free module (browser.py `contracts`, pages.py `ContractPage`), unconfirmed
- 2026-12-15: save a bill whose link has no `mois=` under its row's month label (second `span`) — ported from woob's free module (pages.py `DocumentsPage.get_documents`), unconfirmed
- 2026-12-15: treat a landing on `/accesgratuit/console/console.pl` or `suivi.pl` as a signed-in account without (yet) a Freebox subscription instead of INVALID_CREDENTIALS — ported from woob's free module (browser.py `get_subscription_list`), unconfirmed
- 2026-12-15: read a refused login's `div.loginalert` (reloading an `error=1...$flink` URL without `$flink` first) and fail a "reeconnecter" message as a site error, not INVALID_CREDENTIALS — ported from woob's free module (browser.py `do_login`, pages.py `LoginPage.get_error`), unconfirmed
- 2026-12-15: log in by submitting the login page's own `#log_form` (hidden fields included), the bare login/pass post kept as fallback — ported from woob's free module (pages.py `LoginPage.login`), unconfirmed
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
