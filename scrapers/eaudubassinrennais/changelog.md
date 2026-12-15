Scraper for Mon Espace, the customer portal of Eau du Bassin Rennais (monespace.eaudubassinrennais.fr), a French water utility: downloads its bills.

- 2026-12-15: set the bills' `issuer` and `reference` (the bill number) attributes — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-15: pass the invoice's date as `fyde.save_document`'s `issued_on` (through `helpers.iso_date`) — a document's issue date is now a field of its own the app sorts and filters on, set by scripts rather than read off the PDF
