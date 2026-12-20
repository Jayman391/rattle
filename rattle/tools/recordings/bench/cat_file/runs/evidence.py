#!/usr/bin/env python3
# Writes proofs/Evidence.antt for bench/cat_file from the recordings in runs/, by walking each run's kept calls
# through the rules of specs/Lib.antt. Usage: evidence.py RUNS_DIR > Evidence.antt
import re, sys

runs_dir = sys.argv[1]

# name, the argument as the recording has it, the command that was run, a note
RUNS = [
    ("empty", "in/empty", "cat in/empty", "an empty file: a read of 0 bytes"),
    ("one", "in/one", "cat in/one", "one byte"),
    ("small", "in/small", "cat in/small", "the six bytes of \"hello\" and a newline"),
    ("full", "in/full", "cat in/full", "131,072 bytes, which fill the buffer once"),
    ("over", "in/over", "cat in/over", "131,073 bytes: a full read, a read of one byte, and a read of 0 bytes"),
    ("missing", "", "cat in/missing", "no such file. The tracer's line for an `openat` that fails has an empty path, so this\n-- recording is checked as that of `cat ''`: it does not show that the path sent was the argument"),
    ("unreadable", "", "cat in/unreadable", "a file of mode 000. As for `missing`, the recording has an empty path, and is checked\n-- as that of `cat ''`"),
    ("emptyname", "", "cat ''", "the empty name, which no file has"),
    ("devfull", "in/small", "cat in/small > /dev/full", "the write fails, and the file is left open"),
    ("closed", "in/small", "cat in/small >&-", "descriptor 1 is closed: no file is opened, and the close of 1 fails"),
    ("dash", "-", "cat - < in/small", "standard input, which is read, and closed at the end"),
    ("same", "scratch", "cat scratch >> scratch", "the file is where descriptor 1 writes: it is opened and closed, and not read"),
    ("pipe", "in/small", "cat in/small | cat", "as `small`, into a pipe"),
]

def kept(name):
    calls = []
    for line in open(f"{runs_dir}/{name}.strace"):
        line = re.sub(r"^\d+ ", "", line.rstrip("\n"))
        m = re.match(r"(openat|close|read|write)\((.*)\) = (-?\d+)$", line)
        if not m:
            continue
        call, args, result = m.group(1), m.group(2), int(m.group(3))
        if call == "write" and not args.startswith("1,"):
            continue
        calls.append((call, args, result))
    return calls

def bytes_of(text):
    return "[ " + ", ".join(str(b) for b in text.encode()) + " ]" if text else "[]"

out = []
w = out.append
w("""-- Copyright 2026 Anthropic PBC
-- SPDX-License-Identifier: Apache-2.0

-- Each recording in `Runs` meets the spec: its kept calls meet `Copies` after each call, as `main`'s
-- `always io` claims, and its status and calls meet `Ends`, as `main`'s `ensures io` claims.
--
-- A recording doesn't hold the program's arguments. They are written here from the command that was run in
-- `runs/` (`runs/record.sh`), and the `openat` of the recording has to send the same path. Two runs are
-- checked with another argument than the command's, and say so.
--
-- Written by `runs/evidence.py` from the recordings, and checked by the build.
from RattleGenerated.Prelude use ThisTarget
mod Evidence ⦃this_target : ThisTarget⦄ where

from Prim.Native.Nat use ℕ, ◌<◌
use Rattle.cat_file.crate.proofs.Runs as Runs
use Rattle.cat_file.specs as specs
from Rattle.cat_file.specs use
    Reaches, State, at_start, closed_errors, closed_file, closed_output, copying, done, ending, last, left,
    opened, read, refused, start, stopped, wrote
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

-- The program's own name is not in a recording, and `operand` ignores it.
abbrev cat : List ℕ
cat = [ 99, 97, 116 ]
""")

