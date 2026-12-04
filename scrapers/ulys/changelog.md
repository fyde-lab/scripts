Ulys (VINCI Autoroutes, account.ulys.com): logs in over OpenID Connect (Friendly Captcha solved in the webview) and fetches the monthly télépéage invoices of every contract.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: wait for the Friendly Captcha widget's response input before focusing the form, and add FIX_CHECK 1 (widget/script/label HTML, captcha value before and after the click and at the timeout) — a desktop run's report (v1) showed the captcha still ".UNACTIVATED" after 90s, and no response input yet when the label was clicked
