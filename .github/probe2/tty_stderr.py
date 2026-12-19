#!/usr/bin/env python3
"""Run a command with a real terminal on stderr only (stdin and stdout stay pipes).

gxy decides "a person is here, wait up to 60 s for a keyring unlock prompt" from stderr being a
TTY (src/auth/deps.ts, src/config.ts), while `--with-token` needs stdin to be a pipe. A shell
cannot give it that combination without a pty, so this does.

  tty_stderr.py [--signal-after SECS] [--signal tty|INT|TERM|HUP] [--timeout SECS]
                [--forward-ctrl-c] -- cmd args...

stdin of this helper is forwarded to the command, its stdout is passed through, and what it writes
to the terminal (its stderr) is copied to this helper's stderr. `--signal tty` types Ctrl-C on the
terminal, which signals the whole foreground process group exactly as a person's Ctrl-C does;
INT/TERM/HUP signal the command's own pid only, as `kill` or `timeout` would.
--timeout kills the command after SECS (default 150) so nothing here can wait forever.
--forward-ctrl-c turns a Ctrl-C that a person presses on the terminal this helper runs in into a
Ctrl-C typed on the command's own terminal (the helper itself does not exit on it).
Prints "[tty-stderr] exit=N elapsed=S.SSs" at the end and exits with the command's status
(128+n when it died of signal n).
"""

import argparse
import fcntl
import os
import pty
import select
import signal
import subprocess
import sys
import termios
import time

ap = argparse.ArgumentParser()
ap.add_argument("--signal-after", type=float)
ap.add_argument("--signal", default="tty")
ap.add_argument("--timeout", type=float, default=150)
ap.add_argument("--forward-ctrl-c", action="store_true")
ap.add_argument("cmd", nargs=argparse.REMAINDER)
a = ap.parse_args()
cmd = a.cmd[1:] if a.cmd and a.cmd[0] == "--" else a.cmd

master, slave = pty.openpty()
attrs = termios.tcgetattr(slave)
attrs[1] &= ~termios.ONLCR  # no CR LF translation: keep the transcript plain
termios.tcsetattr(slave, termios.TCSANOW, attrs)


def child_setup():
    for sig in (signal.SIGINT, signal.SIGQUIT):  # not ignored because whatever started us ignored it (see pty_prompt.py)
        signal.signal(sig, signal.SIG_DFL)
    os.setsid()
    fcntl.ioctl(2, termios.TIOCSCTTY, 0)  # fd 2 is the slave: make it the controlling terminal


if a.forward_ctrl_c:

    def _fwd(signum, frame):
        try:
            os.write(master, b"\x03")
        except OSError:
            pass

    signal.signal(signal.SIGINT, _fwd)

t0 = time.monotonic()
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=slave, preexec_fn=child_setup, close_fds=True)
os.close(slave)
stdin_data = sys.stdin.buffer.read() if not sys.stdin.isatty() else b""
try:
    p.stdin.write(stdin_data)
    p.stdin.close()
except BrokenPipeError:
    pass

sent = False
out = b""
tty_open = True
stdout_open = True
exited_at = None
while tty_open or stdout_open:
    if exited_at is None and p.poll() is None and time.monotonic() - t0 > a.timeout:
        print(f"[tty-stderr] timeout after {a.timeout:.0f}s: killing the command", file=sys.stderr, flush=True)
        p.kill()
    if exited_at is None and p.poll() is not None:
        exited_at = time.monotonic() - t0
        print(f"[tty-stderr] command exited at {exited_at:.2f}s", file=sys.stderr, flush=True)
    if exited_at is not None and time.monotonic() - t0 - exited_at > 3:
        # Something else still holds the terminal or the stdout pipe open. Say what, and stop waiting.
        held = subprocess.run(["ps", "-s", str(p.pid), "-o", "pid,ppid,args"], capture_output=True, text=True).stdout
        print(f"[tty-stderr] 3 s after exit the terminal/pipe is still held open by:\n{held}", file=sys.stderr, flush=True)
        break
    if a.signal_after is not None and not sent and time.monotonic() - t0 >= a.signal_after:
        sent = True
        if a.signal == "tty":
            os.write(master, b"\x03")
        else:
            os.kill(p.pid, getattr(signal, "SIG" + a.signal))
        print(f"[tty-stderr] sent {a.signal} at {time.monotonic() - t0:.2f}s", file=sys.stderr, flush=True)
    fds = ([master] if tty_open else []) + ([p.stdout] if stdout_open else [])
    r, _, _ = select.select(fds, [], [], 0.2)
    for f in r:
        if f is master:
            try:
                d = os.read(master, 4096)
            except OSError:
                d = b""
            if d:
                sys.stderr.buffer.write(d)
                sys.stderr.buffer.flush()
            else:
                tty_open = False
        else:
            d = os.read(p.stdout.fileno(), 4096)
            if d:
                sys.stdout.buffer.write(d)
                sys.stdout.buffer.flush()
            else:
                stdout_open = False
rc = p.wait()
code = 128 - rc if rc < 0 else rc
print(f"[tty-stderr] exit={code} elapsed={time.monotonic() - t0:.2f}s", file=sys.stderr, flush=True)
sys.exit(code)
