Scraper for e-Ticket by Qiis (eticket.qiis.fr), a school canteen/after-school billing service: downloads the invoices and the family's documents.

- 2026-12-15: set the invoices' `issued_on` (`invoiceDate`), `reference` and `total_amount` (`totalAmountTTCCent`) — scripts now set documents' attributes, which the app no longer reads off the PDF
- 2026-12-04: removed `debug_http_dump` from manifest.json — the sdk now always records response bodies (and opened pages' HTML) in run reports, so a failed run in the app shows what the site answered
