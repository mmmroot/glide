"""One HTTPS tunnel per guest-agent pipe. No shell, request logs or TLS termination."""
import array
import contextlib
import ipaddress
import os
import re
import signal
import select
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


def tunnel(conn, reader, writer, idle=90):
    # One owner for both directions. Never return while a background reader
    # could still use a closed (and potentially recycled) file descriptor.
    net, source, dest = conn.fileno(), reader.fileno(), writer.fileno()
    for fd in (net, source, dest):
        os.set_blocking(fd, False)
    pending = {source: b"", net: b""}
    outputs = {source: net, net: dest}
    deadline = time.monotonic() + 280
    while pending:
        timeout = min(idle, deadline - time.monotonic())
        if timeout <= 0:
            return
        reads = [fd for fd, data in pending.items() if not data]
        writes = [outputs[fd] for fd, data in pending.items() if data]
        ready, writable, _ = select.select(reads, writes, [], timeout)
        if not ready and not writable:
            return
        for fd in list(pending):
            try:
                if fd in ready:
                    pending[fd] = os.read(fd, CHUNK)
                    if not pending[fd]:
                        del pending[fd]
                        if fd == source:
                            conn.shutdown(socket.SHUT_WR)
                        else:
                            writer.close()
                elif outputs[fd] in writable:
                    sent = os.write(outputs[fd], pending[fd])
                    require(sent > 0)
                    pending[fd] = pending[fd][sent:]
            except BlockingIOError:
                continue
            except OSError:
                # A peer reset or Darwin ENOTCONN affects only this stream.
                return


def reply():
    # Do not read ahead into the first TLS record.
    data = b""
    while len(data) < 3:
        part = os.read(0, 3 - len(data))
        if not part:
            return False
        data += part
    return data == b"OK\n"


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
                    # Darwin can tear down an in-flight TCP socket if the last
                    # sender fd closes before the receiver installs its copy.
                    worker.settimeout(3)
                    try:
                        worker.sendmsg([b"G"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                                                 array.array("i", [client.fileno()]))])
                        if worker.recv(1) != b"A":
                            continue
                    except (TimeoutError, ConnectionError):
                        continue


def guest():
    def expired(*_):
        raise TimeoutError
    signal.signal(signal.SIGALRM, expired)
    try:
        serve()
    except (ConnectionError, TimeoutError):
        pass
    finally:
        signal.alarm(0)


def serve():
    with socket.socket(socket.AF_UNIX) as pool:
        pool.connect(SOCKET)
        marker, control, flags, _ = pool.recvmsg(1, socket.CMSG_SPACE(4))
        require(marker == b"G" and not flags and len(control) == 1)
        level, kind, data = control[0]
        require((level, kind) == (socket.SOL_SOCKET, socket.SCM_RIGHTS) and len(data) == 4)
        fd = array.array("i", data)[0]
        try:
            pool.sendall(b"A")
        except OSError:
            os.close(fd)
            raise
    with socket.socket(fileno=fd) as client:
        signal.alarm(5)
        header = b""
        while b"\r\n\r\n" not in header:
            block = client.recv(8193 - len(header))
            if not block:
                return
            header += block
            if len(header) > 8192:
                client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
                return
        try:
            name = parse(header)
        except ValueError:
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        os.write(1, b"GO1 " + name.encode("ascii") + b"\n")
        signal.alarm(12)
        if not reply():
            client.sendall(b"HTTP/1.1 403 Forbidden\r\n\r\n")
            return
        client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        signal.alarm(285)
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
        with contextlib.suppress(ProcessLookupError):
            process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    process.stdin.close()
    process.stdout.close()


def handle(child, allowed):
    try:
        broker(child, allowed)
    except (ConnectionError, TimeoutError):
        pass
    finally:
        child.stdin.close()
    try:
        require(child.wait(timeout=6) == 0)
    except subprocess.TimeoutExpired:
        # The client may still be idle. The owner stops this worker in finally.
        return


def ready(stream, stopping):
    data = b""
    deadline = time.monotonic() + 12
    while not stopping() and time.monotonic() < deadline:
        if select.select([stream], [], [], 0.25)[0]:
            block = os.read(stream.fileno(), 6 - len(data))
            require(block)
            data += block
            if len(data) == 6:
                return data == b"READY\n" and not stopping()
    return False


def host(tart, allowed):
    require(allowed and all(domain(name) for name in allowed))
    done = threading.Event()
    stopping = False

    def request_stop(*_):
        nonlocal stopping
        stopping = True

    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, request_stop)
    server = execute(tart, "listen")
    active = set()
    lock = threading.Lock()

    def loop():
        for _ in range(48):
            with lock:
                if stopping or done.is_set():
                    return
                child = execute(tart, "worker")
                active.add(child)
            try:
                handle(child, allowed)
            except Exception:
                done.set()
            finally:
                with lock:
                    active.remove(child)
                stop(child)

    try:
        require(ready(server.stdout, lambda: stopping))
        workers = [threading.Thread(target=loop, daemon=True) for _ in range(WORKERS)]
        for thread in workers:
            thread.start()
        print("READY", flush=True)
        end = time.monotonic() + 300
        while not stopping and not done.wait(1) and time.monotonic() < end:
            require(server.poll() is None and any(t.is_alive() for t in workers))
    finally:
        with lock:
            done.set()
        stop(server)
        with lock:
            for process in active:
                with contextlib.suppress(ProcessLookupError):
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
