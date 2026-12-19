# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

"""Turn `strace -xx` recordings of a Linux binary into an AnTT module."""

import argparse
import hashlib
import os
import re
import sys
from collections import namedtuple

# ponytail: only the errors read and write return; add a name when a recording needs it.
LINUX_ERRNO = {"EINTR": 4, "EIO": 5, "EBADF": 9, "EAGAIN": 11, "EFAULT": 14, "EISDIR": 21,
               "EINVAL": 22, "EFBIG": 27, "ENOSPC": 28, "EPIPE": 32, "ECONNRESET": 104}


class Refusal(Exception):
    pass


Call = namedtuple("Call", "name fd size data result")
Run = namedtuple("Run", "calls status dropped")

HEAD = re.compile(r"(\w+)\((\d+), ")
CALL = re.compile(r'(\w+)\((\d+), "((?:\\x[0-9a-f]{2})*)"(\.\.\.)?, (\d+)\)\s*= (-?\d+)(?: (\w+) \(.*\))?')
FAILED_READ = re.compile(r"read\(\d+, 0x[0-9a-f]+, \d+\)\s*= -\d+ .*")
EXIT = re.compile(r"\+\+\+ exited with (\d+) \+\+\+")
SIGNAL = re.compile(r"\+\+\+ killed by SIG\w+(?: \(core dumped\))? \+\+\+")
PID = re.compile(r"(?:(\d+) +|\[pid +(\d+)\] +)")
CLONE = re.compile(r"(?:clone3?\(|<\.\.\. clone3? resumed>)")
MADE = re.compile(r"= (\d+)$")
SPLIT = re.compile(r"(?:(\w+)\(.*<unfinished \.\.\.>|<\.\.\. (\w+) resumed>.*)")
DELIVERY = re.compile(r"--- SIG\w+ \{.*\} ---")
RUN_NAME = re.compile(r"[a-z][a-z0-9-]*")


def parse_keep(text):
    out = []
    for item in text.split(","):
        name, _, fd = item.partition(":")
        if fd and not (fd.isascii() and fd.isdigit()):
            raise Refusal("bad --keep item (descriptor must be a number): " + item)
        out.append((name, int(fd) if fd else None))
    return out


