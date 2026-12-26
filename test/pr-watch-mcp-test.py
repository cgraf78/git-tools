#!/usr/bin/env python3
"""Exercise the watch transport with a local watcher fixture."""

from __future__ import annotations

import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = """#!/usr/bin/env python3
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

assert sys.argv[1:5] == ["--wait", "--timeout", "60", "--"], sys.argv
number = int(sys.argv[5])
if number in (10, 11, 12):
    marker = Path(f"started-{number}")
    signal.signal(signal.SIGTERM, signal.SIG_IGN if number == 12 else lambda *_: sys.exit(143))
    marker.write_text(str(os.getpid()))
    while 1:
        time.sleep(1)
if number == 20:
    print("pr=20 state=action reason=failed head=123456789abc extra=future")
    print("old output " * 10000)
if number == 21:
    subprocess.Popen(
        [sys.executable, "-c",
         "import time; from pathlib import Path; time.sleep(5); Path('released-pipe').touch()"],
        start_new_session=True,
    )
if number == 99:
    print("pr=99 state=done reason=green head=abcdef012345")
print("cwd:", Path.cwd())
print("targets:", ",".join(sys.argv[5:]))
print("result: terminal-marker")
sys.exit(number if number in (1, 2, 3, 8) else 0)
"""


def process_is_live(pid: int) -> bool:
    """A container may leave a terminated orphan as a zombie until PID 1 reaps it."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    if Path("/proc/self/stat").exists():
        try:
            stat = Path(f"/proc/{pid}/stat").read_text()
        except FileNotFoundError:
            return False
        return stat.rsplit(") ", 1)[1][0] not in "XZ"
    result = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True)
    state = result.stdout.strip()
    return not state.startswith(("X", "Z")) if state else result.returncode != 1


class Client:
    """Read newline JSON without hiding buffered lines from the deadline."""

    def __init__(self, argv: list[Path | str], cwd: Path, env: dict | None = None) -> None:
        self.process = subprocess.Popen(
            argv,
            cwd=cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            env={**os.environ, "GIT_CEILING_DIRECTORIES": str(cwd.parent.resolve()), **(env or {})},
            start_new_session=True,
        )
        self.buffer = bytearray()

    def send(self, method: str, identifier: int | None = None, **params: object) -> None:
        """Send a request or notification."""
        data = {"jsonrpc": "2.0", "method": method, "params": params}
        if identifier is not None:
            data["id"] = identifier
        self.process.stdin.write(json.dumps(data).encode() + b"\n")
        self.process.stdin.flush()

    def read(self) -> dict:
        """Read one reply or fail under a bounded deadline."""
        fd = self.process.stdout.fileno()
        end = time.monotonic() + 5
        while b"\n" not in self.buffer:
            left = max(0, end - time.monotonic())
            if not select.select([fd], [], [], left)[0]:
                raise AssertionError("server did not reply")
            chunk = os.read(fd, 8192)
            if not chunk:
                raise AssertionError(f"server closed stdout, status {self.process.poll()}")
            self.buffer.extend(chunk)
        line, _, self.buffer = self.buffer.partition(b"\n")
        return json.loads(line)

    def close(self) -> None:
        """Disconnect the client and reap its server."""
        if self.process.stdin.closed:
            return
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            raise
        finally:
            self.process.stdout.close()


class WatchTransportTest(unittest.TestCase):
    """Exercise representative MCP messages and the subprocess boundary."""

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.worktree = base / "work tree"
        self.worktree.mkdir()
        bins = base / "bin"
        bins.mkdir()
        library = base / "lib"
        library.mkdir()
        watcher = bins / "git-pr-watch"
        watcher.write_text(FIXTURE)
        watcher.chmod(0o700)
        transport = library / "pr-watch-mcp.py"
        shutil.copyfile(ROOT / "lib/pr-watch-mcp.py", transport)
        self.client = Client([sys.executable, transport], self.worktree)
        self.addCleanup(self.client.close)
        self.client.send("initialize", 0, protocolVersion="2025-11-25")
        self.assertEqual(self.client.read()["result"]["protocolVersion"], "2025-11-25")
        self.client.send("notifications/initialized")

    def call(self, identifier: int, *targets: int) -> None:
        """Start one request with explicit targets."""
        self.client.send(
            "tools/call",
            identifier,
            name="watch_pull_requests",
            arguments={
                "worktree": str(self.worktree),
                "pull_requests": targets,
                "timeout_seconds": 60,
            },
        )

    def pid(self, number: int) -> int:
        """Wait for the child to declare it is running."""
        marker = self.worktree / f"started-{number}"
        end = time.monotonic() + 5
        while time.monotonic() < end:
            if marker.exists() and (value := marker.read_text()):
                return int(value)
            time.sleep(0.01)
        self.fail("watcher did not start")

    def test_list_and_terminal_results(self) -> None:
        self.client.send("tools/list", 1)
        [tool] = self.client.read()["result"]["tools"]
        self.assertEqual(tool["name"], "watch_pull_requests")
        self.assertIn("exit_code", tool["outputSchema"]["properties"])
        for number in (99, 1, 2, 3, 8):
            with self.subTest(number=number):
                self.call(2, number, 42)
                reply = self.client.read()
                self.assertEqual(reply["id"], 2)
                data = reply["result"]["structuredContent"]
                self.assertEqual(data["exit_code"], 0 if number == 99 else number)
                self.assertTrue(data["observed_at"].endswith("Z"))
                self.assertGreaterEqual(data["elapsed_ms"], 0)
                self.assertIn(f"targets: {number},42", data["output"])
                self.assertIn(str(self.worktree.resolve()), data["output"])
                self.assertIn("terminal-marker", data["output"])
                if number == 99:
                    self.assertEqual(
                        data["pr_statuses"], ["pr=99 state=done reason=green head=abcdef012345"]
                    )

    def test_output_tail_and_invalid_targets(self) -> None:
        self.call(1, 20)
        data = self.client.read()["result"]["structuredContent"]
        self.assertTrue(data["output_truncated"])
        self.assertLessEqual(len(data["output"]), 32768)
        self.assertTrue(data["output"].endswith("result: terminal-marker\n"))
        self.assertEqual(
            data["pr_statuses"],
            ["pr=20 state=action reason=failed head=123456789abc extra=future"],
        )
        self.call(2, -1)
        self.assertTrue(self.client.read()["result"]["isError"])
        self.call(3, 1, 1)
        self.assertTrue(self.client.read()["result"]["isError"])

    def test_cancel_while_another_call_completes(self) -> None:
        self.call(1, 10)
        pid = self.pid(10)
        self.client.send("ping", 2)
        self.assertEqual(self.client.read()["id"], 2)
        self.call(3, 99)
        self.assertEqual(self.client.read()["id"], 3)
        self.client.send("notifications/cancelled", requestId=1)
        end = time.monotonic() + 5
        while time.monotonic() < end:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.01)
        else:
            self.fail("cancelled child was not reaped")
        self.client.send("ping", 4)
        self.assertEqual(self.client.read()["id"], 4)

    def test_killed_watcher_is_not_a_success(self) -> None:
        """Exit code 0 means landable, and a killed watcher judged nothing."""
        self.call(1, 11)
        # The group, because `python3` can be a launcher that keeps the
        # interpreter as a child.
        os.killpg(os.getpgid(self.pid(11)), signal.SIGKILL)
        data = self.client.read()["result"]["structuredContent"]
        self.assertEqual(data["exit_code"], 128 + signal.SIGKILL)

    def test_malformed_line_keeps_the_connection_and_its_watches(self) -> None:
        self.call(1, 11)
        pid = self.pid(11)
        self.client.process.stdin.write(b"{broken\n")
        self.client.process.stdin.flush()
        self.assertIn("error", self.client.read())
        self.client.send("ping", 2)
        self.assertEqual(self.client.read()["id"], 2)
        self.assertTrue(process_is_live(pid), "the running watch ended")

    def test_disconnect_reaps_child(self) -> None:
        self.call(1, 11)
        pid = self.pid(11)
        self.client.close()
        self.assertEqual(self.client.process.returncode, 0)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_broken_reply_pipe_reaps_child(self) -> None:
        self.call(1, 11)
        pid = self.pid(11)
        self.client.process.stdout.close()
        self.client.send("ping", 2)
        self.assertEqual(self.client.process.wait(timeout=5), 0)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_watcher_result_does_not_wait_for_detached_helper(self) -> None:
        self.call(1, 21)
        released = self.worktree / "released-pipe"
        try:
            data = self.client.read()["result"]["structuredContent"]
            self.assertEqual(data["exit_code"], 0)
            self.assertIn("terminal-marker", data["output"])
            self.assertFalse(released.exists())
        finally:
            end = time.monotonic() + 6
            while not released.exists() and time.monotonic() < end:
                time.sleep(0.02)
            self.assertTrue(released.exists(), "detached fixture did not finish")

    def test_signal_disconnect_escalates_for_unresponsive_child(self) -> None:
        self.call(1, 12)
        pid = self.pid(12)
        self.client.process.terminate()
        self.assertEqual(self.client.process.wait(timeout=6), 0)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_linked_cli_launches_transport_and_preserves_human_help(self) -> None:
        launch = self.worktree / "git-pr-watch"
        launch.symlink_to(ROOT / "bin/git-pr-watch")
        result = subprocess.run([launch, "--help"], capture_output=True, check=True, text=True)
        self.assertIn("--wait", result.stdout)
        client = Client([launch, "--mcp"], self.worktree)
        self.addCleanup(client.close)
        client.send("initialize", 0, protocolVersion="2025-06-18")
        self.assertEqual(client.read()["result"]["protocolVersion"], "2025-06-18")
        client.send(
            "tools/call",
            1,
            name="watch_pull_requests",
            arguments={"worktree": str(self.worktree), "pull_requests": [1]},
        )
        data = client.read()["result"]["structuredContent"]
        self.assertEqual(data["exit_code"], 2)
        self.assertIn("result: 2 reason=environment", data["output"])

    def test_server_sigkill_interrupts_real_watcher_and_active_query(self) -> None:
        """A killed server cannot reap its child, but must not leave it polling."""
        bins = self.worktree.parent / "fixture-bin"
        bins.mkdir()
        fixture = bins / "gh"
        fixture.write_text(
            f"#!{sys.executable}\n"
            + """
