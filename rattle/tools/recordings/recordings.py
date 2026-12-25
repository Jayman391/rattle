# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""Turn `strace -xx` recordings of a Linux binary into an AnTT module."""

import argparse
import hashlib
import os
import re
import sys
from collections import Counter, namedtuple

# Only the errors that the kept calls have returned; add a name when a recording needs it.
LINUX_ERRNO = {"EINTR": 4, "EIO": 5, "EBADF": 9, "EAGAIN": 11, "EFAULT": 14, "EISDIR": 21,
               "EINVAL": 22, "EFBIG": 27, "ENOSPC": 28, "EPIPE": 32, "ECONNRESET": 104,
               "ENOENT": 2, "EACCES": 13, "EEXIST": 17, "ENOTDIR": 20}
# x86-64 Linux open flags (octal in the headers); the access mode is the low two bits.
OPEN_FLAGS = {"O_RDONLY": 0, "O_WRONLY": 1, "O_RDWR": 2, "O_CREAT": 0o100, "O_EXCL": 0o200,
              "O_NOCTTY": 0o400, "O_TRUNC": 0o1000, "O_APPEND": 0o2000, "O_NONBLOCK": 0o4000,
              "O_DIRECTORY": 0o200000, "O_NOFOLLOW": 0o400000, "O_NOATIME": 0o1000000,
              "O_CLOEXEC": 0o2000000}
AT_FDCWD = -100


class Refusal(Exception):
    pass


# read, write: fd, size, data (the bytes moved). openat: fd is the directory (AT_FDCWD), size the
# flags, data the path and its zero byte, mode the mode. close: fd only.
Call = namedtuple("Call", "name fd size data result mode", defaults=(0,))
Run = namedtuple("Run", "calls status dropped")

