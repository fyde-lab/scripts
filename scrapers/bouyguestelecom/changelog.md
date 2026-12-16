Scraper for Bouygues Telecom's customer account (www.bouyguestelecom.fr/mon-compte): downloads mobile/internet invoices.

- 2026-12-15: set the invoices' `issuer`, `total_amount` (the row's price) and `contract_reference` (the row's line) attributes — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: pass the invoice's date as `fyde.save_document`'s `issued_on` (through `helpers.iso_date`) — a document's issue date is now a field of its own the app sorts and filters on, set by scripts rather than read off the PDF
- 2026-12-15: skip invoices a previous run already saved, keyed by their row's date/type/line/amount (counted as successes, so a re-run with nothing new doesn't fail) — the scraper contract requires it and the script didn't
- 2026-12-15: fail with an explicit error on the maintenance page ("Notre site est indisponible" title) instead of timing out — ported from woob's bouygues module (pages.py `MaintenancePage`), unconfirmed
- 2026-12-15: after a rejected confirmation code, fail with MFA_FAILED when the page's JS says the code expired (`hasOtpExpired: true`) or no attempt is left (`remainingOtpAttempts: 0`), and show the attempts left — ported from woob's bouygues module (pages.py `LoginPage.get_otp_config`, browser.py `handle_otp`), unconfirmed
- 2026-12-15: read CAS's login error from `#errorMessageContainer` too — ported from woob's bouygues module (pages.py `LoginPage.get_error_message`), unconfirmed
- 2026-12-15: add an optional `lastname` parameter, filled when the CAS login form has a `lastname` field (a refusal without it fails as INVALID_CREDENTIALS) — ported from woob's bouygues module (pages.py `LoginPage.login`), unconfirmed
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
