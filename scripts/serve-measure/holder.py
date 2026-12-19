#!/usr/bin/env python3
"""The scratch backend for slice 1's serve measurements (docs/process/v2-serve-measured.md).

It holds 127.0.0.1:47898 (never anything else: the port is checked) and answers every request with what it saw, as
JSON: the accepted socket's four addresses, the /proc/net/tcp rows matching them (the client side's uid is the
question), any PROXY header in front of the stream (v1 or v2, and a second one if the client sent its own), the
request line and every header as received, duplicates and spelling kept. A WebSocket upgrade gets a 101 and one echoed
frame. Each request is also a JSON line in --log.

  holder.py --log FILE                  listen on 127.0.0.1:47898 itself (the measurement's holder)
  holder.py --log FILE --handoff PATH   take the listening socket from the spike's passer over a unix socket
  holder.py --log FILE --port N --any   local self-test on another port (no serve involved)

Standard library only: nothing is installed on linuxhost.
"""
import argparse, base64, hashlib, json, os, socket, struct, sys, threading, time

SCRATCH_PORT = 47898
V2_SIG = b"\r\n\r\n\x00\r\nQUIT\n"
lock = threading.Lock()
counter = {"conn": 0}


def hex_to_addr(h):
    ip, port = h.split(":")
    port = int(port, 16)
    raw = bytes.fromhex(ip)
    if len(raw) == 4:
        return socket.inet_ntop(socket.AF_INET, raw[::-1]), port
    # /proc/net/tcp6 stores four little-endian 32-bit words.
    words = b"".join(raw[i:i + 4][::-1] for i in range(0, 16, 4))
    return socket.inet_ntop(socket.AF_INET6, words), port


STATES = {"01": "ESTABLISHED", "02": "SYN_SENT", "03": "SYN_RECV", "06": "TIME_WAIT", "08": "CLOSE_WAIT", "0A": "LISTEN"}


def proc_rows():
    rows = []
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(path) as f:
                lines = f.read().splitlines()[1:]
        except OSError:
            continue
        for line in lines:
            parts = line.split()
            local, remote = hex_to_addr(parts[1]), hex_to_addr(parts[2])
            rows.append({"file": path, "local": list(local), "remote": list(remote),
                         "state": STATES.get(parts[3], parts[3]), "uid": int(parts[7]), "inode": int(parts[9])})
    return rows


def norm(addr):
    host, port = addr[0], addr[1]
    if host.startswith("::ffff:"):
        host = host[7:]
    return [host, port]


def proof(peer, local):
    """The rows the spec's 4-tuple proof looks at: the client side (local == peer, remote == ours), the server side,
    and every row that shares only the peer's source port (what a source-port-only match would have picked)."""
    rows = proc_rows()
    if not rows:
        return {"available": False}
    p, l = norm(peer), norm(local)
    client = [r for r in rows if norm(r["local"]) == p and norm(r["remote"]) == l]
    server = [r for r in rows if norm(r["local"]) == l and norm(r["remote"]) == p]
    same_port = [r for r in rows if r["local"][1] == p[1] or r["remote"][1] == p[1]]
    return {"available": True, "client_side": client, "server_side": server,
            "source_port_matches": len(same_port)}


def parse_proxy(buf):
    """(header dict or None, rest). v1 is a text line, v2 a binary block after its 12-byte signature."""
    if buf.startswith(b"PROXY "):
        end = buf.find(b"\r\n")
        if end < 0:
            return None, buf
        return {"version": 1, "line": buf[:end].decode("latin-1")}, buf[end + 2:]
    if buf.startswith(V2_SIG) and len(buf) >= 16:
        ver_cmd, fam, length = buf[12], buf[13], struct.unpack("!H", buf[14:16])[0]
        if len(buf) < 16 + length:
            return None, buf
        body = buf[16:16 + length]
        info = {"version": 2, "command": "PROXY" if ver_cmd & 0x0F == 1 else "LOCAL", "family_byte": fam,
                "length": length}
        if fam >> 4 == 1 and len(body) >= 12:
            info.update(src=[socket.inet_ntop(socket.AF_INET, body[0:4]), struct.unpack("!H", body[8:10])[0]],
                        dst=[socket.inet_ntop(socket.AF_INET, body[4:8]), struct.unpack("!H", body[10:12])[0]])
        elif fam >> 4 == 2 and len(body) >= 36:
            info.update(src=[socket.inet_ntop(socket.AF_INET6, body[0:16]), struct.unpack("!H", body[32:34])[0]],
                        dst=[socket.inet_ntop(socket.AF_INET6, body[16:32]), struct.unpack("!H", body[34:36])[0]])
        tlv = body[36 if fam >> 4 == 2 else 12:]
        if tlv:
            info["tlv_hex"] = tlv.hex()
        return info, buf[16 + length:]
    return None, buf


def read_until(conn, buf, marker, limit=65536):
    while marker not in buf:
        if len(buf) > limit:
            raise ValueError("head too long")
        chunk = conn.recv(4096)
        if not chunk:
            raise EOFError
        buf += chunk
    return buf


