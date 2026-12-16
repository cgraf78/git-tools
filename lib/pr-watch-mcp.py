"""Expose the existing PR watcher through a local MCP stdio connection."""

from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import sys
import time
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import BinaryIO

WATCHER = Path(__file__).resolve().parents[1] / "bin" / "git-pr-watch"
LIVENESS_PYTHON = "_GIT_TOOLS_PR_WATCH_LIVENESS_PYTHON"
MAX_WAIT = 21600  # Match the watcher's default upper bound.
MAX_TARGETS = 20
MAX_PR_NUMBER = 2147483647  # GitHub GraphQL Int.
MAX_CALLS = 4
OUTPUT_LIMIT = 32768
TERM_GRACE = 2
PROTOCOLS = ("2025-06-18", "2025-11-25")
PR_STATUS = re.compile(
    rb"pr=([0-9]{1,10}) state=[a-z-]+ reason=[a-z0-9-]+ head=(?:[0-9a-f]{12}|-)(?= |$)"
)
STATUS_LIMIT = 256
TOOL = {
    "name": "watch_pull_requests",
    "description": (
        "Wait for the specified GitHub pull requests from the checkout you pushed from. "
        "Returns git pr-watch's current-head result and exit code when it finishes. "
        "For pending or failed checks, act on the reported result."
    ),
    "annotations": {"readOnlyHint": True, "openWorldHint": True},
    "inputSchema": {
        "type": "object",
        "properties": {
            "worktree": {"type": "string", "description": "Absolute checkout directory."},
            "pull_requests": {
                "type": "array",
                "items": {"type": "integer", "minimum": 1, "maximum": MAX_PR_NUMBER},
                "minItems": 1,
                "maxItems": MAX_TARGETS,
                "uniqueItems": True,
            },
            "timeout_seconds": {
                "type": "integer",
                "minimum": 1,
                "maximum": MAX_WAIT,
                "default": MAX_WAIT,
            },
        },
        "required": ["worktree", "pull_requests"],
        "additionalProperties": False,
    },
    "outputSchema": {
        "type": "object",
        "properties": {
            "exit_code": {"type": "integer"},
            "output": {"type": "string"},
            "output_truncated": {"type": "boolean"},
            "pr_statuses": {"type": "array", "items": {"type": "string"}},
            "elapsed_ms": {"type": "integer"},
            "observed_at": {"type": "string", "format": "date-time"},
        },
        "required": [
            "exit_code",
            "output",
            "output_truncated",
            "pr_statuses",
            "elapsed_ms",
            "observed_at",
        ],
    },
}


def arguments(params: dict) -> tuple[Path, list[int], int]:
    """Validate a typed invocation before starting any process."""
    if params.get("name") != TOOL["name"]:
        raise ValueError("Unknown tool. Use watch_pull_requests.")
    args = params.get("arguments")
    if not isinstance(args, dict) or args.keys() - TOOL["inputSchema"]["properties"].keys():
        raise ValueError("Expected worktree, pull_requests, and optional timeout_seconds.")
    worktree = args.get("worktree")
    if not isinstance(worktree, str) or not Path(worktree).is_absolute():
        raise ValueError("worktree must be an absolute directory.")
    worktree = Path(worktree).resolve(strict=True)
    if not worktree.is_dir():
        raise ValueError("worktree must be a directory.")
    targets = args.get("pull_requests")
    if (
        not isinstance(targets, list)
        or not 1 <= len(targets) <= MAX_TARGETS
        or any(type(n) is not int or not 1 <= n <= MAX_PR_NUMBER for n in targets)
        or len(set(targets)) != len(targets)
    ):
        raise ValueError(f"pull_requests must contain 1 to {MAX_TARGETS} distinct PR numbers.")
    timeout = args.get("timeout_seconds", MAX_WAIT)
    if type(timeout) is not int or not 1 <= timeout <= MAX_WAIT:
        raise ValueError(f"timeout_seconds must be between 1 and {MAX_WAIT}.")
    return worktree, targets, timeout


async def capture(
    reader: asyncio.StreamReader,
    targets: list[int],
) -> tuple[bytes, bool, list[str]]:
    """Keep the output tail and the stable terminal status line for each requested PR."""
    tail = bytearray()
    truncated = False
    statuses: dict[int, str] = {}
    pending = b""
    wanted = set(targets)
    while chunk := await reader.read(8192):
        # The CLI emits terminal per-PR records before its diagnostics. Those
        # records must survive even when the diagnostics fill the whole tail.
        *lines, pending = (pending + chunk).split(b"\n")
        pending = pending[:STATUS_LIMIT]
        for line in lines:
            if match := PR_STATUS.match(line):
                number = int(match[1])
                if number in wanted:
                    statuses[number] = line[:STATUS_LIMIT].decode(errors="replace")
        tail.extend(chunk)
        if len(tail) > OUTPUT_LIMIT:
            del tail[:-OUTPUT_LIMIT]
            truncated = True
    return bytes(tail), truncated, list(statuses.values())


