Finistère Assurance (https://www.finistere-assurance.bzh): every document of the espace sociétaire's "Vos documents" list (espace-societaire.finistere-assurance.com): attestations, courriers, conditions personnelles, fiches conseil.

- 2026-12-15: set the documents' `issued_on` (the list's date) and `issuer` (Finistère Assurance) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
