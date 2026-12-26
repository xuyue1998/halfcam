import json
import unittest
from unittest.mock import patch

from mark_ii_data import verify_report, verify_result, verify_target


class ExternalRunnerTests(unittest.TestCase):
    def test_completed_xctest_is_authoritative(self):
        name = "testContactOdd"
        valid = dict(test="-[MarkIITests testContactOdd]", passed=True, executions=1, skipped=0, failures=0)
        verify_report(name, valid)
        for key, value in (("test", "wrong"), ("passed", False), ("executions", 0),
                           ("executions", 2), ("skipped", 1), ("failures", 1)):
            with self.subTest(key=key), self.assertRaises(AssertionError):
                verify_report(name, {**valid, key: value})

    def test_requires_exactly_one_named_success(self):
        name = "testContactOdd"
        valid = dict(methodName=name, passed=True, crashed=False)
        line = json.dumps(valid)
        verify_result(name, line)
        for result in ("", line+"\n"+line, json.dumps(dict(valid, passed=False)),
                       json.dumps(dict(valid, crashed=True)), json.dumps(dict(valid, methodName="other"))):
            with self.subTest(result=result), self.assertRaises(AssertionError):
                verify_result(name, result)

    @patch.dict("os.environ", DATA_QA_TOKEN="unused", DATA_MARK_SET="/Volumes/DATA/StudioBuild/Simulators")
    @patch("mark_ii_data.subprocess.check_output")
    @patch("mark_ii_data.Path.read_text")
    def test_rejects_wrong_token_or_data_path(self, read, run):
        read.return_value = "other"
        with self.assertRaises(RuntimeError):
            verify_target("temporary")
        run.assert_not_called()
        read.return_value = "temporary"
        device = dict(udid="temporary", state="Booted", dataPath="/tmp/temporary/data")
        run.return_value = json.dumps({"devices": {"runtime": [device]}})
        with self.assertRaises(RuntimeError):
            verify_target("temporary")

    @patch.dict("os.environ", DATA_QA_TOKEN="unused", DATA_MARK_SET="/Volumes/DATA/StudioBuild/Simulators")
    @patch("mark_ii_data.time.sleep")
    @patch("mark_ii_data.subprocess.run")
    @patch("mark_ii_data.subprocess.check_output")
    @patch("mark_ii_data.Path.read_text")
    def test_timeout_rechecks_device_ownership_after_queue_recovers(self, read, inventory, queue, sleep):
        import subprocess
        read.side_effect = ["temporary", "different"]
        inventory.side_effect = subprocess.CalledProcessError(1, "list", stderr="模拟器清单查询超时".encode())
        queue.return_value = subprocess.CompletedProcess("queue", 0)
        with self.assertRaisesRegex(RuntimeError, "Wrong DATA device"):
            verify_target("temporary")
        sleep.assert_called_once_with(60)
        inventory.assert_called_once()
