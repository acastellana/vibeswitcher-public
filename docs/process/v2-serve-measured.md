# v2 seamless, slice 1: `tailscale serve` measured on linuxhost

Measured on 2026-12-01 on linuxhost: Linux 6.8 (Ubuntu), systemd 255, Tailscale 1.104.7, kernel tun. This is slice 1
of the seamless tailnet design (`docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md` on the design branch,
e41ecf04). It answers review items I3 and I4.

The user ran `scripts/serve-measure/run-from-mac.sh` from the Mac. It ran `serve-measure.sh` on linuxhost, which asked
before each change, and a second client pass from the Mac. Everything it saw is in linuxhost's
`~/.cache/vs-serve-measure/run-20261201-191934-mac/`. `scripts/serve-measure/summarize.py <run folder>` prints the
lines quoted here. Two devices made requests, both signed in to the owner's login and both untagged: linuxhost itself
(called "linuxhost" below) and the Mac.

**Proxy mode: TLS-terminated TCP with PROXY v2** (`--tls-terminated-tcp=… --proxy-protocol=2`). The HTTPS proxy
mode is off. It fails the design's per-connection admission: serve sent requests from two different devices down one
backend connection (§1, §2).

**The spike worked.** A root system socket unit held the backend, and its socket reached the user's host service. The
port stayed held while the host was down, and a request sent during that time was answered once the host came back
(§9). Linux reads can go ahead.

## The scratch endpoint, and what was restored

- **Recorded first, read-only.** `tailscale serve status --json`: 17 TCP ports, all HTTPS (443 with ten path
  handlers, 3215, 3220, 3850, 3880, 8088 and others), sha256 `6643ca3c3aece354…`. `OperatorUser`: present, the user's own account name.
- **Order.** `holder.py` held `127.0.0.1:47898` (its LISTEN row in `/proc/net/tcp` was uid 1000) before any entry
  named that port. Each entry was set on 47899 and removed by its own flags (`--https=47899 off`,
  `--tls-terminated-tcp=47899 off`; never `serve reset`), always before the holder let go. 47830 was never named.
- **Steps run** (`steps.txt`): 4 sudo lines (spike install and remove, operator clear and restore) and 7 serve
  writes. All exited 0, except step 10's write as a non-operator, which was expected to fail and did.
- **The end.** `restored: identical`. The final `serve status --json` was byte-identical to the saved copy, and
  OperatorUser was the user's account again. The spike's unit files were gone, and 47898 had no LISTEN row.

The entries as `serve status --json` showed them (47899 only), the shapes slice 2's `ServeExact` parses:

```json
HTTPS proxy:  "TCP": {"47899": {"HTTPS": true}},
              "Web": {"linuxhost.<tailnet>.ts.net:47899": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:47898"}}}}
TCP + PROXY:  "TCP": {"47899": {"TCPForward": "127.0.0.1:47898", "TerminateTLS": "linuxhost.<tailnet>.ts.net", "ProxyProtocol": 2}},
              "Web": {} (no 47899 key)
```

## The answers

### 1. `Tailscale-User-Login`: overwritten, duplicated, absent

| Sent by the client | HTTPS proxy: the backend got | TCP + PROXY: the backend got |
|---|---|---|
| none | exactly one: the owner's login, plus `Tailscale-User-Name`, `-Profile-Pic` and `Tailscale-Headers-Info` | none |
| `Tailscale-User-Login: spoof@example.com` (with Name and Profile-Pic) | the owner's login, once; the client's three dropped | the client's, untouched |
| two `Tailscale-User-Login` lines | the owner's login, once | both of the client's |
| `tailscale-user-login` (lowercase) | dropped: same header to Go | the client's, as sent |
| `Tailscale_User_Login` (underscore) | **passed through** as `Tailscale_user_login` next to the real one | the client's, as sent |

