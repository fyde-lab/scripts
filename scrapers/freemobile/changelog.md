Downloads every line's monthly bills from Free Mobile's customer area (mobile.free.fr), with the SMS code.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: read the credentials callback's `?error=`: INTERNAL_ERROR and LEGACY_LOGIN_ERROR fail as script errors, the code is logged for the others — every refused login answers 401, so site errors were reported as INVALID_CREDENTIALS