def ws_accept(key):
    return base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()


def read_ws_frame(conn, buf):
    while len(buf) < 2:
        buf += conn.recv(4096)
    b1 = buf[1]
    n, off = b1 & 0x7F, 2
    if n == 126:
        while len(buf) < 4:
            buf += conn.recv(4096)
        n, off = struct.unpack("!H", buf[2:4])[0], 4
    masked = b1 & 0x80
    need = off + (4 if masked else 0) + n
    while len(buf) < need:
        buf += conn.recv(4096)
    if masked:
        mask = buf[off:off + 4]
        data = bytes(c ^ mask[i % 4] for i, c in enumerate(buf[off + 4:need]))
    else:
        data = buf[off:need]
    return data, bool(masked)


def ws_frame(text):
    data = text.encode()
    head = bytes([0x81]) + (bytes([len(data)]) if len(data) < 126 else bytes([126]) + struct.pack("!H", len(data)))
    return head + data


def handle(conn, log):
    with lock:
        counter["conn"] += 1
        cid = counter["conn"]
    peer, local = conn.getpeername(), conn.getsockname()
    seen = {"conn": cid, "accepted_at": time.time(), "peer": list(peer[:2]), "local": list(local[:2]),
            "proof": proof(peer, local)}
    conn.settimeout(15)
    buf = b""
    proxies = []
    try:
        buf = conn.recv(65536)
        # Up to two PROXY headers in front: the daemon's, then one a client may have sent itself.
        for _ in range(2):
            if buf.startswith(b"PROXY") or buf.startswith(V2_SIG[:4]):
                while True:
                    hdr, rest = parse_proxy(buf)
                    if hdr is not None or len(buf) > 4096:
                        break
                    buf += conn.recv(4096)
                if hdr is None:
                    break
                proxies.append(hdr)
                buf = rest
                if not buf:
                    buf = conn.recv(65536)
        seen["proxy_headers"] = proxies
        req_no = 0
        while True:
            buf = read_until(conn, buf, b"\r\n\r\n")
            head, buf = buf.split(b"\r\n\r\n", 1)
            lines = head.decode("latin-1").split("\r\n")
            req_no += 1
            headers = []
            for line in lines[1:]:
                k, _, v = line.partition(":")
                headers.append([k, v.strip()])
            entry = dict(seen, req=req_no, at=time.time(), request_line=lines[0], headers=headers)
            if req_no > 1:
                entry["proof"] = proof(peer, local)  # same connection, looked at again
            lower = {k.lower(): v for k, v in headers}
            length = int(lower.get("content-length", "0") or 0)
            while len(buf) < length:
                buf += conn.recv(4096)
            buf = buf[length:]
            if lower.get("upgrade", "").lower() == "websocket":
                conn.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                              "Sec-WebSocket-Accept: %s\r\n\r\n" % ws_accept(lower.get("sec-websocket-key", ""))).encode())
                data, masked = read_ws_frame(conn, buf)
                entry["websocket"] = {"echoed": data.decode("latin-1"), "client_frame_masked": masked}
                write_log(log, entry)
                conn.sendall(ws_frame(json.dumps(entry)))
                return
            write_log(log, entry)
            body = json.dumps(entry).encode()
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
                         b"Connection: keep-alive\r\n\r\n" % len(body) + body)
    except (EOFError, socket.timeout, ConnectionError, ValueError, OSError) as e:
        if not isinstance(e, EOFError):
            write_log(log, dict(seen, error=repr(e), proxy_headers=proxies, leftover=buf[:200].decode("latin-1")))
    finally:
        conn.close()


def write_log(path, entry):
    with lock, open(path, "a") as f:
        f.write(json.dumps(entry) + "\n")


def take_from_passer(path):
    """The spike: connect to the passer's unix socket and receive the held listening socket (SCM_RIGHTS)."""
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(path)
    msg, fds, _, _ = socket.recv_fds(s, 16, 1)
    s.close()
    if not fds:
        sys.exit("holder: the passer sent no socket")
    return socket.socket(fileno=fds[0])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log", required=True)
    ap.add_argument("--port", type=int, default=SCRATCH_PORT)
    ap.add_argument("--any", action="store_true", help="self-test: allow a port other than 47898")
    ap.add_argument("--handoff", help="the passer's unix socket (the spike)")
    ap.add_argument("--ready", help="a file written once listening")
    a = ap.parse_args()
    if a.port != SCRATCH_PORT and not a.any:
        sys.exit("holder: only the scratch port %d" % SCRATCH_PORT)
    if a.handoff:
        srv = take_from_passer(a.handoff)
        where = srv.getsockname()
        if where[1] != SCRATCH_PORT and not a.any:
            sys.exit("holder: the passer's socket is %r, not the scratch port" % (where,))
    else:
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.bind(("127.0.0.1", a.port))
        srv.listen(64)
    if a.ready:
        with open(a.ready, "w") as f:
            f.write("%d %s\n" % (os.getpid(), json.dumps(list(srv.getsockname()))))
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn, a.log), daemon=True).start()


if __name__ == "__main__":
    main()
