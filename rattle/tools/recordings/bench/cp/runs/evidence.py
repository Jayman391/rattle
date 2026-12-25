#!/usr/bin/env python3
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Writes proofs/Evidence.antt for bench/cp from the kept recordings in runs/, by walking each run's kept calls
# through the rules of specs/Lib.antt. Usage: evidence.py RUNS_DIR > Evidence.antt
# Adapted from ../../cat_file/runs/evidence.py.
import re, sys

runs_dir = sys.argv[1]

# name, the source and the target as the recording's opens have them, the command that was run, a note
RUNS = [
    ("empty", "in/empty", "copy", "cp in/empty copy", "an empty source and no target: a read of 0 bytes"),
    ("one", "in/one", "copy", "cp in/one copy", "one byte"),
    ("small", "in/small", "copy", "cp in/small copy", "the six bytes of \"hello\" and a newline"),
    ("full", "in/full", "copy", "cp in/full copy", "131,072 bytes, which fill the buffer once"),
    ("over", "in/over", "copy", "cp in/over copy", "131,073 bytes: a full read, a read of one byte, and a read of 0 bytes"),
    ("exist", "in/one", "copy", "cp in/one copy", "the target is there, with six bytes: it is opened with O_TRUNC and no O_CREAT"),
    ("existlong", "in/small", "copy", "cp in/small copy", "the target is there, with sixteen bytes, more than the source has"),
    ("existempty", "in/empty", "copy", "cp in/empty copy", "the target is there, with sixteen bytes, and the source is empty: no write"),
    ("tgtdir", "in/small", "in/dir/small", "cp in/small in/dir", "the target is a directory. GNU cp opens `in/dir/small`, and this run is checked\n-- as that of `cp in/small in/dir/small`, which is what its opens show"),
    ("tgtdirexist", "in/small", "in/dir/small", "cp in/small in/dir", "the target is a directory that has a file `small`. As for `tgtdir`, it is\n-- checked as the run of `cp in/small in/dir/small`"),
    ("devnull", "in/small", "/dev/null", "cp in/small /dev/null", "the target is a device"),
    ("devfullempty", "in/empty", "/dev/full", "cp in/empty /dev/full", "the target takes no byte, and none is written"),
    ("devfull", "in/small", "/dev/full", "cp in/small /dev/full", "the write fails (ENOSPC). Four writes to descriptor 2 follow, which are the message,\n-- and then the closes"),
]

def kept(name):
    calls = []
    for line in open(f"{runs_dir}/{name}.strace"):
        line = re.sub(r"^\d+ ", "", line.rstrip("\n"))
        m = re.match(r"(openat|close|read|write)\((.*)\) = (-?\d+)$", line)
        if m:
            calls.append((m.group(1), m.group(2), int(m.group(3))))
    return calls

def bytes_of(text, zero=False):
    items = [str(b) for b in text.encode()] + (["0"] if zero else [])
    return "[ " + ", ".join(items) + " ]" if items else "[]"

def sent(args):
    return "[ " + ", ".join(str(int(h, 16)) for h in re.findall(r"\\x([0-9a-f]{2})", args)) + " ]"

