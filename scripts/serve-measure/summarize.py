#!/usr/bin/env python3
"""Slice 1's answers from one serve-measure.sh run folder, as the note quotes them.

  summarize.py ~/.cache/vs-serve-measure/run-<time>

For each client pass (linuxhost, mac; https and tcp; the spike), each test: what the backend received of the
identity headers, Host, X-Forwarded-*, Sec-Fetch-*, the PROXY headers, which backend connection carried it, and the
/proc/net/tcp client-side row (count, state, uid). Then the files the other questions read. Standard library only.
"""
import glob, json, os, sys

WATCH = ("tailscale", "x-forwarded", "forwarded", "x-real-ip", "host", "sec-fetch", "origin", "upgrade")


def interesting(headers):
    return [[k, v] for k, v in headers if k.lower().startswith(WATCH) or k.lower().replace("_", "-").startswith("tailscale")]


def row(body):
    p = body.get("proof", {})
    if not p.get("available"):
        return "no /proc"
    c = p["client_side"]
    return "client-side rows %d %s" % (len(c), [(r["state"], r["uid"]) for r in c])


def show(body):
    if not isinstance(body, dict):
        return "  not JSON: %r" % (body,)[:200]
    out = ["  backend conn %s req %s, peer %s, %s" % (body.get("conn"), body.get("req"), body.get("peer"), row(body))]
    if body.get("proxy_headers"):
        out.append("  PROXY: %s" % json.dumps(body["proxy_headers"]))
    out.append("  headers: %s" % json.dumps(interesting(body.get("headers", []))))
    if body.get("websocket"):
        out.append("  websocket: %s" % json.dumps(body["websocket"]))
    return "\n".join(out)


def summarize_client(path):
    print("\n### %s" % os.path.basename(path))
    for line in open(path):
        try:
            t = json.loads(line)
        except ValueError:
            print("  (not JSON) %s" % line.strip()[:200])
            continue
        print("- %s: sent %s" % (t["test"], json.dumps(t["sent"])))
        got = t["got"]
        items = got if isinstance(got, list) else [got]
        for g in items:
            if "error" in g:
                print("  ERROR %s" % g["error"])
            elif "frame" in g:
                print("  %s" % g["status"])
                print(show(g["frame"]))
            elif "body" in g:
                if not g["status"].split()[1].startswith("2"):
                    print("  status %s" % g["status"])
                print(show(g["body"]))
            else:
                print("  %s" % json.dumps(g)[:300])


def main():
    run = sys.argv[1]
    for f in ["version.txt", "saved-operator.json", "operator-cleared.json", "operator-set.json", "final-operator.json",
              "restored.txt", "steps.txt", "non-operator-write.rc", "serve-status-as-uid.json.rc",
              "prefs-as-uid.rc.txt.rc", "serve-status-as-non-operator.json.rc", "prefs-as-non-operator.rc.txt.rc"]:
        p = os.path.join(run, f)
        if os.path.exists(p):
            print("== %s\n%s" % (f, open(p).read().rstrip()))
    for f in sorted(glob.glob(os.path.join(run, "serve-with-*-entry.json"))):
        d = json.load(open(f))
        print("== %s (47899 only)\nTCP %s\nWeb %s" % (os.path.basename(f), json.dumps((d.get("TCP") or {}).get("47899")),
              json.dumps({k: v for k, v in (d.get("Web") or {}).items() if k.endswith(":47899")})))
    for f in ["direct-local-connect.jsonl", "client-https-linuxhost.jsonl", "mac-https.jsonl", "client-tcp-linuxhost.jsonl",
              "mac-tcp.jsonl", "spike-direct.jsonl", "client-spike.jsonl", "client-spike-queued.jsonl"]:
        p = os.path.join(run, f)
        if os.path.exists(p):
            summarize_client(p)
    for f in sorted(glob.glob(os.path.join(run, "whois-*.json"))):
        try:
            d = json.load(open(f))
            print("== %s: login %s, node %s, tags %s" % (os.path.basename(f), d.get("UserProfile", {}).get("LoginName"),
                  d.get("Node", {}).get("Name"), d.get("Node", {}).get("Tags")))
        except ValueError:
            print("== %s: %s" % (os.path.basename(f), open(f).read()[:200]))
    for f in ["spike-units.txt", "spike-bind-while-held.json", "spike-bind-host-stopped.json",
              "spike-passer-journal.txt", "spike-host-journal.txt"]:
        p = os.path.join(run, f)
        if os.path.exists(p):
            print("== %s\n%s" % (f, open(p).read().rstrip()))


if __name__ == "__main__":
    main()
