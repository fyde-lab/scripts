Scraper for the "Cesu" personal space (www.cesu.urssaf.fr), the Urssaf service for declaring and paying a household employee (particulier employeur) under the "Chèque Emploi Service Universel" scheme.

- 2026-12-15: set the payslips' and tax certificates' `issuer` attribute (Cesu (Urssaf)) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