def parse_run(text, keep, threads=False, signals=False):
    """With threads (a `strace -f` recording), every kept call must come from one thread.

    With signals, a signal the program took and survived is dropped and counted as (signal)."""
    names = {k for k, _ in keep}
    lines, calls, dropped, status, owner = [], [], {}, None, None
    made, pending = [], {}  # (maker, thread) for each clone with CLONE_THREAD
    for line in (l.strip() for l in text.splitlines() if l.strip()):  # run-level refusals first
        pid, m = None, PID.match(line)
        if m and not threads:
            raise Refusal("more than one process (pid prefix) in: " + line)
        if m:
            pid, line = m.group(1) or m.group(2), line[m.end():]
        if SIGNAL.fullmatch(line):
            raise Refusal("run did not exit normally: " + line)
        if CLONE.match(line):  # the flags are on the call's first line, the new id on its last
            thread = pending.pop(pid, False) or "CLONE_THREAD" in line
            m = MADE.search(line)
            if m and thread:
                made.append((pid, m.group(1)))
            elif not m:
                pending[pid] = thread
        if signals and DELIVERY.fullmatch(line):
            dropped["(signal)"] = dropped.get("(signal)", 0) + 1
            continue
        if "<unfinished ...>" in line or line.startswith("<..."):
            s = SPLIT.fullmatch(line)
            # ponytail: a kept call split by another thread is refused, not joined; record again.
            if not threads or not s or (s.group(1) or s.group(2)) in names:
                raise Refusal("unfinished or resumed call in: " + line)
            if s.group(1):
                dropped[s.group(1)] = dropped.get(s.group(1), 0) + 1
            continue
        lines.append((pid, line))
    first = lines[0][0] if lines else None  # strace starts with the process it was given
    group = {first}  # its threads; a child of fork or vfork is another process
    while any(a in group and b not in group for a, b in made):
        group |= {b for a, b in made if a in group}
    for pid, line in lines:
        m = EXIT.fullmatch(line)
        if m:
            if pid == first:
                status = int(m.group(1))
            continue
        h = HEAD.match(line)
        n = re.match(r"(\w+)\(", line)
        if not n:
            raise Refusal("unrecognised line: " + line)
        name = n.group(1)
        if name not in {k for k, _ in keep}:
            dropped[name] = dropped.get(name, 0) + 1
            continue
        if name not in ("read", "write"):
            raise Refusal("cannot convert kept call " + name + " (only read and write): " + line)
        if not h:
            raise Refusal("cannot parse " + name + " line: " + line)
        fd = int(h.group(2))
        if (name, fd) not in keep and (name, None) not in keep:
            dropped[name] = dropped.get(name, 0) + 1
            continue
        m = CALL.fullmatch(line)
        if not m:
            if FAILED_READ.fullmatch(line):
                raise Refusal("failed read on kept descriptor not supported yet: " + line)
            raise Refusal("cannot parse " + name + " line: " + line)
        if m.group(4):
            raise Refusal("buffer cut short; rerun strace with a larger -s: " + line)
        size, result = int(m.group(5)), int(m.group(6))
        if m.group(7):
            if m.group(7) not in LINUX_ERRNO:
                raise Refusal("unknown error " + m.group(7) + " in: " + line)
            result = -LINUX_ERRNO[m.group(7)]
        if name == "read" and result < 0:
            raise Refusal("failed read on kept descriptor not supported yet: " + line)
        data = bytes.fromhex(m.group(3).replace("\\x", ""))
        if name == "write" and len(data) != size:
            raise Refusal("write buffer has %d bytes but size is %d: %s" % (len(data), size, line))
        if name == "read" and result >= 0 and len(data) != result:
            raise Refusal("read buffer has %d bytes but result is %d: %s" % (len(data), result, line))
        if pid not in group:
            raise Refusal("kept call from another process: " + line)
        if calls and pid != owner:
            raise Refusal("kept calls come from more than one thread: " + line)
        owner = pid
        calls.append(Call(name, fd, size, data, result))
    if status is None:
        raise Refusal("no exit line")
    return Run(calls, status, dropped)


def _bytes(data):
    return "[ " + ", ".join(str(b) for b in data) + " ]" if data else "[]"


def _exchange(c):
    sent = "[ " + _bytes(c.data) + " ]" if c.name == "write" else "[]"
    received = "[ " + _bytes(c.data) + " ]" if c.name == "read" else "[]"
    result = "pos %d" % c.result if c.result >= 0 else "negsuc %d" % (-c.result - 1)
    return ('  record { request = record { name = "%s"; arguments = [ %d, %d ]; sent = %s }; '
            'received = %s; result = %s },' % (c.name, c.fd, c.size, sent, received, result))


def emit(module, runs, header):
    out = ["-- Copyright 2026 Anthropic PBC",
           "-- SPDX-License-Identifier: Apache-2.0",
           "",
           "-- Generated by rattle/tools/port/port.py. Do not edit."] + header + [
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
    runs, header, seen = [], [], set()
    for path in args.files:
        name = os.path.splitext(os.path.basename(path))[0]
        if not RUN_NAME.fullmatch(name):
            raise Refusal("bad run name '%s' (file stem must match [a-z][a-z0-9-]*)" % name)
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
        header.append("-- %sdropped: %s" % (name + " " if len(runs) > 1 else "", counts))
    text = emit(args.module, runs, header)
    with open(args.output, "w", encoding="utf-8") as f:
        f.write(text)


def main(argv):
    ap = argparse.ArgumentParser(prog="port.py")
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
        print("port: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
