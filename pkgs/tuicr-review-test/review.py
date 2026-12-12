#!/usr/bin/env python3
"""Headless tuicr round-trip: TUI session, orchestrator note, read back."""
import fcntl
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time

TUISR = os.environ["TUISR_BIN"]
work = os.path.join(os.environ["TMPDIR"], "tuicr-review")
repo = os.path.join(work, "repo")
for name in ("home", "state", "data", "cache", "config"):
    os.makedirs(os.path.join(work, name), exist_ok=True)
os.makedirs(repo, exist_ok=True)

env = dict(os.environ)
env.update(
    HOME=os.path.join(work, "home"),
    XDG_STATE_HOME=os.path.join(work, "state"),
    XDG_DATA_HOME=os.path.join(work, "data"),
    XDG_CACHE_HOME=os.path.join(work, "cache"),
    XDG_CONFIG_HOME=os.path.join(work, "config"),
    TERM="xterm-256color",
)


def check(condition, message):
    if not condition:
        print("FAIL: " + message, file=sys.stderr)
        sys.exit(1)
    print("ok: " + message)


def git(*args):
    subprocess.run(["git", "-C", repo, *args], check=True, env=env, stdout=subprocess.DEVNULL)


def run(*args):
    result = subprocess.run([TUISR, *args], env=env, capture_output=True, text=True)
    check(result.returncode == 0, "tuicr %s exits 0" % " ".join(args[:3]))
    if result.stderr:
        print(result.stderr, file=sys.stderr)
    return result.stdout


subprocess.run(["git", "init", "-q", repo], check=True, env=env)
git("config", "user.email", "test@example.com")
git("config", "user.name", "Test")
with open(os.path.join(repo, "file"), "w", encoding="utf-8") as fh:
    fh.write("one\n")
git("add", "file")
git("commit", "-qm", "one")
git("branch", "-M", "main")
git("checkout", "-q", "--detach")
with open(os.path.join(repo, "file"), "a", encoding="utf-8") as fh:
    fh.write("two\n")
git("commit", "-qam", "two")

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
proc = subprocess.Popen(
    [TUISR, "-r", "main..HEAD", "-w", "--no-update-check"],
    cwd=repo,
    stdin=slave,
    stdout=slave,
    stderr=slave,
    env=env,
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
while b"tuicr-session:" not in output and time.time() < deadline:
    pump(0.1)
check(b"tuicr-session:" in output, "the TUI prints the session slug")
text = output.decode("utf-8", "replace")
match = re.search(r"tuicr-session:\s*(\S+)", text)
check(match is not None, "the session slug is parseable")
slug = match.group(1)

# Add the orchestrator note while the TUI runs; a clean quit preserves the
# session, while an empty session would be discarded.
pump(0.5)
run(
    "review",
    "add",
    "--repo",
    repo,
    "--session",
    slug,
    "--type",
    "note",
    "--username",
    "orchestrator",
    "walkthrough summary",
)

# tuicr quits with Ctrl-C twice within two seconds, from any mode.
os.write(master, b"\x03\x03")
deadline = time.time() + 20
while proc.poll() is None and time.time() < deadline:
    pump(0.1)
if proc.poll() is None:
    os.killpg(proc.pid, signal.SIGKILL)
rc = proc.wait()
os.close(master)
check(rc == 0, "the TUI quits with a zero exit")

listed = json.loads(run("review", "list", "--repo", repo))
check(any(item.get("slug") == slug for item in listed), "review list includes the TUI session")

comments = json.loads(run("review", "comments", "--session", slug, "--repo", repo))
check(
    any(
        item.get("author") == "orchestrator" and item.get("content") == "walkthrough summary"
        for item in comments
    ),
    "review comments returns the orchestrator note",
)

print("tuicr review test passed")
