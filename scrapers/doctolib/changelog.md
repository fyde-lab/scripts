Downloads the documents practitioners shared on a Doctolib (doctolib.fr) patient account.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: send `hash` (base64 BLAKE2b-256 of the password + a fixed pepper, computed in the script) with `is_patient`, and handle the two_factor_auth_response flow (send_auth_code, /login/challenge) — the site's login JS no longer posts the password, so login.json answered 401 (reported as INVALID_CREDENTIALS)