def signal_group(process: asyncio.subprocess.Process, signum: int) -> None:
    """Signal only the group created for this watcher call."""
    if process.returncode is not None:
        return
    try:
        os.killpg(process.pid, signum)
    except ProcessLookupError:
        pass


async def stop(process: asyncio.subprocess.Process, finished: asyncio.Task) -> None:
    """Give the watcher a chance to publish its interrupted receipt, then reap it."""
    signal_group(process, signal.SIGTERM)
    done, _ = await asyncio.wait({finished}, timeout=TERM_GRACE)
    if not done:
        signal_group(process, signal.SIGKILL)
        done, _ = await asyncio.wait({finished}, timeout=TERM_GRACE)
        if not done:
            finished.cancel()
            raise RuntimeError("Stopped waiting for watcher cleanup after SIGKILL.")


@contextmanager
def pipe_files() -> Iterator[tuple[BinaryIO, BinaryIO]]:
    """Keep both ends invocation-owned until they are closed or passed to the watcher."""
    read_fd, write_fd = os.pipe()
    with os.fdopen(read_fd, "rb") as read_end, os.fdopen(write_fd, "wb") as write_end:
        yield read_end, write_end


async def watch(params: dict, cancelled: asyncio.Event) -> dict | None:
    """Run one ordinary watcher with no shell intermediary."""
    cwd, targets, timeout = arguments(params)
    if cancelled.is_set():
        return None
    started = time.monotonic()
    reader = asyncio.StreamReader()
    # Hold the liveness writer only in this process. An explicit pipe keeps
    # asyncio's process wait independent of descriptors retained by children.
    with pipe_files() as (parent_read, _parent_write), pipe_files() as (read_end, write_end):
        pipe, _ = await asyncio.get_running_loop().connect_read_pipe(
            lambda: asyncio.StreamReaderProtocol(reader),
            read_end,
        )
        try:
            process = await asyncio.create_subprocess_exec(
                WATCHER,
                "--wait",
                "--timeout",
                str(timeout),
                "--",
                *map(str, targets),
                cwd=cwd,
                stdin=parent_read,
                stdout=write_end,
                stderr=asyncio.subprocess.STDOUT,
                start_new_session=True,
                env={**os.environ, LIVENESS_PYTHON: sys.executable},
            )
            parent_read.close()
            write_end.close()
            output = asyncio.create_task(capture(reader, targets))
            finished = asyncio.create_task(process.wait())
            cancel = asyncio.create_task(cancelled.wait())
            try:
                # The watcher owns its deadline and may finish a final query
                # after it. MCP cancellation still stops this owned child.
                done, _ = await asyncio.wait(
                    {finished, cancel}, return_when=asyncio.FIRST_COMPLETED
                )
            finally:
                cancel.cancel()
            try:
                if finished not in done:
                    await stop(process, finished)
                if cancelled.is_set():
                    return None
                # A detached helper may retain the output descriptor after the
                # watcher exits. Give the buffered output a chance to drain.
                drained, _ = await asyncio.wait({output}, timeout=TERM_GRACE)
                if not drained:
                    pipe.close()
                tail, truncated, statuses = await output
            finally:
                if not output.done():
                    output.cancel()
        finally:
            pipe.close()
    code = process.returncode
    return {
        "exit_code": code if code >= 0 else 128 - code,
        "output": tail.decode(errors="replace"),
        "output_truncated": truncated,
        "pr_statuses": statuses,
        "elapsed_ms": round((time.monotonic() - started) * 1000),
        "observed_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),  # noqa: UP017
    }


