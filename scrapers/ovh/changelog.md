Scraper for OVHcloud (ovh.com, also So you Start/Kimsufi/OVH CA/US endpoints): downloads the bills through the OVH API.

- 2026-12-15: also save refunds (avoirs) from `GET /me/refund` and `/me/refund/<id>` after the bills, in a pcall so a failure only skips them — ported from woob's ovh module (browser.py `iter_documents` merges bills with `engine/2api/sws/billing/refunds`, pages.py `RefundsPage`); unconfirmed
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