import os
import signal
import subprocess
import sys
from pathlib import Path

if sys.argv[1:3] == ["repo", "view"]:
    print("example/repo\thttps://github.test/example/repo")
elif sys.argv[1:3] == ["auth", "status"]:
    pass
elif sys.argv[1:3] == ["api", "graphql"]:
    child = subprocess.Popen(["sleep", "60"])
    def stop(*_):
        child.terminate()
        child.wait()
        sys.exit(143)
    signal.signal(signal.SIGTERM, stop)
    marker = Path("active-query")
    pending = marker.with_suffix(".tmp")
    pending.write_text(f"{os.getpid()} {child.pid}")
    pending.replace(marker)
    child.wait()
else:
    sys.exit(2)
"""
        )
        fixture.chmod(0o700)
        home = self.worktree.parent / "fixture-home"
        home.mkdir()
        env = {
            "HOME": str(home),
            "PATH": f"{bins}{os.pathsep}{os.environ['PATH']}",
            "XDG_STATE_HOME": str(home / "state"),
            "XDG_CACHE_HOME": str(home / "cache"),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_PR_WATCH_STATE": "1",
        }
        git = ["git", "-C", str(self.worktree)]
        subprocess.run([*git, "init", "-q"], env={**os.environ, **env}, check=True)
        subprocess.run(
            [*git, "remote", "add", "origin", "https://github.test/example/repo"],
            env={**os.environ, **env},
            check=True,
        )
        client = Client([ROOT / "bin/git-pr-watch", "--mcp"], self.worktree, env)
        self.addCleanup(client.close)
        client.send("initialize", 0, protocolVersion="2025-11-25")
        self.assertEqual(client.read()["id"], 0)
        client.send(
            "tools/call",
            1,
            name="watch_pull_requests",
            arguments={"worktree": str(self.worktree), "pull_requests": [12]},
        )
        marker = self.worktree / "active-query"
        end = time.monotonic() + 7
        while not marker.exists() and time.monotonic() < end:
            time.sleep(0.02)
        if not marker.exists():
            self.fail(f"GitHub fixture did not start its query: {client.read()}")
        gh, grandchild = map(int, marker.read_text().split())
        state = home / "state/git-tools/pr-watch"
        [registration] = (state / "watchers").glob("example_repo_12.*")
        watcher = int(registration.suffix[1:])
        receipt = state / "exited/example_repo_12"
        # `python3` can be a launcher that keeps the interpreter as a child. The
        # client's group holds both, and the watcher has a session of its own.
        os.killpg(client.process.pid, signal.SIGKILL)
        client.process.wait(timeout=5)
        try:
            end = time.monotonic() + 5
            while (registration.exists() or not receipt.exists()) and time.monotonic() < end:
                time.sleep(0.02)
            self.assertFalse(registration.exists(), "watcher survived its server")
            self.assertEqual(receipt.read_text().split()[0], "143")
            end = time.monotonic() + 5
            while any(process_is_live(pid) for pid in (watcher, gh, grandchild)):
                self.assertLess(time.monotonic(), end, "watcher or query process is still running")
                time.sleep(0.02)
        finally:
            # Git Tools owns and reaps its query group, including on a failed test.
            for pid in (watcher, gh, grandchild):
                if not process_is_live(pid):
                    continue
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass


if __name__ == "__main__":
    unittest.main()
