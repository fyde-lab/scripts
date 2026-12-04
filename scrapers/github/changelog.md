Downloads the billing receipts of a GitHub (github.com) account or organization, with the two-factor code if asked.

- 2026-12-04: poll a GitHub Mobile approval the way GitHub's own JS does and send a 6-digit answer to the authenticator-app page — a /sessions/two-factor/mobile login was treated as a code flow, posting app_otp to mobile_poll (404, MFA_FAILED)