out = []
w = out.append
w("""-- Copyright 2026 Anthropic PBC
-- SPDX-License-Identifier: Apache-2.0

-- Each recording in `Runs` meets the spec: its kept calls meet `Copies` after each call, as `main`'s
-- `always io` claims, and its status and calls meet `Ends`, as `main`'s `ensures io` claims.
--
-- A recording doesn't hold the program's arguments. They are written here from the command that was run in
-- `runs/` (`runs/record.sh`), and each `openat` of the recording has to send the same path. Two runs are
-- checked with another target than the command's, and say so.
--
-- Written by `runs/evidence.py` from the recordings, and checked by the build.
from RattleGenerated.Prelude use ThisTarget
mod Evidence ⦃this_target : ThisTarget⦄ where

from Prim.Native.Nat use ℕ, ◌<◌
use Rattle.cp.crate.proofs.Runs as Runs
use Rattle.cp.specs as specs
from Rattle.cp.specs use
    Reaches, State, at_start, complained, copying, done, ending, errors, errors_closed, half, input_closed,
    opened, output, output_closed, read, source_closed, source_opened, start, stopped, target_closed,
    target_created, target_replaced, wrote
from Rattle.std.specs.System.Io use Exchange, bytes_read
from RattleIntegers.Integer use pos
from native.Bool use ltb, ltb-eq-true_iff
from native.List use get_or, take
from std.Bool use false, true
from std.List use List, [], ◌∷◌
from std.Logic use inl, inr
from std.Path use refl, ◌≡◌

-- `Claim` holds of every prefix of `calls`, as an `always io` clause requires.
abbrev pub AtEachCall : (List Exchange → Type 0) → List Exchange → Type 0
AtEachCall _ [] = Unit {0}
AtEachCall Claim (call ∷ rest) = Claim [ call ] × AtEachCall (λ later. Claim (call ∷ later)) rest

-- Only for `get_or`, at an index that is in range.
abbrev nothing : Exchange
nothing = record {
  request = record { name = "none"; arguments = []; sent = [] };
  received = [];
  result = pos 0;
}

abbrev call : (calls : List Exchange) (index : ℕ) → Exchange
call calls index = get_or calls index nothing

-- So that an order of two numbers is checked by computing: pass `refl`.
below : (low high : ℕ) → ltb low high ≡ true → low < high
below low high is = (ltb-eq-true_iff low high).0 is

-- The program's own name is not in a recording, and `operands` ignores it.
abbrev cp : List ℕ
cp = [ 99, 112 ]
""")

def show(state):
    kind = state[0]
    if kind == "copying":
        waiting = "[]" if state[3] is None else f"(bytes_read (call {state[4]} {state[3][0]}))"
        return f"copying {state[1]} {state[2]} {waiting}"
    if kind == "done":
        return f"done {state[1]} {state[2]} {str(state[3]).lower()}"
    if kind == "half":
        return f"half {state[1]} {str(state[2]).lower()}"
    if kind == "opened":
        return f"opened {state[1]}"
    return f"{kind} {str(state[1]).lower()}"