NAME = re.compile(r"(\w+)\(")
HEAD = re.compile(r"(\w+)\((\d+), ")
CALL = re.compile(r'(\w+)\((\d+), "((?:\\x[0-9a-f]{2})*)"(\.\.\.)?, (\d+)\)\s*= (-?\d+)(?: (\w+) \(.*\))?')
OPENAT = re.compile(r'openat\(AT_FDCWD, "((?:\\x[0-9a-f]{2})*)"(\.\.\.)?, ([\w|]+)(?:, (0[0-7]*))?\)\s*= (-?\d+)(?: (\w+) \(.*\))?')
CLOSE = re.compile(r"close\((\d+)\)\s*= (-?\d+)(?: (\w+) \(.*\))?")
FAILED_READ = re.compile(r"read\(\d+, 0x[0-9a-f]+, \d+\)\s*= -\d+ .*")
EXIT = re.compile(r"\+\+\+ exited with (\d+) \+\+\+")
EXIT_GROUP = re.compile(r"exit_group\((\d+)\)\s*= \?")
EXIT_CALL = re.compile(r"exit\((\d+)\)\s*= \?")
KILLED = re.compile(r"\+\+\+ killed by SIG\w+(?: \(core dumped\))? \+\+\+")
PID = re.compile(r"(?:(\d+) +|\[pid +(\d+)\] +)")
CLONE = re.compile(r"(?:clone3?\(|<\.\.\. clone3? resumed>)")
FORK = re.compile(r"(?:clone3?|v?fork)\(")
# `tracer calls` prints the arguments as numbers: clone's first is its flags, clone3's a pointer.
TRACER_CLONE = re.compile(r"clone\(0x([0-9a-f]+), ")
TRACER_CLONE3 = re.compile(r"clone3\(0x")
CLONE_THREAD = 0x10000
MADE = re.compile(r"= (\d+)$")
SPLIT = re.compile(r"(?:(\w+)\(.*<unfinished \.\.\.>|<\.\.\. (\w+) resumed>.*)")
DELIVERY = re.compile(r"--- SIG\w+ \{.*\} ---")
RUN_NAME = re.compile(r"[a-z][a-z0-9-]*")
FILE_NAME = re.compile(r"[A-Za-z0-9._-]+")  # it goes into a comment of the module
MODULE = re.compile(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*")
KEPT = ("read", "write", "openat", "close")


def parse_keep(text):
    out = []
    for item in text.split(","):
        name, _, fd = item.partition(":")
        if name not in KEPT:
            raise Refusal("bad --keep item (only read, write, openat and close can be kept): " + item)
        if fd and not (fd.isascii() and fd.isdigit()):
            raise Refusal("bad --keep item (descriptor must be a number): " + item)
        out.append((name, int(fd) if fd else None))
    return out


def _result(number, errno, line):
    if not errno:
        return int(number)
    if errno not in LINUX_ERRNO:
        raise Refusal("unknown error " + errno + " in: " + line)
    return -LINUX_ERRNO[errno]


def _openat(line):
    m = OPENAT.fullmatch(line)
    if not m:
        raise Refusal("cannot parse openat line (only AT_FDCWD with a path as hex bytes): " + line)
    if m.group(2):
        raise Refusal("path cut short; rerun strace with a larger -s: " + line)
    path = bytes.fromhex(m.group(1).replace("\\x", ""))
    if 0 in path or len(path) >= 4096:
        raise Refusal("path has a zero byte or 4096 bytes or more: " + line)
    flags = 0
    for flag in m.group(3).split("|"):
        if re.fullmatch(r"0x[0-9a-f]+", flag):  # the tracer prints the flags as a number
            flags |= int(flag, 16)
        elif flag not in OPEN_FLAGS:
            raise Refusal("unknown open flag " + flag + " in: " + line)
        else:
            flags |= OPEN_FLAGS[flag]
    # Without O_CREAT or O_TMPFILE Linux ignores the mode, and the tracer prints whatever the register held.
    mode = int(m.group(4), 8) if m.group(4) and flags & (OPEN_FLAGS["O_CREAT"] | 0o20000000) else 0
    return Call("openat", AT_FDCWD, flags, path + b"\0", _result(m.group(5), m.group(6), line), mode)


def _close(line):
    m = CLOSE.fullmatch(line)
    if not m:
        raise Refusal("cannot parse close line: " + line)
    return Call("close", int(m.group(1)), 0, b"", _result(m.group(2), m.group(3), line))


def _read_or_write(name, line, keep, dropped):
    h = HEAD.match(line)
    if not h:
        raise Refusal("cannot parse " + name + " line: " + line)
    fd = int(h.group(2))
    if (name, fd) not in keep and (name, None) not in keep:
        dropped[name] += 1
        return None
    m = CALL.fullmatch(line)
    if not m:
        if FAILED_READ.fullmatch(line):
            raise Refusal("failed read on kept descriptor not supported yet: " + line)
        raise Refusal("cannot parse " + name + " line: " + line)
    if m.group(4):
        raise Refusal("buffer cut short; rerun strace with a larger -s: " + line)
    size, result = int(m.group(5)), _result(m.group(6), m.group(7), line)
    if name == "read" and result < 0:
        raise Refusal("failed read on kept descriptor not supported yet: " + line)
    data = bytes.fromhex(m.group(3).replace("\\x", ""))
    if name == "write" and len(data) != size:
        raise Refusal("write buffer has %d bytes but size is %d: %s" % (len(data), size, line))
    if name == "read" and len(data) != result:
        raise Refusal("read buffer has %d bytes but result is %d: %s" % (len(data), result, line))
    return Call(name, fd, size, data, result)


def parse_run(text, keep, threads=False, signals=False):
    """With threads (a `strace -f` recording), every kept call must come from one thread.

    With signals, a signal the program took and survived is dropped and counted as (signal)."""
    names = {k for k, _ in keep}
    lines, calls, dropped, status, owner = [], [], Counter(), None, None
    made, pending = [], {}  # (maker, thread) for each clone with CLONE_THREAD
    maybe, began = [], set()  # the tracer's clone3 lines: (maker, new id), and the ids that show the call's result 0
    for line in (l.strip() for l in text.splitlines() if l.strip()):  # run-level refusals first
        pid, m = None, PID.match(line)
        if m and not threads:
            raise Refusal("more than one process (pid prefix) in: " + line)
        if m:
            pid, line = m.group(1) or m.group(2), line[m.end():]
        if KILLED.fullmatch(line):
            raise Refusal("run did not exit normally: " + line)
        m = MADE.search(line)
        if pid is None and FORK.match(line) and m and int(m.group(1)) > 0:
            raise Refusal("more than one process or thread, and no ids on the lines; "
                          "record with strace -f and convert with --threads: " + line)
        if CLONE.match(line):  # the flags are on the call's first line, the new id on its last
            t = TRACER_CLONE.match(line)
            thread = (pending.pop(pid, False) or "CLONE_THREAD" in line
                      or bool(t and int(t.group(1), 16) & CLONE_THREAD))
            if TRACER_CLONE3.match(line):
                # The tracer does not print clone3's flags. It shows a call that makes a process a second
                # time, in the child with the result 0, and one that makes a thread only in its maker.
                if m and m.group(1) == "0":
                    began.add(pid)
                elif m:
                    maybe.append((pid, m.group(1)))
            elif m and thread:
                made.append((pid, m.group(1)))
            elif "<unfinished ...>" in line:
                pending[pid] = thread
        if signals and DELIVERY.fullmatch(line):
            dropped["(signal)"] += 1
            continue
        if "<unfinished ...>" in line or line.startswith("<..."):
            s = SPLIT.fullmatch(line)
            # A kept call split by another thread is refused, not joined; record again.
            if not threads or not s or (s.group(1) or s.group(2)) in names:
                raise Refusal("unfinished or resumed call in: " + line)
            if s.group(1):
                dropped[s.group(1)] += 1
            continue
        lines.append((pid, line))
    made += [(a, b) for a, b in maybe if b not in began]
    first = lines[0][0] if lines else None  # strace starts with the process it was given
    group = {first}  # its threads; a child of fork or vfork is another process
    while any(a in group and b not in group for a, b in made):
        group |= {b for a, b in made if a in group}
    # The status is on the first thread's exit line (strace prints the group's status there). The
    # tracer prints an exit line only after exit_group, in the thread that made it.
    group_status, last = None, (None, "")
    for pid, line in lines:
        if pid == first and status is not None:
            raise Refusal("line after the exit line: " + line)
        if pid in group:
            last = (pid, line)
        m = EXIT.fullmatch(line)
        if m:
            if pid == first:
                status = int(m.group(1))
            continue
        m = EXIT_GROUP.fullmatch(line)
        if m and pid in group and group_status is None:
            group_status = int(m.group(1)) & 0xff
        n = NAME.match(line)
        if not n:
            raise Refusal("unrecognised line: " + line)
        name = n.group(1)
        if name not in names:
            dropped[name] += 1
            continue
        if name not in KEPT:
            raise Refusal("cannot convert kept call " + name + " (only read, write, openat and close): " + line)
        if name in ("openat", "close"):
            call = _openat(line) if name == "openat" else _close(line)
            fd = call.result if name == "openat" else call.fd  # openat's descriptor is its result
            if (name, fd) not in keep and (name, None) not in keep:
                dropped[name] += 1
                continue
        else:
            call = _read_or_write(name, line, keep, dropped)
            if not call:
                continue
        if pid not in group:
            raise Refusal("kept call from another process: " + line)
        if calls and pid != owner:
            raise Refusal("kept calls come from more than one thread: " + line)
        owner = pid
        calls.append(call)
    if status is not None and group_status not in (None, status):
        raise Refusal("the first thread's exit line has status %d, but a thread called exit_group(%d)" % (status, group_status))
    if status is None:
        status = group_status
    # A plain exit ends one thread. It is the process's exit only as the first thread's last line.
    m = EXIT_CALL.fullmatch(last[1])
    if status is None and m and last[0] == first:
        status = int(m.group(1)) & 0xff
    if status is None:
        raise Refusal("no exit line")
    return Run(calls, status, dropped)


def _bytes(data):
    return "[ " + ", ".join(str(b) for b in data) + " ]" if data else "[]"


def _exchange(c):
    result = "pos %d" % c.result if c.result >= 0 else "negsuc %d" % (-c.result - 1)
    args = {"openat": [c.fd & 0xffffffff, c.size, c.mode], "close": [c.fd]}.get(c.name, [c.fd, c.size])
    sent = "[ " + _bytes(c.data) + " ]" if c.name in ("openat", "write") else "[]"
    received = "[ " + _bytes(c.data) + " ]" if c.name == "read" else "[]"
    return ('  record { request = record { name = "%s"; arguments = [ %s ]; sent = %s }; '
            'received = %s; result = %s },' % (c.name, ", ".join(map(str, args)), sent, received, result))


def emit(module, runs, header):
    out = ["-- Copyright 2026 Anthropic PBC",
           "-- SPDX-License-Identifier: Apache-2.0",
           "",
           "-- Generated by rattle/tools/recordings/recordings.py. Do not edit."] + header + [
           "from RattleGenerated.Prelude use ThisTarget",
           "mod %s ⦃this_target : ThisTarget⦄ where" % module,
           "",
           "from Prim.Native.Nat use ℕ",
           "from Rattle.std.specs.System.Io use Exchange",
           "from RattleIntegers.Integer use negsuc, pos",
           "from std.List use List, [], ◌∷◌"]
    for name, run in runs:
        out += ["", "abbrev pub %s-calls : List Exchange" % name]
        if run.calls:
            out += ["%s-calls = [" % name] + [_exchange(c) for c in run.calls] + ["]"]
        else:
            out += ["%s-calls = []" % name]  # empty brackets are not the empty list in AnTT
        out += ["", "abbrev pub %s-status : ℕ" % name, "%s-status = %d" % (name, run.status)]
    return "\n".join(out) + "\n"


def convert(args):
    keep = parse_keep(args.keep)
    if not MODULE.fullmatch(args.module):
        raise Refusal("bad --module name '%s'" % args.module)
    runs, header, seen = [], [], set()
    for path in args.files:
        name = os.path.splitext(os.path.basename(path))[0]
        if not RUN_NAME.fullmatch(name):
            raise Refusal("bad run name '%s' (file stem must match [a-z][a-z0-9-]*)" % name)
        if not FILE_NAME.fullmatch(os.path.basename(path)):
            raise Refusal("bad file name %r (only letters, digits, '.', '_' and '-')" % os.path.basename(path))
        if name in seen:
            raise Refusal("two input files have the same name '%s'" % name)
        seen.add(name)
        with open(path, "rb") as f:
            raw = f.read()
        header.append("-- source: %s sha256 %s" % (os.path.basename(path), hashlib.sha256(raw).hexdigest()))
        runs.append((name, parse_run(raw.decode("utf-8"), keep, args.threads, args.signals)))
    header.append("-- --keep " + args.keep + (" --threads" if args.threads else "") + (" --signals" if args.signals else ""))
    for name, run in runs:
        counts = ", ".join("%s %d" % kv for kv in sorted(run.dropped.items())) or "none"
        prefix = name + " " if len(runs) > 1 else ""
        header.append("-- %sdropped: %s" % (prefix, counts))
        kept = len(run.calls)  # a signal is not a call
        total = kept + sum(n for k, n in run.dropped.items() if k != "(signal)")
        header.append("-- %scoverage: %d of %d calls" % (prefix, kept, total))
    text = emit(args.module, runs, header)
    with open(args.output, "w", encoding="utf-8") as f:
        f.write(text)


def main(argv):
    ap = argparse.ArgumentParser(prog="recordings.py")
    sub = ap.add_subparsers(dest="command", required=True)
    c = sub.add_parser("convert")
    c.add_argument("files", nargs="+")
    c.add_argument("--keep", required=True)
    c.add_argument("--threads", action="store_true", help="accept a strace -f recording whose kept calls all come from one thread")
    c.add_argument("--signals", action="store_true", help="drop and count signals that the program took and survived")
    c.add_argument("--module", default="Runs")
    c.add_argument("--output", required=True)
    args = ap.parse_args(argv)
    try:
        convert(args)
    except (Refusal, OSError, UnicodeDecodeError) as e:
        print("recordings: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
