Downloads the bills of the products bought from Darty (darty.com), the electronics/home-appliance retailer, from its customer area.

- 2026-12-04: added FIX_CHECK 1 on the login page (status, url, antibot markers, first 4 KB of the body), no behaviour change — the v2 and v3 reports both stop at HTTP 403 on every plain-HTTP request (session check and login page) with nothing telling which antibot answers, needed to decide whether a move to fyde.browser can pass
