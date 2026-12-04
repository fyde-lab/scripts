Downloads the health reimbursement statements (décomptes santé) from Generali's customer area (generali.fr / monespace.generali.fr).

- 2026-12-04: landed the 2026-12-03 rewrite, reversing the stop: log in through monespace's Ilex Sign&go IdP over fyde.http (authorization code + PKCE, SMS code, refresh token kept), fetch reimbursements from the SPA's gapi/Apigee APIs, allow generalifrprod-prod.apigee.net — the old Drupal keypad login is gone
- 2026-12-04: no script change, fix-script stopped; manifest notes record it — v2 and v3 reports fail identically: the old Drupal login 302s to the monespace.generali.fr SPA (OIDC + SMS OTP), a full rewrite that needs a real account and a HAR
