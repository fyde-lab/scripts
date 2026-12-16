Downloads the billing receipts of a GitHub (github.com) account or organization, with the two-factor code if asked.

- 2026-12-15: set the receipts' `issued_on` (the row's `time[title]` day), `issuer` (GitHub) and `reference` (the row's id) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: poll a GitHub Mobile approval the way GitHub's own JS does and send a 6-digit answer to the authenticator-app page — a /sessions/two-factor/mobile login was treated as a code flow, posting app_otp to mobile_poll (404, MFA_FAILED)
