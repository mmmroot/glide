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
