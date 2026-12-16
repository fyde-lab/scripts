Scraper for ekWateur's customer area (mon-espace.ekwateur.fr), a green energy supplier: downloads the bills, the other documents (CGV included) and the proof of residence ("justificatif de domicile").

- 2026-12-15: set the bills' `issued_on` (the row's date) and every document's `issuer` (ekWateur) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: wrap each bill row in a `<table>` before reading its cells — a bare `<tr>` parses to nothing in `fyde.html.select`, so the bill link and date were never found
- 2026-12-15: read the bills from `#dataHistorique` (PDF in the 5th cell as a fallback) and name each by its "Type" column (unconfirmed) — ported from woob's ekwateur module (pages.py `BillsPage.get_bills`)
- 2026-12-15: also download `/documents`' `#otherDocuments` rows and its CGV link (unconfirmed) — ported from woob's ekwateur module (pages.py `DocumentsPage.get_documents`/`get_cgv`, browser.py `iter_documents`)
- 2026-12-15: accept `.menu__user__infos` as a logged-in marker (unconfirmed) — ported from woob's ekwateur module (pages.py `EkwateurPage.logged`)
- 2026-12-15: post the login form's hidden inputs along with the credentials (unconfirmed) — woob's ekwateur module (pages.py `LoginPage.do_login`) submits the whole form, not a hand-built body
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
