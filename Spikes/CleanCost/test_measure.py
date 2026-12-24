#!/usr/bin/env python3
"""Smoke test for measure.py with a stub CLI and a sleeping stand-in for the app. Never touches Whole."""
import contextlib
import io
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
import measure  # noqa: E402

SECRET = "/Users/someone/Downloads/private-name.dmg"
STUB = f"""#!/bin/sh
echo "$@" >> "$0.log"
case "$*" in
  *--last*) echo '{{"ok":true,"data":{{"preset":"balanced","summary":null}}}}' ;;
  *) if [ -e "$0.hang" ]; then exec sleep 30; fi
     if [ "$(grep -vc -- --last "$0.log")" -gt "$(cat "$0.free")" ]; then
       echo '{{"ok":false,"error":{{"code":"clean-plans-busy","message":"{SECRET}"}}}}'; exit 1
     fi
     echo '{{"ok":true,"data":{{"items":[{{"path":"{SECRET}"}}]}}}}' ;;
esac
"""


class MeasureTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        self.cli = self.folder / "whole"
        self.cli.write_text(STUB)
        self.cli.chmod(0o755)
        self.free(4)
        self.app = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(self.app.wait)
        self.addCleanup(self.app.kill)
        for name in ("READ_PAUSE", "PLAN_PAUSE"):
            patch = mock.patch.object(measure, name, 0.05)
            patch.start()
            self.addCleanup(patch.stop)

    def free(self, count):
        pathlib.Path(f"{self.cli}.free").write_text(str(count))

    def log(self):
        path = pathlib.Path(f"{self.cli}.log")
        return path.read_text().splitlines() if path.exists() else []

    def run_main(self, *extra, check=lambda cli, pid: (cli, "stub")):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = measure.main(["--cli", str(self.cli), "--pid", str(self.app.pid), "--idle", "1", *extra], check)
        self.assertNotIn("private-name", out.getvalue() + err.getvalue())
        return status, out.getvalue(), err.getvalue()

    def test_full_run_prints_totals_only_and_writes_nothing(self):
        status, out, _ = self.run_main("--reads", "3", "--plans", "2")
        self.assertEqual(status, 0)
        self.assertIn("clean plan --last: 3 succeeded", out)
        self.assertIn("3 of 3 reads found no saved summary", out)
        self.assertIn("clean plan (fresh): 2 succeeded", out)
        self.assertIn("1 items", out)
        self.assertEqual(len(self.log()), 5)
        self.assertEqual({p.name for p in self.folder.iterdir()}, {"whole", "whole.log", "whole.free"})

    def test_plans_are_opt_in_and_bounded(self):
        self.run_main("--reads", "1")
        self.assertEqual(len(self.log()), 1)
        with self.assertRaises(SystemExit):
            self.run_main("--plans", "4")

    def test_busy_slots_stop_the_plans(self):
        self.free(1)
        status, out, _ = self.run_main("--reads", "0", "--plans", "3")
        self.assertEqual(status, 1)
        self.assertIn("1 succeeded, stopped by clean-plans-busy", out)
        self.assertEqual(len(self.log()), 2)

    def test_no_cli_call_once_the_app_is_gone(self):
        app = measure.App(self.app.pid)
        self.app.kill()
        self.app.wait()
        with self.assertRaises(measure.BenchmarkError):
            measure.calls(app, str(self.cli), ["--last"], 1, 0, 5)
        self.assertEqual(self.log(), [])

    def test_restarted_app_is_refused(self):
        app = measure.App(self.app.pid)
        app.start -= 1
        with self.assertRaises(measure.BenchmarkError):
            app.read()

    def test_deadline_stops_the_cli(self):
        pathlib.Path(f"{self.cli}.hang").touch()
        result = measure.call(str(self.cli), ["clean", "plan"], 0.5)
        self.assertEqual(result["error"], "deadline")
        self.assertLess(result["wall"], 5)

    def test_child_counters_survive_exit(self):
        result = measure.call("/usr/bin/awk", ["BEGIN { for (i = 0; i < 3000000; i++) n += i; print n }"], 20)
        self.assertGreater(result["cli"]["cpu"], 10e6)
        self.assertGreater(result["cli"]["instructions"], 10e6)
        self.assertEqual(result["error"], "unreadable-reply")

    def test_mismatched_cli_or_pid_is_refused(self):
        with self.assertRaisesRegex(measure.BenchmarkError, "inside an app"):
            measure.check_match(str(self.cli), self.app.pid)
        helper = self.folder / "Whole.app/Contents/Helpers/whole"
        helper.parent.mkdir(parents=True)
        os.link(self.cli, helper)
        with self.assertRaisesRegex(measure.BenchmarkError, "isn't the app"):
            measure.check_match(str(helper), self.app.pid)

    def match(self, parent="1", started=None, owner=None, bundle="dev.whole.app.debug"):
        """check_match on a stub bundle, with the process facts faked."""
        app = self.folder / "Whole.app/Contents"
        for path in (app / "Helpers/whole", app / "MacOS/Whole"):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("")
            path.chmod(0o755)
        (app / "Info.plist").write_bytes(measure.plistlib.dumps({"CFBundleIdentifier": bundle}))
        started = started or measure.time.time() + 5
        lstart = measure.time.strftime("%a %b %d %H:%M:%S %Y", measure.time.localtime(started))
        with mock.patch.object(measure, "executable", lambda pid: os.path.realpath(app / "MacOS/Whole")), \
                mock.patch.object(measure, "command", lambda *a: parent if "ppid=" in a else lstart), \
                mock.patch.object(measure, "socket_owner", lambda path: 77 if owner is None else owner):
            return measure.check_match(str(app / "Helpers/whole"), 77)

    def test_match_checks_parent_build_age_and_socket(self):
        self.assertTrue(self.match()[0].endswith("Whole.app/Contents/Helpers/whole"))
        with self.assertRaisesRegex(measure.BenchmarkError, "LaunchServices"):
            self.match(parent="500")
        with self.assertRaisesRegex(measure.BenchmarkError, "newer"):
            self.match(started=measure.time.time() - 3600)
        with self.assertRaisesRegex(measure.BenchmarkError, "another copy"):
            self.match(owner=78)

    def test_socket_path_matches_wholekit(self):
        """Same boundaries as IPCPathsTests: s only for the prototype, only when ipc.sock overflows and s fits."""
        for unit in ("a", "\u00e9", "\u20ac", "\U0001f600"):
            for size, name in ((8, "ipc.sock"), (50, "ipc.sock"), (51, "s"), (57, "s"), (58, "ipc.sock")):
                home = "/Users/" + unit * ((size - 7) // len(unit.encode()))
                home += "a" * (size - len(home.encode()))
                prototype = measure.socket_path("WholeAstraTools", home)
                self.assertEqual(prototype, f"{home}/Library/Application Support/WholeAstraTools/{name}")
                for directory in ("Whole", "WholeDev"):
                    self.assertTrue(measure.socket_path(directory, home).endswith(f"/{directory}/ipc.sock"))
        self.assertEqual(measure.socket_path("WholeDev", "/Users/x"),
                         "/Users/x/Library/Application Support/WholeDev/ipc.sock")

    def test_match_asks_the_prototype_socket(self):
        asked = []
        with mock.patch.object(measure, "socket_path", lambda directory: asked.append(directory) or "/x/s"):
            self.match(bundle="dev.whole.app.debug.astratools")
            self.match()
        self.assertEqual(asked, ["WholeAstraTools", "WholeDev"])

    def test_socket_owner_is_the_listener(self):
        path = str(self.folder / "s")
        with measure.socket.socket(measure.socket.AF_UNIX) as server:
            server.bind(path)
            server.listen()
            self.assertEqual(measure.socket_owner(path), os.getpid())


if __name__ == "__main__":
    unittest.main()