class Server:
    """Handle one MCP connection and cancel its requests when it closes."""

    def __init__(self) -> None:
        self.calls: dict[str | int, tuple[asyncio.Task, asyncio.Event]] = {}
        self.closing = asyncio.Event()
        self.replies: asyncio.Queue[bytes] = asyncio.Queue(maxsize=2 * MAX_CALLS)

    def reply(self, ident: str | int | None, **fields: object) -> None:
        """Write one JSON-RPC reply without mixing watcher output into the stream."""
        if not self.closing.is_set():
            try:
                data = json.dumps({"jsonrpc": "2.0", "id": ident, **fields})
                self.replies.put_nowait(data.encode() + b"\n")
            except asyncio.QueueFull:
                self.closing.set()

    async def write(self, writer: asyncio.StreamWriter) -> None:
        """Send replies without blocking request cancellation on a slow reader."""
        try:
            while True:
                writer.write(await self.replies.get())
                await writer.drain()
        except OSError:
            self.closing.set()

    async def call(self, ident: str | int, params: dict, cancelled: asyncio.Event) -> None:
        """Publish a terminal tool result unless the client cancelled it."""
        try:
            data = await watch(params, cancelled)
            if data is None:
                return
            result = {
                "structuredContent": data,
                "content": [
                    {"type": "text", "text": json.dumps(data)},
                ],
            }
        except Exception as exc:
            result = tool_error(str(exc))
        finally:
            self.calls.pop(ident, None)
        if not cancelled.is_set():
            self.reply(ident, result=result)

    def dispatch(self, request: object) -> None:
        """Handle the small MCP surface required for local tool calls."""
        if not isinstance(request, dict) or request.get("jsonrpc") != "2.0":
            self.reply(None, error={"code": -32600, "message": "Invalid request"})
            return
        method, ident = request.get("method"), request.get("id")
        params = request.get("params", {})
        if not isinstance(params, dict):
            if type(ident) in (int, str):
                self.reply(ident, error={"code": -32602, "message": "Invalid params"})
            return
        if method == "notifications/cancelled":
            request_id = params.get("requestId")
            if type(request_id) in (int, str) and request_id in self.calls:
                self.calls[request_id][1].set()
            return
        if type(ident) not in (int, str):
            return
        if ident in self.calls:
            self.calls[ident][1].set()
            self.reply(ident, error={"code": -32600, "message": "Request ID already active"})
            return
        if method == "initialize":
            version = params.get("protocolVersion")
            self.reply(
                ident,
                result={
                    "protocolVersion": version if version in PROTOCOLS else PROTOCOLS[-1],
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "git-pr-watch", "version": "1"},
                },
            )
        elif method == "ping":
            self.reply(ident, result={})
        elif method == "tools/list":
            self.reply(ident, result={"tools": [TOOL]})
        elif method == "tools/call":
            if len(self.calls) >= MAX_CALLS:
                self.reply(ident, result=tool_error("Too many active watches on this connection."))
                return
            cancelled = asyncio.Event()
            self.calls[ident] = (
                asyncio.create_task(self.call(ident, params, cancelled)),
                cancelled,
            )
        else:
            self.reply(ident, error={"code": -32601, "message": "Method not found"})

    async def serve(self) -> None:
        """Read requests alongside running children until EOF or shutdown."""
        loop = asyncio.get_running_loop()
        for signum in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(signum, self.closing.set)
        reader = asyncio.StreamReader()
        pipe, _ = await loop.connect_read_pipe(
            lambda: asyncio.StreamReaderProtocol(reader), sys.stdin
        )
        transport, protocol = await loop.connect_write_pipe(
            asyncio.streams.FlowControlMixin, sys.stdout
        )
        writer = asyncio.StreamWriter(transport, protocol, None, loop)
        writing = asyncio.create_task(self.write(writer))
        closing = asyncio.create_task(self.closing.wait())
        try:
            while not self.closing.is_set():
                line = asyncio.create_task(reader.readline())
                done, _ = await asyncio.wait({line, closing}, return_when=asyncio.FIRST_COMPLETED)
                if closing in done:
                    line.cancel()
                    break
                try:
                    raw = line.result()
                except ValueError:
                    self.reply(None, error={"code": -32700, "message": "Request line too long"})
                    break
                if not raw:
                    break
                try:
                    self.dispatch(json.loads(raw))
                except (UnicodeError, json.JSONDecodeError):
                    self.reply(None, error={"code": -32700, "message": "Parse error"})
        finally:
            self.closing.set()
            closing.cancel()
            writing.cancel()
            pipe.close()
            calls = list(self.calls.values())
            for _, cancelled in calls:
                cancelled.set()
            # The writer may have already closed its transport after EPIPE.
            if not transport.is_closing():
                transport.abort()
            await asyncio.gather(*(task for task, _ in calls))


def tool_error(message: str) -> dict:
    """Keep transport errors distinct from valid nonzero watcher exit statuses."""
    return {"isError": True, "content": [{"type": "text", "text": message}]}


async def main() -> None:
    """Create loop-bound state inside the event loop (including on Python 3.9)."""
    await Server().serve()


if __name__ == "__main__":
    asyncio.run(main())
