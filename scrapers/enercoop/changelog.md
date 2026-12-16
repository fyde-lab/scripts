Scraper for Enercoop's customer area (mon-espace.enercoop.fr), the cooperative green electricity supplier: downloads the bills.

- 2026-12-15: set the bills' `issuer`, `reference` ("Réf. Facture") and `total_amount` ("Total TTC") attributes — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: read the bills listed on `/factures` itself and follow each year page's "Année précédente" link (unconfirmed) — ported from woob's enercoop module (pages.py `BillsPage.iter_documents` parses `/factures` and paginates through `a[@title="Année précédente"]`); only the dropdown's year links were read before
- 2026-12-15: download each bill from its own PDF link when it has one, the built `/invoice/<ref>/pdf` URL staying the fallback (unconfirmed) — ported from woob's enercoop module (pages.py `obj_url`: the bill container's `AbsoluteLink(".//a")`)
- 2026-12-15: read a bill's reference, amount and dd/mm/yyyy date from its row's columns when its text doesn't match the year/month pattern (unconfirmed) — ported from woob's enercoop module (pages.py: `#facture-table` `.js-accordion-container`, `div/div[2..4]`)
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
