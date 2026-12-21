from pathlib import Path
import signal
import subprocess
import unittest
from unittest.mock import Mock, patch

import session


class Controls(unittest.TestCase):
    def test_origin(self):
        self.assertEqual(session.target("https://example.org/g/demo"), "example.org")
        for url in ["file:///tmp/local", "https://a:pw@example.org/", "https://localhost/",
                    "https://example.org:443/", "https://example.org/../", "https://a.org/?secret",
                    "https://a.org/#session", "https://a.org/%2f/", "https://a.org/\n"]:
            with self.assertRaises(ValueError):
                session.target(url)

    def test_signal(self):
        with self.assertRaises(InterruptedError):
            session.stop(signal.SIGTERM, None)

    @patch("session.run", side_effect=subprocess.CalledProcessError(1, "clone"))
    @patch("session.signal.signal")
    def test_failed_clone_never_deletes_an_existing_vm(self, _, run):
        with self.assertRaises(subprocess.CalledProcessError):
            with session.machine("tart", "unique"):
                self.fail("no guest")
        self.assertEqual(run.call_count, 1)

    @patch.dict("os.environ", {"TART_HOME": "/unused"})
    @patch("session.signal.signal")
    @patch("session.time.sleep")
    @patch("session.threading.Thread")
    @patch("session.subprocess.Popen")
    @patch("session.run", return_value=b"")
    def test_interrupt_releases_only_owned_guest(self, run, popen, *_):
        proc = popen.return_value
        proc.poll.return_value = None
        with self.assertRaises(InterruptedError):
            with session.machine("tart", "unique"):
                raise InterruptedError
        argv = popen.call_args.args[0]
        self.assertIn("--no-clipboard", argv)
        self.assertTrue(any(x.startswith("--net-fd=") for x in argv))
        self.assertEqual(run.call_args_list[-2].args[1:3], ("stop", "unique"))
        self.assertEqual(run.call_args.args, ("tart", "delete", "unique"))
        proc.wait.assert_called_once()

    def test_non_vm_stops_before_staging(self):
        guest = Mock(return_value=b"Mac16,10")
        with self.assertRaises(ValueError):
            session.stage(guest, Path("/unused"))
        guest.assert_called_once()

    def test_bad_pipe_stops_before_staging(self):
        guest = Mock(side_effect=[b"VirtualMac2,1", b"damaged"])
        with self.assertRaises(ValueError):
            session.stage(guest, Path("/unused"))
        self.assertEqual(guest.call_count, 2)

    @patch("builtins.print")
    def test_only_fixed_observer_diagnostics(self, output):
        for raw in [b"BLOCKED L12345\n", b"BLOCKED private\n", b"BLOCKED L2\nprivate", b"BLOCKED L42\n"]:
            command = Mock(side_effect=subprocess.CalledProcessError(2, "test", output=raw))
            with self.assertRaises(subprocess.CalledProcessError):
                session.observe(command, "url", "heading")
        output.assert_called_once_with("BLOCKED L42", flush=True)

    def test_observer_status(self):
        for code, result in [(2, b"MISMATCH\n"), (1, b"bad"), (1, b"MISMATCH\nextra"), (1, b"MISMATCH\n")]:
            command = Mock(side_effect=subprocess.CalledProcessError(code, "test", output=result))
            expected = session.Mismatch if code == 1 and result == b"MISMATCH\n" else subprocess.CalledProcessError
            with self.assertRaises(expected):
                session.observe(command, "url", "heading")
        with self.assertRaises(ValueError):
            session.observe(Mock(return_value=b"VIEWED\nextra"), "url", "heading")

    @patch.dict("os.environ", {"TART_HOME": "/unused"})
    @patch("session.signal.signal")
    @patch("session.time.sleep")
    @patch("session.threading.Thread")
    @patch("session.subprocess.Popen")
    @patch("session.run", return_value=b"")
    def test_stuck_vm(self, run, popen, *_):
        proc = popen.return_value
        proc.poll.return_value = None
        proc.wait.side_effect = [subprocess.TimeoutExpired("tart", 15), 0]
        proc.kill.side_effect = ProcessLookupError
        with session.machine("tart", "unique"):
            pass
        proc.kill.assert_called_once()
        self.assertEqual(run.call_args.args, ("tart", "delete", "unique"))

    @patch("session.os.killpg")
    @patch("session.select.select", return_value=([1], [], []))
    @patch("session.subprocess.Popen")
    def test_proxy_refuses_missing_controls(self, popen, _, kill):
        proc = popen.return_value
        proc.stdout.readline.return_value = b"READY\n"
        with self.assertRaises(ValueError):
            with session.bridge("tart", Mock(return_value=b""), {"example.org"}):
                self.fail("missing controls")
        kill.assert_any_call(proc.pid, signal.SIGTERM)

    def test_shared_disk_stops_before_staging(self):
        guest = Mock(side_effect=[b"VirtualMac2,1", bytes(range(256))*64, b"virtiofs"])
        with self.assertRaises(ValueError):
            session.stage(guest, Path("/unused"))

    @patch("probe.socket.socket")
    @patch("probe.subprocess.run")
    def test_routes(self, run, factory):
        import errno
        import probe
        run.return_value = Mock(stdout=b"", stderr=b"not in table")
        sock = factory.return_value.__enter__.return_value
        sock.connect.side_effect = OSError(errno.ENETUNREACH, "no route")
        probe.isolation()
        self.assertEqual(sock.connect.call_count, 4)
        sock.connect.side_effect = None
        with self.assertRaises(ValueError):
            probe.isolation()
        run.return_value = Mock(stdout=b"route", stderr=b"")
        with self.assertRaises(ValueError):
            probe.isolation()

    @patch("probe.socket.create_connection")
    def test_negative_control(self, connect):
        import probe
        sock = connect.return_value.__enter__.return_value
        sock.recv.return_value = b"HTTP/1.1 403 Forbidden"
        probe.negative()
        self.assertEqual(sock.sendall.call_count, 3)
        sock.recv.return_value = b"HTTP/1.1 200 OK"
        with self.assertRaises(ValueError):
            probe.negative()

    @patch("session.run")
    @patch("sys.argv", ["session", "https://example.org/", "Example"])
    @patch.dict("os.environ", {"T": "/unused/tart", "TART_HOME": "relative"})
    def test_version_and_private_home(self, run):
        for output in [b"2.43.0", b"0.0.0"]:
            run.return_value = output
            with self.assertRaises(ValueError):
                session.main()
        self.assertEqual(run.call_count, 2)

    @patch("sys.argv", ["session", "https://example.org/", "Example", "--login-host", "extra.org"])
    def test_no_implicit_login_hosts(self):
        with self.assertRaises(ValueError):
            session.main()

    def test_staging(self):
        import tempfile
        import hashlib
        with tempfile.TemporaryDirectory() as root:
            tmp = Path(root)
            binary = tmp / "observe"
            binary.symlink_to(session.HERE / "bridge.py")
            initial = [b"VirtualMac2,1", bytes(range(256))*64, b""]
            with self.assertRaises(ValueError):
                session.stage(Mock(side_effect=initial), tmp)
            binary.unlink()
            binary.write_bytes(b"example")
            replies = initial + [b""] + [hashlib.sha256(p.read_bytes()).hexdigest().encode()
                                           for p in [session.HERE/"bridge.py", session.HERE/"probe.py", binary]]
            for results, error in [(initial + [b"", b"wrong"], ValueError),
                                   (replies + [subprocess.CalledProcessError(1, "codesign")], subprocess.CalledProcessError),
                                   (replies + [b"", b"SAFE\n", b"", b"Enabled: No"], ValueError)]:
                with self.assertRaises(error):
                    session.stage(Mock(side_effect=results), tmp)

    @patch("builtins.print")
    def test_alert_status(self, output):
        for reason in ["ALERT", "PREFLIGHT"]:
            command = Mock(side_effect=subprocess.CalledProcessError(2, "test", output=f"BLOCKED {reason}\n".encode()))
            with self.assertRaises(subprocess.CalledProcessError):
                session.observe(command, "url", "heading")
            output.assert_called_with("BLOCKED " + reason, flush=True)
