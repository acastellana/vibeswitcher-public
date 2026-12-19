# A waiting answer's seal across a server restart (T41, the clock-seams review's finding)

1. Kept: for each `.user` seal, the SHA-256 of the words the host sealed and the agent pid it sealed them for (with the session it found that agent in).
2. Where: in the host's vault, beside the seal (`LeadVaultV2.Book.plugin`, keys `seal:posted:<id>`: no new stored field), dropped with the seal.
3. Who writes it: the host alone, inside `.seal`, from the message it is signing at that moment: no request sets it.
4. Who reads it: the app alone (`postedUserSeals`, refused to every session as every `vaultV2` request), only seals live and unretired.
5. A restarted server asks once, takes each as its own post at the terminal the host lists for that session (none listed: retired at the next look).
6. Then as before: renewed while that line waits as sealed (digest and pid from the vault), retired once taken, gone, or taken while it was down.
7. A session can't use it: it never reaches the vault, and an inbox line it rewrites under a kept id differs from the kept digest, so nothing renews.
8. A restarted server can't mint with it: it names seals the host already made; renewal stays the host's (live, unretired, unchecked, two-hour cap).
9. Nor seal other words: a renewal extends the seal of those exact words (its HMAC covers the id, the text, the agent pid and the time), no other.
10. Lost on a host restart, as every seal is (the vault starts over); the seals' wall clock stays (a monotonic clock is left for later).
