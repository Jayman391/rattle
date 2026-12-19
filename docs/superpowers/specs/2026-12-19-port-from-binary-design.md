# Porting an existing binary to verified Rattle: design

Date: 2026-12-19. Status: draft for approval.

## Intent

Take an existing Linux executable, and recordings of it running, and help a person arrive at a formal spec that they agree describes it. Then rewrite the program in Rattle and prove it against that spec with the workflow Rattle already has.

Rattle already checks that a program meets a spec. It has nothing today for getting from "here is a binary" to "here is a spec". That step is this feature. The proof covers "rewrite meets spec". The link "spec matches the old binary" can only be supported by evidence, and this feature makes that evidence mechanical: each recorded run is checked against the draft spec by AnTT.

## Goals

- A recorded run of a binary becomes an AnTT value of the type Rattle's IO specs already talk about (`List Exchange`), with no hand transcription.
- A draft spec is accepted or refused against each recorded run by the ordinary crate build.
- A skill tells an agent how to run the pairing session from binary to proved crate.
- One worked example, GNU `cat`, is checked in and tested end to end.
- Recordings can come from `strace`, and (second piece) from the formal x86 model.

## Non-goals

- Windows `.exe` or any non-Linux binary. Rattle has no model for them.
- Decompiling or reading the binary's code. Only its observable system calls are used.
- Inferring a spec automatically. The person and the agent write it; the tool checks it.
- Programs with several threads or child processes, sockets, signals or files beyond standard input and output, in the first version.
- A proof that the rewrite equals the original. Recorded runs are samples.

## Anti-goals

- A session that ends with a passing proof of a spec nobody checked against the original. If no recorded run is checked, the port is not done.
- A filter that silently hides calls. Whatever is left out of a run must be listed where a reviewer sees it.
- Changes to the compiler, the logic, `std`, or any existing test.

## Constraints

