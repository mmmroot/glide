"""Guest-only transport negative controls. No Internet request is required."""
import socket
import subprocess
import sys
from bridge import PORT, require


def isolation():
    for family, destination in ((socket.AF_INET, "192.0.2.1"), (socket.AF_INET6, "2001:db8::1")):
        args = ["/sbin/route", "-n", "get"]
        if family == socket.AF_INET6:
            args.append("-inet6")
        route = subprocess.run(args + ["default"], capture_output=True)
        require(not route.stdout and b"not in table" in route.stderr)
        for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
            with socket.socket(family, kind) as sock:
                sock.settimeout(2)
                try:
                    sock.connect((destination, 443))
                except OSError as error:
                    import errno
                    require(error.errno in (errno.EHOSTUNREACH, errno.ENETUNREACH, errno.EADDRNOTAVAIL))
                else:
                    raise ValueError("route")


def negative():
    for address in ("denied.invalid:443", "127.0.0.1:443", "denied.invalid:80"):
        with socket.create_connection(("127.0.0.1", PORT), timeout=6) as client:
            client.sendall(f"CONNECT {address} HTTP/1.1\r\nHost: {address}\r\n\r\n".encode())
            require(client.recv(100).startswith(b"HTTP/1.1 403 "))


if __name__ == "__main__":
    isolation()
    if sys.argv[1:] == ["proxy"]:
        negative()
    print("SAFE")