for name, source, target, command, note in RUNS:
    calls = kept(name)
    C = f"Runs.{name}-calls"
    w(f"-- ---- {name}: `{command}`, {note}.\n")
    w(f"abbrev {name}-source : List ℕ\n{name}-source = {bytes_of(source)}\n")
    w(f"abbrev {name}-target : List ℕ\n{name}-target = {bytes_of(target)}\n")
    w(f"abbrev {name}-arguments : List (List ℕ)\n{name}-arguments = [ cp, {name}-source, {name}-target ]\n")
    w(f"abbrev {name}-from : List ℕ\n{name}-from = {bytes_of(source, True)}\n")
    w(f"abbrev {name}-to : List ℕ\n{name}-to = {bytes_of(target, True)}\n")
    R = f"Reaches {name}-source {name}-target"
    state = ("start",)
    prev = "at_start"
    states = []
    asks = lambda i: f"(record {{ call = call {C} {i}; is_next = refl; asks = refl }})"
    for i, (kind, args, result) in enumerate(calls):
        k = i + 1
        pre = f"(take {i} {C}) (take {k} {C})"
        fd = None if kind == "openat" else int(args.split(",")[0])
        if kind == "openat":
            flags = int(args.split(", ")[-2], 16)
            assert result >= 0, (name, i)
            if state == ("start",):
                assert flags == 0
                term = f"source_opened {pre} 0 {name}-from {prev} (inl refl) refl\n      {asks(i)}"
                state = ("opened", result)
            elif state[0] == "opened" and flags == 0xc1:
                term = f"target_created {pre} {state[1]} {flags} {name}-to {prev} (inl refl) refl\n      {asks(i)}"
                state = ("copying", state[1], result, None, C)
            elif state[0] == "opened" and flags == 0x201:
                term = f"target_replaced {pre} {state[1]} {result} {flags} {name}-to {prev} (inl refl) refl\n      {asks(i)}\n      refl"
                state = ("copying", state[1], result, None, C)
            else:
                raise SystemExit(f"{name}: call {i} fits no rule in state {state}")
        elif kind == "read":
            assert state[0] == "copying" and state[1] == fd and state[3] is None and result >= 0, (name, i)
            size = int(args.rsplit(",", 1)[1])
            term = (f"read {pre} {fd} {state[2]} {size} {prev}\n      (record {{\n        call = call {C} {i};\n        is_next = refl;\n"
                    f"        name = refl;\n        arguments = refl;\n        not_empty = below 0 {size} refl;\n      }})")
            state = ("done", fd, state[2], True) if result == 0 else ("copying", fd, state[2], (i, result), C)
        elif kind == "write" and state[0] == "copying":
            assert state[2] == fd and state[3] is not None, (name, i)
            source_call, length = state[3]
            assert int(args.rsplit(",", 1)[1]) == length and (result == length or result < 0), (name, i)
            term = (f"wrote {pre} {state[1]} {fd} (bytes_read (call {C} {source_call})) {prev}\n      (record {{\n        call = call {C} {i};\n"
                    f"        is_next = refl;\n        name = refl;\n        arguments = refl;\n        not_empty = below 0 {length} refl;\n"
                    f"        sent = refl;\n      }})")
            state = ("copying", state[1], fd, None, C) if result >= 0 else ("done", state[1], fd, False)
        elif kind == "write":
            assert state[0] == "done" and state[3] is False and fd == 2, (name, i)
            length = int(args.rsplit(",", 1)[1])
            term = (f"complained {pre} {state[1]} {state[2]} {sent(args)} {prev}\n      (record {{\n        call = call {C} {i};\n"
                    f"        is_next = refl;\n        name = refl;\n        arguments = refl;\n        not_empty = below 0 {length} refl;\n"
                    f"        sent = refl;\n      }})")
        else:
            good = result >= 0
            if state[0] == "done" and state[2] == fd:
                term = f"target_closed {pre} {state[1]} {fd} {str(state[3]).lower()} {prev}\n      {asks(i)}"
                state = ("half", state[1], state[3] and good)
            elif state[0] == "half" and state[1] == fd:
                term = f"source_closed {pre} {fd} {str(state[2]).lower()} {prev}\n      {asks(i)}"
                state = ("ending", state[2] and good)
            elif state[0] == "ending" and fd == 0:
                term = f"input_closed {pre} {str(state[1]).lower()} {prev}\n      {asks(i)}"
                state = ("output", state[1])
            elif state[0] == "output" and fd == 1:
                term = f"output_closed {pre} {str(state[1]).lower()} {prev}\n      {asks(i)}"
                state = ("errors", state[1])
            elif state[0] == "errors" and fd == 2:
                term = f"errors_closed {pre} {str(state[1]).lower()} {prev}\n      {asks(i)}"
                state = ("stopped", state[1])
            else:
                raise SystemExit(f"{name}: call {i} fits no rule in state {state}")
        states.append(show(state))
        w(f"{name}-{k} : {R} (take {k} {C}) ({show(state)})\n{name}-{k} =\n    {term}\n")
        prev = f"{name}-{k}"
    assert state[0] == "stopped", name
    n = len(calls)
    w(f"pub {name}-ends : specs.Ends (specs.operands {name}-arguments) Runs.{name}-status {C}")
    w(f"{name}-ends = inr ({str(state[1]).lower()}, {name}-{n}, refl)\n")
    w(f"pub {name}-always : AtEachCall (specs.Copies (specs.operands {name}-arguments)) {C}")
    body = "tt"
    for k in range(n, 0, -1):
        body = f"(({states[k - 1]}, {name}-{k}), {body})"
    w(f"{name}-always =\n    {body}\n")

sys.stdout.write("\n".join(out).rstrip("\n") + "\n")
