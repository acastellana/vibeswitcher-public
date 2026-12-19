#!/usr/bin/env python3
"""The client side of slice 1's serve measurements: requests to the scratch entry https://NAME:47899 with the headers
each question needs, written raw so duplicates and spellings reach serve exactly as sent. The holder answers with
what the backend received; each test is one JSON line on stdout: {label, mode, test, sent, got}.

  client.py --mode https --name linuxhost.<tailnet>.ts.net --label linuxhost
  client.py --mode tcp   --name ... --label mac
  client.py --mode https --plain 127.0.0.1:NNNN --label selftest     (no TLS: the local self-test)

Standard library only.
"""
import argparse, base64, json, os, socket, ssl, sys, time

SCRATCH_ENTRY = 47899


def context():
    ctx = ssl.create_default_context()
    if not ctx.get_ca_certs() and os.path.exists("/etc/ssl/cert.pem"):  # macOS's /usr/bin/python3
        ctx = ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    return ctx


class Conn:
    def __init__(self, args):
        if args.plain:
            host, port = args.plain.rsplit(":", 1)
            self.s = socket.create_connection((host, int(port)), timeout=15)
        else:
            raw = socket.create_connection((args.name, SCRATCH_ENTRY), timeout=15)
            self.s = context().wrap_socket(raw, server_hostname=args.name)
        self.buf = b""

    def send(self, data):
        self.s.sendall(data)

    def response(self):
        while b"\r\n\r\n" not in self.buf:
            chunk = self.s.recv(65536)
            if not chunk:
                raise EOFError("closed before a response; got %r" % self.buf[:300])
            self.buf += chunk
        head, self.buf = self.buf.split(b"\r\n\r\n", 1)
        lines = head.decode("latin-1").split("\r\n")
        hdrs = {l.split(":", 1)[0].lower(): l.split(":", 1)[1].strip() for l in lines[1:] if ":" in l}
        n = int(hdrs.get("content-length", "0"))
        while len(self.buf) < n:
            chunk = self.s.recv(65536)
            if not chunk:
                break
            self.buf += chunk
        body, self.buf = self.buf[:n], self.buf[n:]
        try:
            body = json.loads(body)
        except ValueError:
            body = body.decode("latin-1")
        return {"status": lines[0], "body": body}

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def request(path, host, extra=()):
    lines = ["GET %s HTTP/1.1" % path, "Host: %s" % host]
    lines += ["%s: %s" % kv for kv in extra]
    lines += ["User-Agent: vs-serve-measure", "Accept: */*"]
    return ("\r\n".join(lines) + "\r\n\r\n").encode()


def one(args, test, extra=(), host=None, prefix=b""):
    host = host or "%s:%d" % (args.name, SCRATCH_ENTRY)
    c = Conn(args)
    try:
        c.send(prefix + request("/" + test, host, extra))
        got = c.response()
    except Exception as e:  # a refusal is an answer too
        got = {"error": repr(e)}
    finally:
        c.close()
    return {"sent": {"host": host, "headers": [list(kv) for kv in extra], "prefix": prefix.decode("latin-1")},
            "got": got}


def keepalive(args, test, n=3):
    c = Conn(args)
    out = []
    try:
        for i in range(n):
            c.send(request("/%s-%d" % (test, i), "%s:%d" % (args.name, SCRATCH_ENTRY)))
            out.append(c.response())
    except Exception as e:
        out.append({"error": repr(e)})
    finally:
        c.close()
    return {"sent": {"requests_on_one_client_connection": n}, "got": out}


def separate(args, test, n=3):
    return {"sent": {"client_connections": n},
            "got": [one(args, "%s-%d" % (test, i))["got"] for i in range(n)]}