Same result from linuxhost and the Mac. In HTTPS mode serve strips the client's copies and sets exactly one, but only
for the hyphenated name. A backend that folds `_` into `-` (as CGI and some frameworks do) would see two logins.
**Absent for a tagged peer: not measured.** The tailnet has no tagged device to send from.

### 2. `X-Forwarded-For` and the other forwarding headers

| Sent | HTTPS proxy | TCP + PROXY |
|---|---|---|
| none | exactly one `X-Forwarded-For`: the peer's tailnet address (linuxhost's own address from linuxhost, the Mac's from the Mac); `X-Forwarded-Host` = the request's Host; `X-Forwarded-Proto: https` | none |
| one, two, or a list (`203.0.113.7, 198.51.100.9`) | replaced: exactly one, the peer's address | the client's, untouched |
| `Forwarded: for=…` | dropped | the client's |
| `X-Forwarded-Host: evil.example`, `X-Forwarded-Proto: http` | replaced by serve's | the client's |
| `X-Real-IP: 203.0.113.7` | **passed through** | the client's |

`whois --json` of each address (as the uid, exit 0) gave the expected node (linuxhost, the Mac), the owner's login,
`StableID` and `Tags: null`.

**The finding that decides the mode: in HTTPS mode serve pools backend connections across peers.** Backend connection 2
carried linuxhost's 15 requests and then the Mac's: 3 requests sent on one client connection, then 3 separate client
connections, all on connection 2 (`req` 2 to 35). A WebSocket upgrade got its own backend connection (3 for
linuxhost, 4 for the Mac). So in HTTPS mode the 4-tuple proof (§5) shows only that tailscaled is the peer. It can't
bind the connection to one device. Identity would have to be read from each request's header, which contradicts the
design's "admission lives in the server's memory for that connection only".

In TCP mode each client connection is its own backend connection: separate client connections arrived as 20, 21 and
22, and three requests on one client connection stayed on 19.

### 3. PROXY provenance under `--tls-terminated-tcp`

- **Every TCP-mode connection began with one PROXY v2 header** (command PROXY, TCP over IPv4, 12-byte body, no
  TLVs).
- **`src` is the client device's tailnet address and source port**: linuxhost's own from linuxhost, the Mac's from the
  Mac. Each differed per connection, and whois of the address named the right device.
- **`dst` is linuxhost's tailnet address with the backend port 47898, not the entry's 47899.** Don't check `dst`'s
  port.
- **A client can't forge it.** A client that sends its own `PROXY TCP4 203.0.113.7 …` line gets it delivered after
  the daemon's v2 header, as stream data. So the node must trust exactly the first header and treat anything after it
  as HTTP: a second PROXY line is a malformed request.
- In HTTPS mode the same injected line got `400 Bad Request` from serve and never reached the backend.

### 4. Is Host passed through?

Yes, unchanged, in both modes. `Host: evil.example` and `Host: linuxhost…:443`, sent over TLS to 47899 with the right
SNI, reached the 47899 backend as sent. serve routes by SNI and listening port, not by Host. In HTTPS mode
`X-Forwarded-Host` copies the same value. So a Host check sees what the client sent. It still holds a browser to the
exact name and port, but it proves nothing about the route.

### 4b. WebSocket upgrades

They work in both modes, from linuxhost and from the Mac. The client sent `Upgrade: websocket` with an exact
`Origin`, got `HTTP/1.1 101 Switching Protocols`, sent one masked frame (`ping-from-linuxhost`, `ping-from-mac`), and
got it echoed back in the holder's reply frame.

- **HTTPS proxy:** serve passed the upgrade to the backend with its identity and forwarding headers set (one login,
  one `X-Forwarded-For`, as in §1 and §2), and **each upgrade got its own backend connection** (3 for linuxhost, 4 for
  the Mac): a WebSocket isn't pooled with other requests. The client-side `/proc/net/tcp` row was one, uid 0.
