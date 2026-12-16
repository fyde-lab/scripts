Didaxis (eolys.didaxis.fr, "Eolys by Didaxis" employee portal): logs in over plain HTTP and fetches the payslips, employment contracts (with their D.U.E. and Pôle emploi certificates), bills and personal documents.

- 2026-12-15: set the documents' attributes: `issuer`, `employer` (payslips, contracts, Pôle emploi certificates, D.U.E.), `period_start`/`period_end` (payslip month, contract dates, bill period, a personal document's "du ... au ...") and `employment_contract_type` (CDI/CDD) — scripts now set documents' attributes, which the app no longer reads off the PDF
