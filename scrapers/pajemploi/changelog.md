Logs into Pajemploi's employer space (pajemploi.urssaf.fr) with Urssaf credentials; documents aren't fetched yet.

- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
- 2026-12-04: use Urssaf's new branded login form (#formConnexion, #mail/#password), read a rejection from #connexion_control-error once un-hidden, and fail clearly on the OTP and contact-choice pages — every run timed out looking for cesu's old #username form
