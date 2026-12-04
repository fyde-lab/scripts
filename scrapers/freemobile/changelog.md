Downloads every line's monthly bills from Free Mobile's customer area (mobile.free.fr), with the SMS code.

- 2026-12-04: read the credentials callback's `?error=`: INTERNAL_ERROR and LEGACY_LOGIN_ERROR fail as script errors, the code is logged for the others — every refused login answers 401, so site errors were reported as INVALID_CREDENTIALS
