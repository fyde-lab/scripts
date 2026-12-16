Logs in to claude.ai (Anthropic) with an emailed code in fyde.browser and fetches the claude.ai subscription's invoices (Stripe PDFs).

- 2026-12-15: set the invoices' `issued_on` (Stripe's `created_ts`), `issuer` (Anthropic) and `reference` (the invoice number) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: wait_code_page matches "couldn't verify your browser"/bad-email messages on the page text without <script>/<style>, and takes a new `#code` field (more than before the click) as the code step; FIX_CHECK 1 added — v1's report hit "unverified" 1 s after the first click on text that includes inline scripts, and showed a second `#code` form by the third attempt, so the rejection may be a false positive.
- 2026-12-04: created in the repo from the server's published version 1 — the script had been published without being committed.
