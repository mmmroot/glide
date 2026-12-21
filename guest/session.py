"""Visible disposable Tart session. Never runs the observer on the host."""
import argparse
import contextlib
import hashlib
import os
from pathlib import Path
import re
import secrets
import select
import signal
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import threading

from bridge import domain, require

HERE = Path(__file__).resolve().parent
IMAGE = "ghcr.io/cirruslabs/macos-tahoe-base@sha256:f747a1980f560701c3f91ea5559371df4d12d2ff78a4b0bf34ba2d48135bb51a"


def target(url):
    match = re.fullmatch(r"https://([a-z0-9.-]+)/([A-Za-z0-9_-]+/)*[A-Za-z0-9_-]*", url)
    require(match and len(url) <= 1024)
    return domain(match[1])


def run(*args, data=b"", timeout=30):
    return subprocess.run(args, input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          timeout=timeout, check=True).stdout


def stop(*_):
    raise InterruptedError


@contextlib.contextmanager
def machine(tart, name):
    # Names are randomly generated here, never a caller-supplied VM or shared boot.
    process = None
    cloned = False
    try:
        print("PROVISION", flush=True)
        run(tart, "clone", IMAGE, name, timeout=3600)
        cloned = True
        run(tart, "set", name, "--cpu", "4", "--memory", "8192", "--display", "1440x1000")
        sink, nic = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        with sink, nic:
            process = subprocess.Popen([tart, "run", name, "--no-clipboard", "--no-usb-accessories",
                                        "--no-audio", "--net-fd=" + str(nic.fileno())],
                                       pass_fds=[nic.fileno()], stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
            nic.close()
            # Drain guest Ethernet. This socket never writes or forwards a packet.
            def discard():
                sink.settimeout(2)
                while process.poll() is None:
                    try:
                        sink.recv(65536)
                    except socket.timeout:
                        continue
                    except OSError:
                        return
            threading.Thread(target=discard, daemon=True).start()
            for delay in [3, 6, 9, 12, 15, 20, 25, 30, 35, 40]:
                time.sleep(delay)
                require(process.poll() is None)
                try:
                    if run(tart, "exec", name, "/usr/bin/true", timeout=8) == b"":
                        break
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                    pass
            else:
                raise TimeoutError
            yield
    finally:
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(sig, signal.SIG_IGN)
        try:
            if process is not None and process.poll() is None:
                with contextlib.suppress(subprocess.SubprocessError):
                    run(tart, "stop", name, "--timeout", "5", timeout=15)
                if process.poll() is None:
                    with contextlib.suppress(ProcessLookupError):
                        process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    with contextlib.suppress(ProcessLookupError):
                        process.kill()
                    process.wait(timeout=10)
        finally:
            if cloned:
                run(tart, "delete", name)
                require(not (Path(os.environ["TART_HOME"]) / "vms" / name).exists())
                print("REMOVED", flush=True)


class Mismatch(Exception):
    pass


def observe(guest, url, heading):
    try:
        result = guest("trial/observe", url, heading, timeout=35)
    except subprocess.CalledProcessError as error:
        if error.returncode == 1 and error.stdout == b"MISMATCH\n":
            raise Mismatch from None
        if error.returncode == 2 and re.fullmatch(rb"BLOCKED (?:L[0-9]{1,4}|PREFLIGHT|ALERT)\n", error.stdout or b""):
            print(error.stdout.decode("ascii").strip(), flush=True)
        raise
    require(result == b"VIEWED\n")


def stage(guest, tmp):
    print("ISOLATION", flush=True)
    require(guest("/usr/sbin/sysctl", "-n", "hw.model").startswith(b"VirtualMac"))
    require(guest("/bin/cat", data=bytes(range(256)) * 64) == bytes(range(256)) * 64)
    require(b"virtiofs" not in guest("/sbin/mount"))
    payload = [HERE / "bridge.py", HERE / "probe.py", tmp / "observe"]
    archive = tmp / "payload.tar"
    with tarfile.open(archive, "w", format=tarfile.USTAR_FORMAT) as tar:
        for path in payload:
            require(path.is_file() and not path.is_symlink())
            tar.add(path, arcname=path.name)
    guest("/bin/sh", "-c", "umask 077; mkdir trial && cd trial && tar xf -",
          data=archive.read_bytes())
    for path in payload:
        digest = hashlib.sha256(path.read_bytes()).hexdigest().encode()
        require(guest("/usr/bin/shasum", "-a", "256", "trial/" + path.name).split()[0] == digest)
    guest("/usr/bin/codesign", "--verify", "--strict", "trial/observe")
    require(guest("/usr/bin/python3", "-B", "trial/probe.py") == b"SAFE\n")
    print("GUEST_PROXY", flush=True)
    config = ("/usr/bin/sudo", "-n", "/usr/sbin/networksetup")
    guest(*config, "-setsecurewebproxy", "Ethernet", "127.0.0.1", "18881")
    settings = guest(*config, "-getsecurewebproxy", "Ethernet")
    require(all(token in settings.splitlines() for token in
                [b"Enabled: Yes", b"Server: 127.0.0.1", b"Port: 18881"]))
    guest("/usr/bin/defaults", "write", "com.apple.Safari", "AlwaysShowTabBar", "-bool", "true")


@contextlib.contextmanager
def bridge(tart, guest, allowed):
    proc = subprocess.Popen([sys.executable, "-B", str(HERE / "bridge.py"), "host", tart, *allowed],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            start_new_session=True)
    try:
        require(select.select([proc.stdout], [], [], 15)[0] and proc.stdout.readline() == b"READY\n")
        require(guest("/usr/bin/python3", "-B", "trial/probe.py", "proxy") == b"SAFE\n")
        yield
        require(proc.poll() is None)
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(proc.pid, signal.SIGTERM)
        try:
            proc.wait(timeout=12)
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait(timeout=5)
            proc.stdout.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("url")
    parser.add_argument("heading")
    parser.add_argument("--login", action="store_true")
    parser.add_argument("--login-host", action="append", default=[])
    args = parser.parse_args()
    origin = target(args.url)
    require(args.heading.isprintable() and 0 < len(args.heading.encode()) <= 160)
    require(args.login or not args.login_host)
    login_hosts = {domain(value) for value in args.login_host}
    tart = os.path.abspath(os.environ["T"])
    require(run(tart, "--version").strip() == b"2.43.0")
    home = Path(os.environ["TART_HOME"])
    require(home.is_absolute() and home.resolve() == home and home.stat().st_uid == os.getuid()
            and not home.stat().st_mode & 0o077)
    os.environ["TART_NO_AUTO_PRUNE"] = "1"
    name = "glide-" + secrets.token_hex(12)
    os.environ["GLIDE_VM"] = name

    def guest(*cmd, **kwargs):
        return run(tart, "exec", "-i", name, *cmd, **kwargs)

    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, stop)
    with tempfile.TemporaryDirectory() as work:
        tmp = Path(work)
        run("swiftc", "-swift-version", "5", "-target", "arm64-apple-macosx14.0",
            "-module-cache-path", tmp / "cache", HERE / "Policy.swift", HERE / "Observe.swift",
            "-o", tmp / "observe", timeout=180)
        with machine(tart, name):
            stage(guest, tmp)
            if args.login:
                with bridge(tart, guest, login_hosts | {origin}):
                    guest("/usr/bin/open", "-a", "Safari", args.url)
                    print("PRIVATE SIGN-IN: return to requested page, then type READY here", flush=True)
                    require(select.select([sys.stdin], [], [], 240)[0] and sys.stdin.readline() == "READY\n")
                # A fresh broker must prove exclusive ownership before observing.
                guest("/bin/rm", "-f", "trial/workers.sock")
            print("CHECK_BRIDGE", flush=True)
            with bridge(tart, guest, {origin}):
                if not args.login:
                    guest("/usr/bin/open", "-a", "Safari", args.url)
                print("OBSERVING", flush=True)
                time.sleep(8)
                require(guest("/usr/bin/python3", "-B", "trial/probe.py") == b"SAFE\n")
                observe(guest, args.url, args.heading)
    print("VIEWED")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        if isinstance(error, Mismatch):
            print("MISMATCH")
            sys.exit(1)
        print("BLOCKED")
        sys.exit(2)