- Rattle targets x86-64 Linux only. On the author's machine (arm64 macOS) the Rattle build runs in an x86-64 Linux Docker container. The converter and its unit tests must run anywhere with Python 3.
- An IO spec is a predicate over `List Exchange` (`rattle/logic/semantics/denotation/src/Platform.antt`): `request` (`name : String`, `arguments : List ℕ`, `sent : List (List ℕ)`), `received : List (List ℕ)`, `result : ℤ`. The reference for how a call is written is `empty_read` in `rattle/tests/programs/cat/proofs/Guarantee.antt`.
- The helpers that specs use on calls (`is_transfer`, `bytes_in`, `bytes_out`) are in `Rattle.std.specs.System.Io`, which only the Bazel build mounts. So a run is checked inside a crate, not by a bare `antt check`.
- `x86-run` has no option that records calls, and its loop in `X86Run/Run/Main.lean` is trusted code. Five open PRs (#102, #180, #183, #184, #211) change `x86-run`'s C files and examples.
- Upstream says it is not accepting contributions, so this lives on a branch of the user's own.

## Approaches

| | What | Trade-off |
|---|---|---|
| A | A skill only: instructions for the session, no code | Smallest. Runs are compared with the spec by eye, and nothing can be tested. |
| B | A trace converter plus the skill | The spec is checked against real runs mechanically. Testable with fixed samples. Recordings come from `strace`, which is outside the formal model. |
| C | Record on the formal x86 model | The recording comes from the model that the proofs end at. Needs a new option in trusted Lean code and the Lean build. |

The user chose B and C together, split into two pieces: piece 1 is B with `strace`; piece 2 adds C as a second source for the same converter. A fourth idea, running old and new binaries side by side and diffing output, was dropped as a main approach because it never touches the spec. It may be added later.

## Design

### Piece 1: converter, skill and worked example

**The converter**, `rattle/tools/port/port.py`. Python 3, standard library only (the author's call; PR #228 sets the precedent of a Python tool under `rattle/tools/`).

```
port.py convert RUN.strace... --keep read:0,write:1 --module Runs --output proofs/Runs.antt
```

- Input: one or more files written by `strace -xx -s SIZE -o FILE -- PROGRAM ARGS`. `-xx` prints every buffer as hex bytes, so parsing needs no unescaping rules beyond `\xHH`.
- `--keep` lists the calls that count as behaviour, each as `name` or `name:descriptor`. Every other call is dropped. This choice is the person's, made in the session.
- Output: one AnTT module. For each run it defines `abbrev pub NAME-calls : List Exchange` and `abbrev pub NAME-status : ℕ`, where `NAME` is the input file's stem. The exit status comes from strace's `+++ exited with N +++` line.
- The module starts with a comment that names each source file, its SHA-256, the `--keep` list, and a count of dropped calls by name. That is how a reviewer sees what was left out.
- Supported calls in piece 1: `read` and `write`. A kept call of any other name is an error that names it. A `read` becomes `arguments = [ fd, size ]`, `sent = []`, `received = [ bytes ]`; a `write` becomes `arguments = [ fd, size ]`, `sent = [ bytes ]`, `received = []`. A failure with error number `e` becomes `negsuc (e - 1)`, as `std`'s specs decode it. A read at the end of input is `received = [ [] ]`, `result = pos 0`. A write records every byte that was offered, not only those taken, since `bytes_out` takes the first `result` of them; so `-s` must cover the largest buffer.
- It refuses, with a message and a nonzero status: a run with more than one process or thread, an unfinished or resumed call, a run killed by a signal, and a buffer that strace cut short (`...`).

**Where a port lives.** A port is an ordinary Rattle crate. The generated module goes in its `proofs/`, beside a handwritten `proofs/Evidence.antt` that states, for each run, that the spec holds of it:

```antt
small-ends : specs.Exits Runs.small-status Runs.small-calls
small-ends = ...

small-always : AtEachCall specs.Copying Runs.small-calls
small-always = ...
```

A contract has two parts, what holds after every call (`always io`) and what holds at the end (`ensures io`), so each run gets a statement for each. `AtEachCall Claim calls` says that `Claim` holds of every prefix of `calls`; the example defines it. (The author's call.) `Runs` and `Evidence` are declared with `mod` lines in `proofs/Lib.antt`.

The crate's normal build checks these along with everything else, so a spec that a recorded run breaks fails the build. Before the Rattle program exists, `src/main.rt` is a stub, so that the spec and the evidence can be checked first.

**The skill**, `skills/port/SKILL.md`, in the same format as the two existing skills. Its steps:

1. Confirm the binary is in scope (Linux, one process, standard input and output only). If not, say so and stop.
2. Record runs with `strace`, choosing inputs with the person: empty input, a small one, and a failure that still makes a call, such as output to `/dev/full`. Keep runs short. A buffer's size is read off the size argument of a call, not shown by a long run.
3. Read the calls together and agree on `--keep`. Convert.
4. Draft `specs/Lib.antt` with the person, starting from what the claim must not allow (the `rattle` skill's "settle the claim").
5. Write `proofs/Evidence.antt`, one statement per run, and build. A refusal means the spec or the filter is wrong; fix and repeat.
6. Plant a wrong run (edit a copy of a recording) and confirm the build refuses it.
7. Write the Rattle program and prove it, following the `rattle` skill.
8. Report what was checked: the runs, the filter, what the spec leaves free, and the ways of running the binary that no recording covers.

It links to the `rattle` and `antt` skills and does not repeat them.

**The worked example**, `rattle/tools/port/example/cat/`: a crate that ports GNU `cat`.

- Recordings of Ubuntu's `cat`, checked in as `.strace` files, small enough to read (tens of bytes each).
- A spec with the structure of `rattle/tests/programs/cat/specs/Lib.antt`. GNU `cat` reads with a larger buffer than 4,096 bytes, so the "at most one buffer behind" bound differs. The example takes the bound from the size argument of the recorded reads.
- The recordings run `cat` between pipes, with one failure to `/dev/full`. Two behaviours fall outside this spec and are listed in the example's README as not covered, with no recording: a closed output (believed to fail before any read or write, so the filtered run is empty) and copying between two regular files (believed to use `copy_file_range`). The spec is not weakened to admit them. (The author's call: pick runs that fit, and say what is left out.)
- `proofs/Evidence.antt`, with each recording proved to meet the spec.
- A Rattle program and its proofs, adapted from `rattle/tests/programs/cat` to the new bound.

**Tests.**

- Unit tests for the converter (`python3 -m unittest`, no Bazel): fixed `.strace` inputs against expected `.antt` text, and one test for each refusal.
- The example crate's build, under Bazel in the Linux container. It passes only if every recording meets the spec and the program is proved.
- A variant that must not build: a recording with one output byte changed. This follows the "must not prove" pattern of `rattle/tests/programs/variants.sh`.

### Piece 2: recording on the x86 model

- Add an option `--calls FILE` to `x86-run` (`X86Run/Run/Main.lean`). For each call that the guest makes, it appends one line to `FILE` in the same text form as `strace -xx`, and the same exit line at the end. It changes nothing about what is sent to the host or handed back.
- The converter needs no change, since the format is the same.
- Test, in a new script beside `check.sh`, which is left as it is: record `cat` on a small input with both `strace` and `--calls`, convert both with the same `--keep`, and require the same module text apart from the header.
- The example gains one model recording, checked by the same `Evidence.antt`.

Piece 2 is a separate change with its own review, since it touches trusted code and needs the Lean build. It may change only `Main.lean` and add the test script. If a call's buffers can't be reached from there, it stops and comes back with what it would need. It needs a native x86-64 Linux machine: `x86-run` requires Linux 6.7 or later, Landlock and a Haswell-class processor, and is not expected to run under emulation.

### Piece 3: one program, six languages

Added 2026-12-19 at the user's request. The recorder watches system calls, so the source language of the binary should not matter. This piece tests that claim.

- A second example, `rattle/tools/port/example/hello/`: one Rattle program that writes `Hello, world!` and a newline to descriptor 1 and exits with 0.
- Six recordings as its evidence, one each of a hello world in C, Rust, Fortran, Go, Python and Java, each made with `strace -f -xx` and converted with `--keep write:1`.
- The spec says that the bytes written to descriptor 1, joined in order, are the expected text, and that the status is 0. It does not fix the number of `write` calls, since a runtime may split its output. A language whose text differs (Fortran's list-directed `print` starts with a space) is recorded from a program written to print exactly the expected bytes; if that is not possible the difference is stated and the language is left out, not hidden in the spec.
- **The single-thread rule.** Java runs `main` on a second thread and Go starts several, so a recording needs `strace -f`, which the converter refused. The converter gains `--threads`: it accepts pid prefixes when every kept call comes from one thread, takes the status from the process `strace` was given, and counts a dropped call that another thread's line split in two. It still refuses a kept call from a second thread, a split kept call and a run killed by a signal. Without `--threads` nothing changes, so the x86 model's `[pid N]` lines are refused as before and `calls_check.sh` stands.
- What it shows: the recording and conversion path is independent of the language. It does not test Rattle harder than one hello world would, and like every recording it is evidence about those runs only.

Unknown until recorded: whether a run includes signal lines (`--- SIGSEGV ... ---` at JVM start, `SIGURG` in Go), which the converter refuses as unrecognised. If one does, that comes back to the user as a new decision; the rule is not widened without it.

Decided 2026-12-19, after recording: the Java run took one `SIGSEGV` as the runtime started and exited with 0; the other five converted as they were. The user chose a second opt-in option, `--signals`, which drops a signal the program took and survived and counts it in the header as `(signal)`. A run killed by a signal is still refused.

## Risks

- **Evidence may be laborious.** `cat`'s spec has "there exists" parts (`Copying`, `EndsWith`), so a statement about a run needs its witnesses written out, with `refl` for the parts that compute. For short runs this should be a few lines each, but it is unproven. The plan's first step is a spike: state and prove one run against the existing `cat` spec. If one run takes more than about twenty lines, stop and bring that back before building the rest.
- **Adapting `cat`'s proofs to a new bound** may take more than changing a constant.
- **The stub `main`** must build in a proved crate while `specs/` and `proofs/Evidence.antt` exist but no real program does. If it can't, the evidence is checked in a second small crate.
- **The filter is trusted.** A wrong `--keep` can hide behaviour. The header comment and the skill's step 3 are the only guard.
- **`strace` is outside the model.** Piece 2 exists to answer that.

## Left to the builder

- How the unit tests and the must-not-build variant are wired into Bazel.
- The spec's exact wording for GNU `cat`'s bound.
- The Lean code for `--calls`, and how it prints buffers.
- The name of the example's Bazel package.

## Decided after review (2026-12-19)

- `strace` records nothing under x86-64 emulation on the arm64 Mac (tested), so the example's recordings were made natively on an x86-64 Linux PC (WSL2, Ubuntu 22.04.3): GNU `cat` 8.32, `strace` 5.16. The README says so. (This replaces an earlier decision to record arm64 `cat` 9.4 in a container.)
- Unit tests: an `sh_test` that runs `python3 -m unittest`. Must-not-build: a second crate tagged `manual` and a script outside Bazel.
- The bound: a named constant `buffer = 131072`, the size argument of the recorded reads.
- Example package: `//tools/port/example/cat`, target `cat`.
- `--calls` hooks into `handOut` in `Main.lean`. Piece 2 waits for a native x86-64 Linux host and gets its own plan.
- Tested: a closed output makes no kept call and exits 1; file-to-file copying uses only `copy_file_range`.
- Piece 2, decided with the user: a line shows the reply the guest was given, not the host's raw answer; an error is a bare negative number, which the converter accepts as one extra result form (so "the converter needs no change" above no longer holds); requests the converter cannot represent are written in forms it refuses; the file is opened before the program loads; the test is a new `calls_check.sh`. The PC (WSL2, native x86-64, Landlock on) is the machine for it.
