Scraper for Viasanté Mutuelle's member area (adherent.viasante.fr, formerly adherent.mutuelle-viasante.fr): downloads the mail documents (reimbursement statements, certificates...) of every contract.

- 2026-12-15: set the documents' `issued_on` (`creationDate`), `issuer` (Viasanté Mutuelle) and `contract_reference` (`numContrat`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
