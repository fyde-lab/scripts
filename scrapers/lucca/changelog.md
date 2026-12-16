Scraper for Lucca (lucca.fr), the HR software ("Pagga" payslips module): downloads the employee's payslips.

- 2026-12-15: set the payslips' `period_start`/`period_end` (the calendar month of the import's `endDate`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: also save the identity documents of the employee file's `e_iddocuments` extended field (`/api/v3/users/me?fields=id,extendedData`, PDFs on Lucca's domains only; unconfirmed) — ported from woob's lucca module (pages.py `get_id_card_document`)
- 2026-12-15: when posting to `<instance>/login` opens no session, try the instance's `/identity/login` form (`UserName`/`Password`, `div.validation-summary-errors` = INVALID_CREDENTIALS; unconfirmed) — ported from woob's lucca module (browser.py `do_login`, pages.py `LoginPage`)
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
