"""One HTTPS tunnel per guest-agent pipe. No shell, request logs or TLS termination."""
import array
import contextlib
import ipaddress
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time

PORT = 18881
WORKERS = 8
SOCKET = "workers.sock"
CHUNK = 16384


def require(condition):
    if not condition:
        raise ValueError("invalid")


def domain(value):
    require(1 < len(value) <= 253 and "." in value)
    require(value.split(".")[-1].isalpha() and value.isascii())
    for part in value.split("."):
        require(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part))
    return value


def parse(header):
    require(len(header) <= 8192 and header.endswith(b"\r\n\r\n"))
    request, *fields = header[:-4].decode("ascii").split("\r\n")
    match = re.fullmatch(r"CONNECT ([a-z0-9.-]+):443 HTTP/1\.1", request)
    require(match)
    name = domain(match[1])
    hosts = []
    for field in fields:
        key, sep, value = field.partition(":")
        require(sep and re.fullmatch("[A-Za-z0-9-]+", key) and value.isprintable())
        require(key.lower() not in ("transfer-encoding", "content-length", "upgrade",
                                    "authorization", "proxy-authorization", "cookie"))
        if key.lower() == "host":
            hosts.append(value.strip(" "))
    require(hosts == [name + ":443"])
    return name


def resolve(name, allowed):
    require(domain(name) in allowed)
    addresses = socket.getaddrinfo(name + ".", 443, socket.AF_INET, socket.SOCK_STREAM)
    require(addresses)
    for entry in addresses:
        ip = ipaddress.IPv4Address(entry[4][0])
        require(ip.is_global and not ip.is_multicast and not ip.is_reserved
                and not ip.is_loopback and not ip.is_link_local
                and ip not in ipaddress.ip_network("192.0.0.0/24"))
    return addresses[0][4][0]


def pump(source, destination):
    while True:
        data = os.read(source, CHUNK)
        if not data:
            return
        view = memoryview(data)
        while view:
            written = os.write(destination, view)
            require(written > 0)
            view = view[written:]


def tunnel(conn, reader, writer):
    # Each worker has exactly one socket and one pipe pair. Closing the write
    # direction propagates EOF without discarding the outstanding response.
    conn.setblocking(True)

    def downstream():
        try:
            pump(reader.fileno(), conn.fileno())
            conn.shutdown(socket.SHUT_WR)
        except OSError:
            with contextlib.suppress(OSError):
                conn.shutdown(socket.SHUT_RDWR)

    thread = threading.Thread(target=downstream, daemon=True)
    thread.start()
    try:
        pump(conn.fileno(), writer.fileno())
    finally:
        writer.close()
        thread.join(3)
        if thread.is_alive():
            with contextlib.suppress(OSError):
                conn.shutdown(socket.SHUT_RDWR)


def listener():
    # Pass descriptors only within a private directory on the disposable guest.
    require(os.stat(".").st_mode & 0o077 == 0)
    with socket.socket(socket.AF_UNIX) as pool, socket.socket() as server:
        pool.bind(SOCKET)
        pool.listen(WORKERS)
        server.bind(("127.0.0.1", PORT))
        server.listen(16)
        print("READY", flush=True)
        while True:
            with server.accept()[0] as client:
                with pool.accept()[0] as worker:
                    worker.sendmsg([b"G"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                                             array.array("i", [client.fileno()]))])


def guest():
    with socket.socket(socket.AF_UNIX) as pool:
        pool.connect(SOCKET)
        marker, control, flags, _ = pool.recvmsg(1, socket.CMSG_SPACE(4))
        require(marker == b"G" and not flags and len(control) == 1)
        level, kind, data = control[0]
        require((level, kind) == (socket.SOL_SOCKET, socket.SCM_RIGHTS) and len(data) == 4)
        fd = array.array("i", data)[0]
    with socket.socket(fileno=fd) as client:
        signal.alarm(5)
        header = b""
        while b"\r\n\r\n" not in header:
            block = client.recv(8193 - len(header))
            require(block)
            header += block
        try:
            name = parse(header)
        except ValueError:
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        os.write(1, b"GO1 " + name.encode("ascii") + b"\n")
        signal.alarm(12)
        if sys.stdin.buffer.readline(4) != b"OK\n":
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        signal.alarm(90)
        tunnel(client, sys.stdin.buffer, sys.stdout.buffer)


def broker(process, allowed):
    frame = process.stdout.readline(260)
    if not frame:
        return
    match = re.fullmatch(rb"GO1 ([a-z0-9.-]{1,253})\n", frame)
    require(match)
    with socket.socket() as remote:
        try:
            address = resolve(match[1].decode("ascii"), allowed)
            remote.settimeout(6)
            remote.connect((address, 443))
        except (ValueError, OSError):
            process.stdin.write(b"NO\n")
            return
        process.stdin.write(b"OK\n")
        tunnel(remote, process.stdout, process.stdin)


def execute(tart, role):
    return subprocess.Popen([tart, "exec", "-i", os.environ["GLIDE_VM"], "/usr/bin/python3",
                             "-IB", "trial/bridge.py", role], stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    process.stdin.close()
    process.stdout.close()


def host(tart, allowed):
    require(allowed and all(domain(name) for name in allowed))
    done = threading.Event()
    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: done.set())
    server = execute(tart, "listen")
    active = set()
    lock = threading.Lock()

    def loop():
        for _ in range(48):
            if done.is_set():
                return
            child = execute(tart, "worker")
            with lock:
                active.add(child)
            try:
                broker(child, allowed)
                if child.wait(timeout=6) != 0:
                    done.set()
            except Exception:
                done.set()
            finally:
                with lock:
                    active.remove(child)
                stop(child)

    try:
        require(server.stdout.readline(8) == b"READY\n")
        workers = [threading.Thread(target=loop, daemon=True) for _ in range(WORKERS)]
        for thread in workers:
            thread.start()
        print("READY", flush=True)
        end = time.monotonic() + 300
        while not done.wait(1) and time.monotonic() < end:
            require(server.poll() is None and any(t.is_alive() for t in workers))
    finally:
        done.set()
        stop(server)
        with lock:
            for process in active:
                process.terminate()
        for thread in locals().get("workers", []):
            if thread.is_alive():
                thread.join(1)


if __name__ == "__main__":
    try:
        role = sys.argv[1]
        if role == "host":
            host(sys.argv[2], set(sys.argv[3:]))
        else:
            require(os.uname().machine == "arm64" and subprocess.check_output(
                ["/usr/sbin/sysctl", "-n", "hw.model"]).startswith(b"VirtualMac"))
            os.chdir(os.path.dirname(os.path.abspath(__file__)))
            signal.alarm(310)
            if role == "listen":
                listener()
            elif role == "worker":
                guest()
            else:
                sys.exit(1)
    except Exception:
        sys.exit(1)