- **TCP + PROXY:** an upgrade is just bytes on the client's own connection. The backend saw the daemon's PROXY v2
  header (the right device's address), then the client's request and frames untouched (connections 23 and 40). The
  client-side row was one, uid 0.

So the chosen mode carries the page's WebSocket as one connection, admitted once by the PROXY address and whois.

### 5. The `/proc/net/tcp` 4-tuple row

At accept, holder.py looked for rows whose local address and port are the accepted socket's peer, and whose remote
address and port are the backend (`127.0.0.1:47898`).

- **serve's connections:** exactly one row each, `ESTABLISHED`, **uid 0**. That held for every connection in both
  modes, from linuxhost and the Mac, and again through the spike's handed socket.
- **A local account's own connection to the backend** (`direct-local-connect`): one row, **uid 1000**. The proof
  tells the two apart.
- **A source-port-only match is ambiguous.** In the dry run the peer's source port matched 3 rows, against the 4-tuple
  match's 1. That confirms I3's concern.
- The server-side row (local = backend) carries the listener's uid. Under the spike's root unit that is uid 0 too, so
  the direction of the match matters.

### 6. Can the uid read `serve status --json` and `debug prefs`?

Yes, both exit 0, in both operator states: as the operator and after `--operator=`. Every local account can read the
whole serve configuration and the prefs (private keys show as zeros: `privkey:0000…`). Slice 2's reads don't need
root. They need only `/usr/bin/tailscale` (root-owned, 0755).

### 7. OperatorUser: set, cleared by `--operator=`, unset

| State | `debug prefs` | What the uid could do |
|---|---|---|
| set (as found; step 11 set it back) | `"OperatorUser": "<user>"` (the user's account) | change serve without sudo (steps 1–7 ran as the uid) |
| cleared by `sudo tailscale set --operator=` | **the key is absent** (`present: false`): the field is omitted when empty | read serve and prefs; `tailscale serve --bg --https=47899 …` refused: `Access denied: serve config denied` (exit 1), nothing changed |

So for the C13 refusal, absent means unset: a never-set node looks the same, since the field is omitted when empty.
An unreadable prefs read still counts as an operator. **Today the user's own account is linuxhost's operator**, so the
C13 refusal would keep reads off until the user runs `sudo /usr/bin/tailscale set --operator=` knowingly. Whether
anything else on linuxhost relies on that is the user's call.

### 8. `Sec-Fetch-Site` between two ts.net names

- **What serve does:** it passes `Sec-Fetch-Site`, `Sec-Fetch-Mode` and `Origin` through unchanged in both modes.
  The node sees exactly what the browser sent.
- **What the browser sends:** `ts.net` is on the Public Suffix List (`ts.net` and `*.c.ts.net`, Tailscale's entry,
  checked against publicsuffix.org's list 2026-12-01). So the site is `<tailnet>.ts.net`, and a page on one node of
  the tailnet fetching another node's origin is **`same-site`, not `cross-site`**.
- **Not measured in a browser.** That needs a second https ts.net name under our control, which means a serve write
  on another machine.
- **For the gate:** `Sec-Fetch-Site` can't tell another tailnet node's page from ours. The serve policy must require
  the exact `Origin` (`https://<name>:47830`).

### 9. The spike: a root system socket unit handing its socket to the user's host service

The setup:

- **`vs-serve-spike.socket`:** a system unit, `ListenStream=127.0.0.1:47898`, `Accept=no`, so PID 1 (root) holds the
  socket.
- **`vs-serve-spike.service`:** `User=<user>` (the uid), never root. It gets the socket as fd 3 (`LISTEN_FDS=1`) and hands a
  copy by `SCM_RIGHTS` over `/run/user/1000/vs-serve-spike.sock`. That folder is the uid's own, 0700.
- **The host:** a user unit (`systemd-run --user`) running holder.py, which takes the socket from there and accepts
  on it.

| Check | Result |
|---|---|
| Units up | socket `active/running`, `Listen=127.0.0.1:47898 (Stream)`; passer `active/running` as `User=<user>`; journal: "holding ('127.0.0.1', 47898) as uid 1000", "handed the socket over" (twice: start and restart) |
| Who holds the port | LISTEN row uid **0** (PID 1) |
| The host took the socket | yes: user unit `vs-serve-spike-host` accepted on `127.0.0.1:47898` |
| Through serve (TCP + PROXY entry on 47899 → the held socket) | answered; PROXY v2 first; the client-side row exactly one, uid 0 |
| Host stopped | LISTEN row still uid 0; the port stays held |
| Another bind by the uid while held (host up or down) | `127.0.0.1`, `0.0.0.0`, `::` each refused, plain, `SO_REUSEADDR` and `SO_REUSEPORT` alike (`Address already in use`) |
| `[::1]:47898` | **bindable** by the uid: a different address |
| A request sent while the host was down | queued in the held socket's backlog, answered by the restarted host (1 of 1) |
| Removed (`systemctl stop`, `rm`, `daemon-reload`) | no LISTEN row on 47898; the unit files gone |

For slice 5:

- **The backend must be spelled `127.0.0.1:47831` everywhere**, in serve's target and in the unit. Never `localhost`:
  another account can bind `[::1]` on the same port, and a `localhost` target may dial it. Some of linuxhost's
  existing entries use `localhost:` targets; that's not ours to change.
- **The passer runs as the uid and holds its own copy.** That is harmless for the reservation (PID 1 holds the port
  whatever the passer does). But production should run fixed text, not a file in the uid's cache: a root-owned
  program, or the host binary's own small hand-off mode.

## Which mode, and why

**TLS-terminated TCP with PROXY v2:**

```sh
tailscale serve --bg --tls-terminated-tcp=47830 --proxy-protocol=2 tcp://127.0.0.1:47831
```

(Spelled as measured, at 47899 → 47898. `--yes` skips the prompt.)

The gate reads:

- **The connection:** exactly one `ESTABLISHED` `/proc/net/tcp` row from the peer to the backend, uid 0.
- **The client:** the first PROXY v2 header's `src`, and only the first.
- **The identity:** `tailscale whois --json` of that address (login byte for byte, `StableID`, untagged), readable by
  the uid.
- **Every identity and forwarding header ignored.**

One client connection is one backend connection, so the admission really is per connection, as the design says.

The HTTPS proxy mode is off. Its header handling is good: exactly one login and one `X-Forwarded-For`, client copies
replaced. But serve multiplexes different devices over one backend connection (§2), so neither the 4-tuple row nor a
per-connection admission names one peer. It also lets `Tailscale_User_Login` and `X-Real-IP` through.

## What failed or wasn't measured

- **The first attempt timed out** on ssh while linuxhost was at load 49 from CI runs. The retry is the run above.
- **The Mac's pass looked late:** serve-measure.sh waited the full 3 minutes per mode for the Mac's done marker,
  although the Mac's 15 tests per mode had arrived within seconds. The wait tested `-s` (non-empty) on a file made by
  `touch`. The data is complete. Fixed in 4c6cc37a (`-e`, and `-S` for the passer's socket, which logged "didn't
  appear" for the same reason although the hand-off worked).
- **The holder logged one timeout**, on HTTPS-mode backend connection 2: serve's pooled keep-alive connection, idle
  past the holder's 15 s read timeout. Expected; nothing was lost.
- **Not measured:**
  - the login header for a tagged peer (no tagged device in the tailnet);
  - `Sec-Fetch-Site` in a real browser between two ts.net names (§8);
  - "unset" on a node that never had an operator (cleared shows the key absent; omitted when empty).
- **Seen in passing:** linuxhost also runs a second `tailscaled` (userspace networking) inside a Docker container. It's
  another node with its own namespace, and serve's connections here came from the host's tailscaled (uid 0 rows on
  the host's loopback). It doesn't affect the measurements.
