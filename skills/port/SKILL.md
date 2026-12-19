---
name: port
description: Port an existing Linux binary to Rattle, with a spec checked against recorded runs of the original. Use when asked to rewrite a small command-line tool (one process, standard input and output) in Rattle and prove it.
license: Apache-2.0
---

# Porting a binary to Rattle

A port is an ordinary Rattle crate. The proof covers "the rewrite meets the spec". "The spec matches the old binary" is only evidence: each recorded run of the binary is checked against the draft spec by AnTT, through `rattle/tools/port/port.py`. For the tool, see `rattle/tools/port/README.md`. The worked example is `rattle/tools/port/example/cat`. For Rattle and AnTT, use the `rattle` and `antt` skills, which this page does not repeat.

Recordings are evidence about the runs recorded, and nothing more. A passing build does not show that the port equals the original binary.

Never end a session with a passing proof of a spec that no recorded run was checked against. Whatever the filter leaves out must be listed where a reviewer sees it.

## Steps

1. Confirm the binary is in scope: Linux, one process whose kept calls all come from one thread (a runtime's other threads need `strace -f` and the converter's `--threads`), standard input and output only (no sockets, signals or other files). If not, say so and stop.
2. Record runs, choosing the inputs with the person: empty input, a small one, and a failure that still makes a call, such as output to `/dev/full`. Keep runs short. A buffer's size is read off the size argument of a call, not shown by a long run. Sources:
   - `strace -xx -s SIZE -o NAME.strace -- PROGRAM ARGS`, with `SIZE` at least the largest buffer. Record on native x86-64 Linux, and say which machine, `strace` and binary versions in the crate. Under x86-64 emulation on an arm64 Mac `strace` records nothing; as a fallback use a native arm64 container, and say that the binary is the arm64 one.
   - `x86-run --calls NAME.strace PROGRAM ARGS`, which writes the same lines from the formal model (`x86-model/x86-run/README.md`). It runs only on native x86-64 Linux 6.7 or later (Landlock on). The converter takes one thread and one process, so a program with more is refused. Each line shows the reply that the guest was given, so a failed call is a bare negative number.
3. Read the calls together and agree on `--keep`, such as `read:0,write:1`. Convert with `port.py convert`. A descriptor number alone can keep calls that are not the program's: when output is closed, the loader's own `read(1, ...)` matches `read:1`. Read the dropped counts in the header of the output, and look at each kept call. Never narrow `--keep` just to get past a refusal: narrow it only with the person's agreement, and list it in the final report. A refused error name on a `write` can be added to `LINUX_ERRNO` by hand. A failed `read` on a kept descriptor is refused, and no `LINUX_ERRNO` entry fixes that.
4. Draft `specs/Lib.antt` with the person, starting from what the claim must not allow (the `rattle` skill's "settle the claim").
5. Write `proofs/Evidence.antt`, one statement per run for `always` and one for `ensures`, and build. Declare `Runs` and `Evidence` with `mod` lines in `proofs/Lib.antt`. If the build refuses a run, the spec or the evidence is wrong, or the program differs from the recording; find which with the person, fix it and build again.
6. Plant a wrong run (edit a copy of a recording, such as one output byte) and confirm that the build refuses it. Check it in as a variant that must not build.
7. Write the Rattle program and prove it, following the `rattle` skill. The plan is that `src/main.rt` stays a stub until then so that the spec and evidence build first, but this is untested and the design lists it as an open risk; if it does not build, check the evidence in a second small crate.
8. Report what was checked: the runs, the filter, what the spec leaves free, and the ways of running the binary that no recording covers. Say that the recordings are evidence about those runs only, and list any `--keep` narrowing that was agreed.

## What the recordings taught

- `strace` outside the model is evidence from the host. A second recording from `x86-run --calls` answers that only for the program as the model runs it.
- `LINUX_ERRNO` in `port.py` has only the errors that `read` and `write` return. It grows by hand when a recording shows another. A descriptor number alone can keep calls that are not the program's, such as the loader's `read(1, ...)` when output is closed.
- The converter refuses more than one process or thread (with `--threads`, kept calls from more than one thread), unfinished calls, a signal the program took (unless `--signals` drops and counts it), a run killed by a signal and a buffer that `strace` cut short. Each is a limit of this skill, not a fault to work around.
