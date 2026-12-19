#!/usr/bin/env python3
"""Run a command on a pseudo-terminal (stdin, stdout and stderr all the pty) and drive it.

  ptyrun.py [--step wait:REGEX | send:TEXT | sleep:S]... [--timeout S] -- cmd args...

TEXT takes \\r, \\n, \\x03 escapes. Prints the raw output (repr) and "[pty] exit=N elapsed=S".
"""
import argparse, os, pty, re, select, signal, subprocess, sys, time

ap = argparse.ArgumentParser()
ap.add_argument("--step", action="append", default=[])
ap.add_argument("--timeout", type=float, default=90)
ap.add_argument("cmd", nargs=argparse.REMAINDER)
a = ap.parse_args()
cmd = a.cmd[1:] if a.cmd and a.cmd[0] == "--" else a.cmd

m, s = pty.openpty()


def setup():
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.setsid()
    import fcntl, termios
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


t0 = time.monotonic()
p = subprocess.Popen(cmd, stdin=s, stdout=s, stderr=s, preexec_fn=setup, close_fds=True)
os.close(s)
out = b""
steps = list(a.step)


def pump(t):
    global out
    r, _, _ = select.select([m], [], [], t)
    if r:
        try:
            d = os.read(m, 4096)
        except OSError:
            d = b""
        out += d
        return bool(d)
    return True


while steps and p.poll() is None and time.monotonic() - t0 < a.timeout:
    st = steps.pop(0)
    kind, _, arg = st.partition(":")
    if kind == "wait":
        rx = re.compile(arg.encode())
        while not rx.search(out) and p.poll() is None and time.monotonic() - t0 < a.timeout:
            pump(0.1)
        print(f"[pty] {st!r} at {time.monotonic() - t0:.2f}s found={bool(rx.search(out))}", file=sys.stderr)
    elif kind == "send":
        os.write(m, arg.encode().decode("unicode_escape").encode("latin-1"))
        print(f"[pty] sent {arg!r} at {time.monotonic() - t0:.2f}s", file=sys.stderr)
    elif kind == "sleep":
        end = time.monotonic() + float(arg)
        while time.monotonic() < end:
            pump(0.1)
while p.poll() is None and time.monotonic() - t0 < a.timeout:
    pump(0.1)
if p.poll() is None:
    p.kill()
    print("[pty] TIMEOUT, killed", file=sys.stderr)
end = time.monotonic() + 1
while time.monotonic() < end and pump(0.05):
    pass
rc = p.wait()
print("[pty] output: " + repr(out.decode("utf-8", "replace")))
print(f"[pty] exit={128 - rc if rc < 0 else rc} elapsed={time.monotonic() - t0:.2f}s")
sys.exit(0)
