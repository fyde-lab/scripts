Scrapes the CAF "Mon Compte" space (caf.fr, via connect.caf.fr's JSON login API with an e-mailed one-time code) for the latest payment, net social amount and family quotient attestations and the account statement (PDFs).

- 2026-12-15: set the documents' `issuer` attribute (CAF) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: landed the 2026-12-03 fix replacing FIX_CHECK 1: when verifier_otp_saisi answers a valid code with ccode/accesToken null, open AccesPortail without a ccode the way CAF's own login app does — that null answer is what CAF now sends (not yet confirmed against a real account)
- 2026-12-04: Added FIX_CHECK 1 logs only (connexion_personne and envoi_otp bodies with secret-like fields masked, the typed code's shape, the dashboard's url/title after login) — v2 and v3 reports both end with verifier_otp_saisi answering codeRetour 0 but ccode/accesToken null, and nothing in them says why.
