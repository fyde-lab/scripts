Scraper for LDLC (ldlc.com), the computer-hardware retailer: downloads order invoices.

- 2026-12-15: `span.field-validation-error` on the login page reported as INVALID_CREDENTIALS (unless it mentions a captcha) — ported from woob's materielnet module (pages.py `LoginPage.get_error`), which woob's ldlc login page inherits
- 2026-12-15: when the derived `DownloadOrderInvoice` URL gives no PDF, the invoice is taken from the order detail fragment's "Télécharger la facture" link; any `PartialCompletedOrderContent` link serves as detail link when `a.collapsed` has none — ported from woob's ldlc module (pages.py `ParDocumentDetailsPage`, browser.py `iter_documents`)
- 2026-12-15: each period is posted back to `PartialCompletedOrdersHeader` with its own JSON keys instead of hard-coded lowercase `duration`/`value` — ported from woob's ldlc/materielnet modules (browser.py `documents.go(data=period)`), which share one period format that fyde's materielnet script reads as `Duration`/`Value`
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