for name, argument, command, note in RUNS:
    calls = kept(name)
    C = f"Runs.{name}-calls"
    w(f"-- ---- {name}: `{command}`, {note}.\n")
    w(f"abbrev {name}-file : List ℕ\n{name}-file = {bytes_of(argument)}\n")
    w(f"abbrev {name}-arguments : List (List ℕ)\n{name}-arguments = [ cat, {name}-file ]\n")
    F = f"{name}-file"
    if argument == "-":
        state = ("copying", 0, None)
    else:
        state = ("start",)
        w(f"abbrev {name}-path : List ℕ\n{name}-path = {bytes_of(argument)[:-2] + ', 0 ]' if argument else '[ 0 ]'}\n")
    prev = "at_start"
    states = []
    asks = lambda i: f"(record {{ call = call {C} {i}; is_next = refl; asks = refl }})"
    for i, (kind, args, result) in enumerate(calls):
        k = i + 1
        pre = f"(take {i} {C}) (take {k} {C})"
        fd = None if kind == "openat" else int(args.split(",")[0])
        if kind == "openat":
            assert state == ("start",), (name, i)
            term = f"opened {pre} {name}-path 0 {prev} (inl refl)\n      {asks(i)}"
            state = ("copying", result, None) if result >= 0 else ("ending", False)
        elif kind == "read":
            assert state[0] == "copying" and state[1] == fd and state[2] is None and result >= 0, (name, i)
            size = int(args.rsplit(",", 1)[1])
            term = (f"read {pre} {fd} {size} {prev}\n      (record {{\n        call = call {C} {i};\n        is_next = refl;\n"
                    f"        name = refl;\n        arguments = refl;\n        not_empty = below 0 {size} refl;\n      }})")
            state = ("done", fd, True) if result == 0 else ("copying", fd, (i, result))
        elif kind == "write":
            assert state[0] == "copying" and state[2] is not None, (name, i)
            source, length = state[2]
            assert int(args.rsplit(",", 1)[1]) == length and (result == length or result < 0), (name, i)
            term = (f"wrote {pre} {state[1]} (bytes_read (call {C} {source})) {prev}\n      (record {{\n        call = call {C} {i};\n"
                    f"        is_next = refl;\n        name = refl;\n        arguments = refl;\n        not_empty = below 0 {length} refl;\n"
                    f"        sent = refl;\n      }})")
            state = ("copying", state[1], None) if result >= 0 else ("ending", False)
        else:
            good = result >= 0
            if state == ("start",) and fd == 1:
                assert i == 0
                prev = "refused"
                state = ("ending", False)
            if state[0] == "done" and state[1] == fd:
                term = f"closed_file {pre} {fd} {str(state[2]).lower()} {prev}\n      {asks(i)}"
                state = ("ending", state[2] and good)
            elif state[0] == "copying" and state[1] == fd and state[2] is None:
                term = f"left {pre} {fd} {prev}\n      {asks(i)}"
                state = ("ending", False)
            elif state[0] == "ending" and fd == 1:
                term = f"closed_output {pre} {str(state[1]).lower()} {prev}\n      {asks(i)}"
                state = ("last", state[1] and good)
            elif state[0] == "last" and fd == 2:
                term = f"closed_errors {pre} {str(state[1]).lower()} {prev}\n      {asks(i)}"
                state = ("stopped", state[1] and good)
            else:
                raise SystemExit(f"{name}: call {i} fits no rule in state {state}")
        if state[0] == "copying":
            waiting = "[]" if state[2] is None else f"(bytes_read (call {C} {state[2][0]}))"
            text = f"copying {state[1]} {waiting}"
        elif state[0] == "done":
            text = f"done {state[1]} {str(state[2]).lower()}"
        else:
            text = f"{state[0]} {str(state[1]).lower()}"
        states.append(text)
        w(f"{name}-{k} : Reaches {F} (take {k} {C}) ({text})\n{name}-{k} =\n    {term}\n")
        prev = f"{name}-{k}"
    assert state[0] == "stopped", name
    n = len(calls)
    w(f"pub {name}-ends : specs.Ends (specs.operand {name}-arguments) Runs.{name}-status {C}")
    w(f"{name}-ends = inr ({str(state[1]).lower()}, {name}-{n}, refl)\n")
    w(f"pub {name}-always : AtEachCall (specs.Copies (specs.operand {name}-arguments)) {C}")
    body = "tt"
    for k in range(n, 0, -1):
        body = f"(({states[k - 1]}, {name}-{k}), {body})"
    w(f"{name}-always =\n    {body}\n")

sys.stdout.write("\n".join(out).rstrip("\n") + "\n")
