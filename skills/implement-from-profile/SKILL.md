---
name: implement-from-profile
description: Implement an existing Linux binary in Rattle, with a spec checked against recorded runs of the original. Use when asked to rewrite a small command-line tool (one process, standard input and output) in Rattle and prove it.
license: Apache-2.0
---

# Implementing a binary in Rattle

The implementation is an ordinary Rattle crate. The proof covers "the rewrite meets the spec". "The spec matches the old binary" is only evidence: each recorded run of the binary is checked against the draft spec by AnTT, through `rattle/tools/recordings/recordings.py`. For the tool, see `rattle/tools/recordings/README.md`. The worked example is `rattle/tools/recordings/bench/cat`. For Rattle and AnTT, use the `rattle` and `antt` skills, which this page does not repeat.

Recordings are evidence about the runs recorded, and nothing more. A passing build does not show that the implementation equals the original binary.

Never end a session with a passing proof of a spec that no recorded run was checked against. Whatever the filter leaves out must be listed where a reviewer sees it.

## Steps

1. Confirm the binary is in scope: Linux, one process whose kept calls all come from one thread (a runtime's other threads need `strace -f` and the converter's `--threads`), no sockets, signals only as the converter's `--signals` describes, and files only through `openat` and `close` as the converter keeps them. If not, say so and stop.
2. Record runs, choosing the inputs with the person: empty input, a small one, and a failure that still makes a call, such as output to `/dev/full`. Keep runs short. A buffer's size is read off the size argument of a call, not shown by a long run. Sources:
   - `strace -xx -s SIZE -o NAME.strace -- PROGRAM ARGS`, with `SIZE` at least the largest buffer. Record on native x86-64 Linux, and say which machine, `strace` and binary versions in the crate. Under x86-64 emulation on an arm64 Mac `strace` records nothing; as a fallback use a native arm64 container, and say that the binary is the arm64 one.
   - `x86-run --calls NAME.strace PROGRAM ARGS`, which writes the same lines from the formal model (`x86-model/x86-run/README.md`). It runs only on native x86-64 Linux 6.7 or later (Landlock on). A program with more than one thread or process is refused. Each line shows the reply that the guest was given, so a failed call is a bare negative number. Its `openat` lines are not accepted by the converter, so use it when only `read`, `write` and `close` are kept. This source is tested: on x86-64 Linux the kept calls of the built `cat` on the model were identical to `strace`'s for the empty and small inputs.
   - `tracer record PROGRAM COPY CALLS`, then `chmod +x COPY`, then run `COPY` in the program's place, then `tracer calls CALLS > NAME.strace` (`rattle/tools/tracer/README.md`, "Recording a program's calls"). It needs native x86-64 Linux 5.11 or later and no `strace`. Each line starts with a thread's id, so convert with `--threads`. It has the calls from the program's entry on, so none of the loader's, and none of a program that this one starts with `execve`. A failed call is a bare negative number. A copy that ends with status 120, 121 or 122 ended for the recorder's own reasons, which that page lists: don't use that run.
3. Read the calls together and agree on `--keep`, such as `read:0,write:1`. Convert with `recordings.py convert`. A descriptor number alone can keep calls that are not the program's: when output is closed, the loader's own `read(1, ...)` matches `read:1`. Read the dropped counts in the header of the output, and look at each kept call. Never narrow `--keep` just to get past a refusal: narrow it only with the person's agreement, and list it in the final report. A refused error name on a `write` can be added to `LINUX_ERRNO` by hand. A failed `read` on a kept descriptor is refused, and no `LINUX_ERRNO` entry fixes that.
4. Draft `specs/Lib.antt` with the person, starting from what the claim must not allow ("Settle the claim" in `skills/rattle/references/large.md`).
5. Write `proofs/Evidence.antt`, one statement per run for `always` and one for `ensures`, and build. Declare `Runs` and `Evidence` with `mod` lines in `proofs/Lib.antt`. If the build refuses a run, the spec or the evidence is wrong, or the program differs from the recording; find which with the person, fix it and build again.
6. Plant a wrong run (edit a copy of a recording, such as one output byte) and confirm that the build refuses it. Check it in as a variant that must not build: a second package, `planted/` in the crate's folder, with its own `proofs/Runs.antt`, taking the rest of the crate by label (`exports_files` in the crate's `BUILD.bazel`), as `bench/cat/planted` does for `bench/cat`. `bench/must_not_build.sh` checks that its build fails for that reason.
7. Write the Rattle program and prove it, following the `rattle` skill. The evidence is checked in the same crate, when the crate builds: `bench/cat` holds `Runs` and `Evidence` beside the program's proofs, and one build checks both.
8. Report what was checked: the runs, the filter, what the spec leaves free, and the ways of running the binary that no recording covers. Say that the recordings are evidence about those runs only, and list any `--keep` narrowing that was agreed.

## What the recordings taught

- `strace` outside the model is evidence from the host. A second recording from `x86-run --calls` answers that only for the program as the model runs it.
- `tracer record` is evidence from the host too, about a changed copy of the binary, and no theorem covers the copy.
- `LINUX_ERRNO` in `recordings.py` has only the errors that the kept calls have returned in recordings so far. It grows by hand when a recording shows another.
- `main`'s `returns` goal is the one that the automatic tactic leaves open, because `main`'s `ensures` speaks of every call in the log. It takes two more arguments than the checker's suggestion shows, and the fact that it needs is behind `.io`: `main-returns known _ ends = rw (only_own ends) (record { plain = tt; io = known.CALLEE.ensures.io })`, with `only_own` from `Rattle.std.specs.Lemmas.Claims`. `rattle/tests/programs/inputs/echo/proofs/Lib.antt` has one in full.
- A spec that gives the status as a function of the call's result leaves less to prove by hand than one that lists the cases.
- The converter refuses what it cannot represent; `rattle/tools/recordings/README.md` has the list. Each refusal is a limit of this skill, not a fault to work around.
