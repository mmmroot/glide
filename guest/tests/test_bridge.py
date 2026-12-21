import io
import os
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import bridge

GOOD = b"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\n\r\n"


class Checks(unittest.TestCase):
    def test_http(self):
        self.assertEqual(bridge.parse(GOOD), "example.org")
        for invalid in [GOOD + b"x", GOOD.replace(b"443", b"0443"), GOOD.replace(b"443", b"80"),
                        GOOD.replace(b"Host", b"Other"), GOOD.replace(b"CONNECT", b"POST"),
                        GOOD.replace(b"1.1", b"1.0"), GOOD.replace(b"org", b"net", 1),
                        GOOD.replace(b"Host", b"Host: example.org:443\r\nHost"),
                        GOOD.replace(b"Host", b"Content-Length: 1\r\nHost"),
                        GOOD.replace(b"Host", b"Transfer-Encoding: chunked\r\nHost"),
                        GOOD.replace(b"Host", b"X: " + b"a" * 8200 + b"\r\nHost")]:
            with self.assertRaises(ValueError):
                bridge.parse(invalid)
        for name in [b"", b".foo.org", b"a..org", b"example.org.", b"127.0.0.1", b"[::1]",
                     b"a@b.org", b"a%2eb.org", b"x:1", b"EXAMPLE.org", b"-a.org", b"x_.org"]:
            with self.assertRaises(ValueError):
                bridge.parse(GOOD.replace(b"example.org", name))

    @patch("socket.getaddrinfo")
    def test_denied_before_dns(self, lookup):
        with self.assertRaises(ValueError):
            bridge.resolve("other.org", {"example.org"})
        lookup.assert_not_called()

    @patch("socket.getaddrinfo")
    def test_mixed_dns(self, lookup):
        good = (2, 1, 6, "", ("8.8.8.8", 443))
        lookup.return_value = [good]
        self.assertEqual(bridge.resolve("example.org", {"example.org"}), "8.8.8.8")
        lookup.assert_called_once_with("example.org.", 443, socket.AF_INET, socket.SOCK_STREAM)
        for ip in ["0.0.0.0", "127.1.2.3", "192.0.0.9", "10.1.1.1", "169.254.169.254",
                   "172.18.0.1", "192.168.1.1", "100.64.0.1", "198.18.1.1", "224.0.0.1", "240.0.0.1"]:
            lookup.return_value = [good, (2, 1, 6, "", (ip, 443))]
            with self.assertRaises(ValueError):
                bridge.resolve("example.org", {"example.org"})

    def test_bad_frames(self):
        for frame in [b"HELLO\n", b"GO1 a.org", b"GO1 a.org\r\n", b"GO1 " + b"x" * 260]:
            with self.assertRaises(ValueError):
                bridge.broker(subprocess.CompletedProcess([], 0, stdout=io.BytesIO(frame)), {"a.org"})

    def test_private_pipes(self):
        # Exercise SCM_RIGHTS, CONNECT, concurrent workers and binary replies on loopback.
        with tempfile.TemporaryDirectory() as root, socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
            probe.close()
            def start(code):
                proc = subprocess.Popen([sys.executable, "-IB", "-c",
                    "import sys; sys.path.insert(0,sys.argv[1]); import bridge; " + code,
                    os.path.dirname(bridge.__file__)], cwd=root, stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE, bufsize=0)
                self.addCleanup(bridge.stop, proc)
                return proc

            server = start("bridge.PORT=%d; bridge.listener()" % port)
            self.assertEqual(server.stdout.readline(), b"READY\n")
            for ack in (b"", b"X"):
                with socket.socket(socket.AF_UNIX) as stalled:
                    stalled.connect(os.path.join(root, bridge.SOCKET))
                    with socket.create_connection(("127.0.0.1", port), timeout=4) as rejected:
                        stalled.settimeout(4)
                        marker, fds, _, _ = socket.recv_fds(stalled, 1, 1)
                        for fd in fds:
                            os.close(fd)
                        self.assertEqual(marker, b"G")
                        if ack:
                            stalled.sendall(ack)
                        stalled.shutdown(socket.SHUT_WR)
                        self.assertEqual(rejected.recv(1), b"")
            for header in [b"", b"x" * 8193]:
                worker = start("bridge.guest()")
                with socket.create_connection(("127.0.0.1", port), timeout=4) as bad:
                    bad.sendall(header)
                    bad.shutdown(socket.SHUT_WR)
                    if header:
                        self.assertIn(b"403", bad.recv(100))
                    self.assertEqual(worker.wait(5), 0)
            workers = []
            for i in range(3):
                worker = start("bridge.guest()")
                client = socket.create_connection(("127.0.0.1", port), timeout=4)
                self.addCleanup(client.close)
                client.sendall(GOOD)
                line = worker.stdout.readline()
                self.assertEqual(line, b"GO1 example.org\n", (i, worker.poll(), server.poll()))
                workers.append((worker, client))
            worker, client = workers.pop()
            worker.stdin.write(b"NO\n")
            self.assertIn(b"403", client.recv(100))
            for i, (worker, client) in enumerate(workers):
                worker.stdin.write(b"OK\n")
                self.assertIn(b"200", client.recv(100))
                data = bytes(range(256)) + bytes([i])
                client.sendall(data)
                self.assertEqual(worker.stdout.read(len(data)), data)
                worker.stdin.write(data)
                self.assertEqual(client.recv(512), data)
                worker.stdin.close()
                self.assertEqual(client.recv(1), b"")
                client.close()
                self.assertEqual(worker.wait(5), 0)

