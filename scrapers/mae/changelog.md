Scraper for MAE (Mutuelle Assurance de l'Éducation, www.mae.fr), espace adhérent (espace-adherent.mae.fr): downloads the school-insurance certificates ("attestations scolaires") and member cards ("cartes adhérent") of every insured child, and the premium notices ("avis d'échéance").

- 2026-12-15: set the documents' `issuer` attribute (MAE) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