def websocket(args, test):
    c = Conn(args)
    key = base64.b64encode(os.urandom(16)).decode()
    try:
        c.send(request("/" + test, "%s:%d" % (args.name, SCRATCH_ENTRY),
                       [("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Version", "13"),
                        ("Sec-WebSocket-Key", key), ("Origin", "https://%s:%d" % (args.name, SCRATCH_ENTRY))]))
        while b"\r\n\r\n" not in c.buf:
            chunk = c.s.recv(4096)
            if not chunk:
                raise EOFError("closed before 101; got %r" % c.buf[:300])
            c.buf += chunk
        head, c.buf = c.buf.split(b"\r\n\r\n", 1)
        status = head.split(b"\r\n")[0].decode()
        if " 101 " not in status + " ":
            return {"sent": {"upgrade": True}, "got": {"status": status, "head": head.decode("latin-1")}}
        payload = b"ping-from-" + args.label.encode()
        mask = os.urandom(4)
        c.send(bytes([0x81, 0x80 | len(payload)]) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))
        while len(c.buf) < 4:
            c.buf += c.s.recv(65536)
        n, off = c.buf[1] & 0x7F, 2
        if n == 126:
            n, off = int.from_bytes(c.buf[2:4], "big"), 4
        while len(c.buf) < off + n:
            c.buf += c.s.recv(65536)
        frame = json.loads(c.buf[off:off + n])
        return {"sent": {"upgrade": True, "payload": payload.decode()},
                "got": {"status": status, "frame": frame}}
    except Exception as e:
        return {"sent": {"upgrade": True}, "got": {"error": repr(e)}}
    finally:
        c.close()


def tests(args):
    n = args.name
    yield "plain", lambda: one(args, "plain")
    yield "login_spoofed", lambda: one(args, "login_spoofed", [("Tailscale-User-Login", "spoof@example.com"),
                                                      ("Tailscale-User-Name", "Spoof"),
                                                      ("Tailscale-User-Profile-Pic", "https://example.com/x.png")])
    yield "login_duplicated", lambda: one(args, "login_duplicated", [("Tailscale-User-Login", "one@example.com"),
                                                            ("Tailscale-User-Login", "two@example.com")])
    yield "login_other_spellings", lambda: one(args, "login_other_spellings", [("tailscale-user-login", "lower@example.com"),
                                                                      ("Tailscale_User_Login", "under@example.com")])
    yield "xff_spoofed", lambda: one(args, "xff_spoofed", [("X-Forwarded-For", "203.0.113.7")])
    yield "xff_duplicated", lambda: one(args, "xff_duplicated", [("X-Forwarded-For", "203.0.113.7"),
                                                        ("X-Forwarded-For", "198.51.100.9")])
    yield "xff_list", lambda: one(args, "xff_list", [("X-Forwarded-For", "203.0.113.7, 198.51.100.9")])
    yield "forwarded_others", lambda: one(args, "forwarded_others", [("Forwarded", "for=203.0.113.7"),
                                                            ("X-Forwarded-Host", "evil.example"),
                                                            ("X-Forwarded-Proto", "http"),
                                                            ("X-Real-IP", "203.0.113.7")])
    yield "host_other_name", lambda: one(args, "host_other_name", host="evil.example")
    yield "host_other_port", lambda: one(args, "host_other_port", host="%s:443" % n)
    yield "sec_fetch_passthrough", lambda: one(args, "sec_fetch_passthrough", [("Sec-Fetch-Site", "cross-site"),
                                                                      ("Sec-Fetch-Mode", "cors"),
                                                                      ("Origin", "https://evil.example")])
    yield "client_proxy_line", lambda: one(args, "client_proxy_line",
                                   prefix=b"PROXY TCP4 203.0.113.7 100.64.0.1 4444 47899\r\n")
    yield "keepalive_one_client_connection", lambda: keepalive(args, "keepalive")
    yield "separate_client_connections", lambda: separate(args, "separate")
    yield "websocket", lambda: websocket(args, "websocket")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", required=True, choices=["https", "tcp", "spike"])
    ap.add_argument("--name", required=True)
    ap.add_argument("--label", required=True)
    ap.add_argument("--plain")
    ap.add_argument("--only", help="comma-separated test names")
    a = ap.parse_args()
    only = set(a.only.split(",")) if a.only else None
    for name, run in tests(a):
        if only and name not in only:
            continue
        result = run()
        print(json.dumps(dict(label=a.label, mode=a.mode, test=name, at=time.time(), **result)), flush=True)


if __name__ == "__main__":
    main()
