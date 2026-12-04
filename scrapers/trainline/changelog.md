Downloads the purchase/refund proofs of every Trainline (thetrainline.com) booking through its JSON account API.

- 2026-12-04: landed the 2026-12-03 fix replacing FIX_CHECK 1: sign in with POST /login-service/api/login (403 = bad credentials, DataDome's 403 a block), check the session with /login-service/v6/user, and stop with an explicit error once signed in until the bookings listing is ported — the v5_1 API answers 404
- 2026-12-04: added FIX_CHECK 1 logs (home page login links, forms, script srcs, auth/api URL contexts, DataDome markers, sign-in response body) — production reports at v2 and v3 show `api/v5_1/account/signin` answering HTTP 404, so the endpoint is gone and its replacement must be found
