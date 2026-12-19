#!/usr/bin/env python3
"""The spike's passer (slice 1; device keys' slice-18 question): run by systemd as the service of a root system socket
unit, with User= the uid, it receives the held listening socket as fd 3 (LISTEN_FDS) and hands a copy to the uid's
host over a unix socket in the uid's runtime folder (/run/user/UID, 0700: no other account reaches it), by SCM_RIGHTS.
The socket unit (PID 1, root) keeps holding the port whatever the passer or the host do.

  spike-passer.py /run/user/1000/vs-serve-spike.sock

Standard library only.
"""
import os, socket, sys

SD_LISTEN_FDS_START = 3


def main():
    path = sys.argv[1]
    if os.environ.get("LISTEN_PID") != str(os.getpid()) or os.environ.get("LISTEN_FDS") != "1":
        sys.exit("passer: no socket from systemd (LISTEN_PID=%s LISTEN_FDS=%s)"
                 % (os.environ.get("LISTEN_PID"), os.environ.get("LISTEN_FDS")))
    held = socket.socket(fileno=SD_LISTEN_FDS_START)
    print("passer: holding %r as uid %d" % (held.getsockname(), os.getuid()), flush=True)
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    old = os.umask(0o077)
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(path)
    os.umask(old)
    srv.listen(4)
    while True:
        conn, _ = srv.accept()
        try:
            socket.send_fds(conn, [b"S"], [held.fileno()])
            print("passer: handed the socket over", flush=True)
        finally:
            conn.close()


if __name__ == "__main__":
    main()
