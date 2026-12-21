"""No real disks, sessions, power supplies or clock changes."""
import datetime as dt
import runpy
import signal
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

script = Path("files/usr/libexec/fedora-atomic-scrub")
policy = runpy.run_path(str(script))["run"].__globals__
DAY = 86400
NOW = dt.datetime(2026, 12, 21, 20).timestamp()


class Checks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.addCleanup(patch.stopall)
        patch.dict(policy, STATE=self.root).start()
        self.clock = patch("time.time", return_value=NOW).start()
        self.mount = patch.dict(policy, mounted=lambda fs, path: True)
        self.mount.start()
        self.power = patch.dict(policy, online=lambda: True)
        self.power.start()
        self.popen = patch("subprocess.Popen").start()
        self.child = self.popen.return_value.__enter__.return_value
        self.child.wait.return_value = 0

    def test_catchup_and_spacing(self):
        policy["run"]()
        self.popen.assert_called_once_with(["btrfs", "scrub", "start", "-B", "-r", "/var"])
        self.assertIsNone(policy["choose"](NOW + DAY - 1))
        self.clock.return_value += DAY
        self.child.wait.return_value = 2
        policy["run"]()
        self.popen.assert_called_with(["xfs_scrub", "-n", "-k", "-x", "/var/mnt/storage"])
        self.assertIsNone(policy["choose"](NOW + 2 * DAY))
        self.assertEqual(policy["choose"](NOW + 28 * DAY), "btrfs")

    def test_work_hours_and_battery(self):
        self.assertIsNone(policy["choose"](NOW - 9 * 3600))
        with patch.dict(policy, online=lambda: False):
            policy["run"]()
        self.popen.assert_not_called()
        self.assertFalse(list(self.root.iterdir()))

    def test_unplug(self):
        power = iter([True, False])
        self.child.wait.side_effect = [subprocess.TimeoutExpired("scan", 10), -2]
        with patch.dict(policy, online=lambda: next(power)):
            policy["run"]()
        self.child.send_signal.assert_called_once_with(signal.SIGINT)
        self.assertFalse((self.root / "btrfs.success").exists())
        self.assertIsNone(policy["choose"](NOW + 100))

    def test_missing_mount(self):
        with patch.dict(policy, mounted=lambda fs, path: False):
            policy["run"]()
        self.popen.assert_not_called()

    def test_failure_cannot_starve_other_volume(self):
        self.child.wait.return_value = 2
        with self.assertRaises(SystemExit):
            policy["run"]()
        self.assertFalse((self.root / "btrfs.success").exists())
        self.assertEqual(policy["choose"](NOW + DAY), "xfs")
        self.clock.return_value += DAY
        self.child.wait.return_value = 3
        with self.assertRaises(SystemExit):
            policy["run"]()
        self.assertFalse((self.root / "xfs.success").exists())

    def test_before_first_xfs_and_missed_month(self):
        jan = dt.datetime(2027, 1, 4, 20).timestamp()
        with patch.dict(policy, mounted=lambda fs, path: fs == "xfs"):
            self.assertIsNone(policy["choose"](jan))
            policy["record"]("xfs.success", dt.datetime(2026, 11, 16, 20).timestamp())
            self.assertEqual(policy["choose"](jan), "xfs")

    def test_units(self):
        units = Path("files/usr/lib/systemd/system")
        timer = (units / "fedora-atomic-scrub.timer").read_text()
        service = (units / "fedora-atomic-scrub.service").read_text()
        for line in ("Persistent=true", "WakeSystem=false", "OnCalendar=*-*-* *:15:00"):
            self.assertIn(line, timer.splitlines())
        for line in ("ConditionACPower=true", "IOSchedulingClass=idle",
                     "OnFailure=fedora-atomic-scrub-alert.service"):
            self.assertIn(line, service.splitlines())


if __name__ == "__main__":
    unittest.main()