class HostTransport(unittest.TestCase):
    def test_real_pipe_roundtrip(self):
        # Mirror the guest's binary handshake with two unbuffered OS pipes.
        import threading
        from types import SimpleNamespace
        req, output = os.pipe()
        reply, incoming = os.pipe()
        left, right = socket.socketpair()
        right.settimeout(4)
        with left, right:
            with os.fdopen(req, "rb", 0) as reader, os.fdopen(incoming, "wb", 0) as writer, \
                    os.fdopen(output, "wb", 0) as send, os.fdopen(reply, "rb", 0) as receive:
                process = SimpleNamespace(stdout=reader, stdin=writer)
                with patch("bridge.resolve", return_value="8.8.8.8"), patch("socket.socket") as factory:
                    remote = factory.return_value.__enter__.return_value
                    remote.fileno.return_value = left.fileno()
                    remote.shutdown.side_effect = left.shutdown
                    thread = threading.Thread(target=bridge.broker, args=(process, {"example.org"}), daemon=True)
                    thread.start()
                    send.write(b"GO1 example.org\n")
                    self.assertEqual(receive.readline(), b"OK\n")
                    remote.connect.assert_called_once_with(("8.8.8.8", 443))
                    payload = bytes(range(256)) * 16
                    send.write(payload)
                    send.close()
                    self.assertEqual(right.recv(len(payload)), payload)
                    self.assertEqual(right.recv(1), b"")
                    right.sendall(payload)
                    right.shutdown(socket.SHUT_WR)
                    self.assertEqual(receive.read(), payload)
                    thread.join(4)
                    self.assertFalse(thread.is_alive())

    def test_server_first(self):
        with patch("os.read", side_effect=[b"O", b"K\n", b"server-first"]) as read:
            self.assertTrue(bridge.reply())
            self.assertEqual([item.args[1] for item in read.call_args_list], [3, 2])
            self.assertEqual(os.read(0, 12), b"server-first")

    def test_per_client_abort(self):
        for failure in [BrokenPipeError, ConnectionResetError, TimeoutError]:
            with patch("bridge.serve", side_effect=failure):
                bridge.guest()

    def test_no(self):
        from types import SimpleNamespace
        for error in [ValueError, OSError]:
            with patch("bridge.resolve", side_effect=error):
                process = SimpleNamespace(stdout=io.BytesIO(b"GO1 example.org\n"), stdin=io.BytesIO())
                bridge.broker(process, {"example.org"})
                self.assertEqual(process.stdin.getvalue(), b"NO\n")

    def test_idle_returns_without_background_readers(self):
        left, right = socket.socketpair()
        reader, sender = os.pipe()
        receiver, writer = os.pipe()
        with left, right, os.fdopen(reader, "rb") as source, os.fdopen(writer, "wb") as dest:
            try:
                bridge.tunnel(left, source, dest, idle=0.01)
                os.write(sender, b"x")
                self.assertEqual(os.read(reader, 1), b"x")
            finally:
                os.close(receiver)
                os.close(sender)

    def test_forbidden_headers(self):
        for header in [b"Upgrade", b"Authorization", b"Proxy-Authorization", b"Cookie", b"Tab\t"]:
            with self.assertRaises(ValueError):
                bridge.parse(GOOD.replace(b"Host", header + b": value\r\nHost"))

    def test_no_and_short_reply(self):
        for fragments in [[b"N", b"O\n"], [b"O", b""]]:
            with patch("os.read", side_effect=fragments):
                self.assertFalse(bridge.reply())

    def test_shutdown_not_connected(self):
        import errno
        from unittest.mock import Mock
        conn = Mock()
        conn.fileno.return_value = 10
        conn.shutdown.side_effect = OSError(errno.ENOTCONN, "reset")
        reader, writer = Mock(), Mock()
        reader.fileno.return_value, writer.fileno.return_value = 11, 12
        with patch("os.set_blocking"), patch("select.select", return_value=([11], [], [])), \
                patch("os.read", return_value=b""):
            bridge.tunnel(conn, reader, writer)
        conn.shutdown.assert_called_once_with(socket.SHUT_WR)

    def test_check_guest_exit_even_on_broken_pipe(self):
        from unittest.mock import Mock
        child = Mock()
        child.wait.return_value = 1
        with patch("bridge.broker", side_effect=BrokenPipeError), self.assertRaises(ValueError):
            bridge.handle(child, {"example.org"})
        child.stdin.close.assert_called_once()
        child.wait.assert_called_once()
        child.wait.side_effect = subprocess.TimeoutExpired("test", 6)
        with patch("bridge.broker"):
            bridge.handle(child, {"example.org"})

    def test_interrupted_ready(self):
        self.assertFalse(bridge.ready(None, lambda: True))
        rd, wr = os.pipe()
        with os.fdopen(rd, "rb") as stream, os.fdopen(wr, "wb", 0) as source:
            source.write(b"READY\n")
            self.assertTrue(bridge.ready(stream, lambda: False))

    @patch("os.close")
    @patch("socket.socket")
    def test_ack_failure_closes_fd(self, factory, close):
        import array
        pool = factory.return_value.__enter__.return_value
        pool.recvmsg.return_value = (b"G", [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                                               array.array("i", [555]).tobytes())], 0, None)
        pool.sendall.side_effect = BrokenPipeError
        with self.assertRaises(BrokenPipeError):
            bridge.serve()
        close.assert_called_once_with(555)

    @patch("select.select", return_value=([1], [], []))
    @patch("os.read")
    def test_ready_contract(self, read, _):
        from unittest.mock import Mock
        stream = Mock()
        read.side_effect = [b"RE", b"ADY\n", b"broken", b""]
        self.assertTrue(bridge.ready(stream, lambda: False))
        self.assertFalse(bridge.ready(stream, lambda: False))
        with self.assertRaises(ValueError):
            bridge.ready(stream, lambda: False)
        with patch("time.monotonic", side_effect=[0, 13]):
            self.assertFalse(bridge.ready(stream, lambda: False))
