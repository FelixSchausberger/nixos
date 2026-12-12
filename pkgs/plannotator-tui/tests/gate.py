#!/usr/bin/env python3
"""Headless PTY test for the plannotator plan gate contract."""
import fcntl
import json
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time

binary = os.environ["PLANNOTATOR_BIN"]
tmp = os.environ.get("TMPDIR", "/tmp")
work = os.path.join(tmp, "plannotator-gate")
os.makedirs(work, exist_ok=True)
plan = os.path.join(work, "plan.md")
with open(plan, "w", encoding="utf-8") as fh:
    fh.write("# Plan\n\n- one\n- two\n")


def check(condition, message):
    if not condition:
        print("FAIL: " + message, file=sys.stderr)
        sys.exit(1)
    print("ok: " + message)


def child_env():
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    for key in (
        "HOME",
        "XDG_CONFIG_HOME",
        "XDG_STATE_HOME",
        "XDG_DATA_HOME",
        "XDG_CACHE_HOME",
        "XDG_RUNTIME_DIR",
    ):
        directory = os.path.join(work, key.lower())
        os.makedirs(directory, exist_ok=True)
        env[key] = directory
    return env


def run(keys, extra=()):
    result = os.path.join(work, "result-%d.json" % time.monotonic_ns())
    args = [binary, plan, "--gate", "--json", "--require-approval", "--result-file", result, *extra]
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    proc = subprocess.Popen(
        args,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        env=child_env(),
        preexec_fn=os.setsid,
    )
    os.close(slave)
    output = bytearray()

    def pump(seconds):
        end = time.time() + seconds
        while time.time() < end:
            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    return
                if not chunk:
                    return
                output.extend(chunk)

    deadline = time.time() + 20
    while b"Approve" not in output and time.time() < deadline:
        pump(0.1)
    for key, delay in keys:
        pump(delay)
        os.write(master, key)
    deadline = time.time() + 20
    while proc.poll() is None and time.time() < deadline:
        pump(0.1)
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGINT)
        pump(0.5)
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGKILL)
    rc = proc.wait()
    os.close(master)
    return rc, result


rc, result = run([(b"A", 1.0)])
check(rc == 0, "approve exits 0")
decision = json.load(open(result, encoding="utf-8")).get("decision")
check(decision == "approved", "approve writes decision=approved")

rc, result = run([(b"q", 1.0)])
check(rc == 1, "dismiss exits 1")
decision = json.load(open(result, encoding="utf-8")).get("decision")
check(decision == "dismissed", "dismiss writes decision=dismissed")

bad = subprocess.run(
    [binary, plan, "--gate", "--json", "--require-approval", "--result-file", os.path.join(work, "bad.json"), "--bogus"],
    env=child_env(),
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
)
check(bad.returncode == 2, "a bad flag exits 2")

print("plannotator gate test passed")
