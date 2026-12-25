# The implementation benchmark

What it costs to implement small Linux tools in Rattle, rung by rung (`ladder.tsv`). Rung 1's original, `hello/hello`, is not in the tree: both scripts build it from `hello/hello.c` with `gcc`, in `OUTDIR` or `LOGDIR`.

- `record.sh RUNG OUTDIR` records the original's system calls, as `OUTDIR/RUN.strace` for each run. Rungs 1, 2 and 4 are recorded with `strace`. Rungs 3, 5 and 6 keep `openat`, `close` or every `read`, and under `strace` those include the loader's own, which no Rattle program makes. So they are recorded with `tracer record`, which starts at the program's entry, and printed with `tracer calls`, under `LC_ALL=C`. Convert those three with `--threads`, since each line starts with a thread's id. `TRACER` names the tracer; the default is `bazel-bin/tools/tracer/tracer` in `rattle/`, as for `measure.sh`, and the script stops if it is missing.
- `build.sh LOG TARGET` is the only way the implementing agent builds. It logs each attempt, which is the build-attempts column.
- `measure.sh RUNG CRATE_DIR TARGET LOGDIR` rebuilds the crate clean at dev (no `RUNG.measure` file if that fails), counts lines, builds at O3 whole-program (`TARGET.o3`), checks the program's output and exit status against the original's, times original, dev and O3, and profiles the dev build and the compiler with `tools/tracer`.
- `table.sh LOGDIR` prints the results table from the files in `LOGDIR`, as tab-separated lines, and `table.sh LOGDIR md` as a Markdown table. Cells come from `LOGDIR/RUNG.agent` (`agent_tokens`, `agent_seconds`, `outcome`, written by the dispatching session from the agent's usage report), `RUNG.measure` and the `RUNG.builds` log. A cell with no source is `-`.
- `common.sh` is what `record.sh` and `measure.sh` share: the ladder's row, rung 1's build and the seeded bytes.
- `bench_test.sh` tests the shell parts without Linux, a tracer or Bazel: run `bash bench_test.sh`, or `bazel test //tools/recordings/bench:all` from the `rattle/` folder.

`TARGET` is the crate's Bazel label. The rungs' crates are here, one folder each: `hello`, `cat`, `cat_file`, `wc_l`, `cp`, `ls`. `cat` is rung 2 and also the worked example that the skill names, and `must_not_build.sh` checks that its planted variant is refused.

## Method

The scripts need native x86-64 Linux with GNU tools, `taskset`, `python3`, `gcc`, `strace`, the Rattle compiler and `tools/tracer` (Linux 5.11 or later), and room in `/dev/shm`. Inputs live in `/dev/shm`: empty, 1 MiB and a large file (`BENCH_LARGE_MIB`, default 256), seeded pseudo-random bytes. Speed is the median of five `taskset -c 2` runs, in MB/s, for rungs 2 to 5. Rungs 1 and 6 give the time of 1,000 runs (`ls` on 10,000 empty files). Speed is timed on the proved binary, the profile on the tracer's copy, which no theorem covers.

Figures compare rows. They are not absolute: each rung is one sample, and timing on a virtual or shared machine is noisy. Say which machine the figures come from wherever they are quoted.

`bazel clean` makes the dev rebuild clean (set `CLEAN` to change it, or `BAZEL` to name another `bazel`), so `dev_build_seconds` includes the library crates, and a Bazel disk cache would make it warm. The compiler phases are timed only if `BENCH_COMPILE` holds the compiler's arguments for building the crate with proofs; take them from `bazel build -s TARGET`. Otherwise the column says "skipped". A timed run that fails stops `measure.sh` with a message and no `RUNG.measure` file; a program whose output or status differs leaves a file holding only a `mismatch` line, shown in the table's `note` column.

## Results

`results.tsv` holds one run of the ladder, in `table.sh`'s columns. `build_attempts` counts the builds that were attempts at making the crate pass; a session's deliberate wrong builds, made to see the checker refuse them, are not counted.

| Rung | Program | Session tokens | Session seconds | Builds to pass | Source / spec / proof lines | Clean dev build | Original | Rattle at dev | Rattle at O3 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | `hello` | 211,814 | 331 | 2 | 36 / 39 / 52 | 278 s | 0.944 s per 1,000 runs | 0.638 s | 0.637 s |
| 2 | `cat < FILE` | 146,616 | 173 | 1 | 50 / 55 / 332 | 290 s | 6,883.0 MB/s | 7,669.6 MB/s | 7,669.6 MB/s |
| 3 | `cat FILE` | 265,117 | 819 | 3 | 164 / 161 / 1,233 | 367 s | 6,391.3 MB/s | 6,710.9 MB/s | 6,710.9 MB/s |
| 4 | `wc -l < FILE` | 314,558 | 1,133 | 2 | 99 / 92 / 517 | 602 s | 4,400.6 MB/s | 2,255.8 MB/s | 5,478.3 MB/s |
| 5 | `cp A B` | 253,977 | 820 | 2 | 195 / 217 / 2,077 | 293 s | 2,147.5 MB/s | 2,097.2 MB/s | 2,182.4 MB/s |
| 6 | `ls DIR` | 339,423 | 1,208 | 2 | 244 / 126 / 447 | 285 s | 4.993 s per 1,000 runs | 3.449 s | 3.090 s |

Rungs 3 and 5 were run a second time, after the skill asked for the binary to be profiled before any spec is drafted, and the table has those runs. `results-before-profiling.tsv` keeps the first ones:

| Rung | Program | Session tokens | Session seconds | Builds to pass | Source / spec / proof lines | Recordings kept | Original | Rattle at dev | Rattle at O3 |
|---|---|---|---|---|---|---|---|---|---|
| 3 | `cat FILE`, first run | 398,453 | 1,478 | 5 | 132 / 135 / 721 | 3 | 5,711.4 MB/s | 6,391.3 MB/s | 7,456.5 MB/s |
| 3 | `cat FILE`, profiled | 265,117 | 819 | 3 | 164 / 161 / 1,233 | 8 of 14 | 6,391.3 MB/s | 6,710.9 MB/s | 6,710.9 MB/s |
| 5 | `cp A B`, first run | 466,977 | 1,685 | 2 | 174 / 166 / 1,009 | 3 | 2,130.4 MB/s | 2,147.5 MB/s | 1,959.4 MB/s |
| 5 | `cp A B`, profiled | 253,977 | 820 | 2 | 195 / 217 / 2,077 | 13 of 24 | 2,147.5 MB/s | 2,097.2 MB/s | 2,182.4 MB/s |

The second runs are not cheaper for being profiled. Rung 3's session adapted the first `cp` crate, which was in the tree, and rung 5's adapted the new `cat_file`, so neither was written from nothing as the first runs were. Of rung 3's proof lines 603 are an `Evidence.antt` that a script of the crate writes, and of rung 5's 1,263. A recording is left out of the evidence when it has a failed `openat`, which `tracer record` prints with an empty path, or when the spec could admit it only by a rule that a program failing that way on every input would meet. Each crate's README lists the runs left out, with the reason.

How to read it:

- Each row is one session of Claude Fable 5.2 on one machine: an AMD Ryzen 5 7600 (6 cores, 12 threads) running Ubuntu 22.04 under WSL2, Linux 6.18, with 13 GB of memory. Tokens are as the dispatching harness reported them for the session, and are not a billing figure. Seconds are the session's wall clock, builds included. Rung 2 started from the worked example, rungs 3 and 5 from another rung's crate, and the others from nothing.
- A session's builds used a Bazel disk cache, where a crate builds in 5 to 23 s. The clean dev build has none, and about 280 s of it is the library crates. The rest is the crate: about 5 minutes for `wc_l`, whose proofs carry a count through a loop.
- `cat` runs at the same speed at dev and at O3, since it spends its time in `read`. `wc -l` spends more than half of its time in its own loop, and O3 makes that 2.4 times as fast.
- `rattle/tests/programs/cat` is the same program as rung 2's with a buffer of 4,096 bytes, and copied the same input at 4,129.8 MB/s. Rung 2's 131,072 bytes come from the recordings of the original.
- `hello` starts faster than its original because it is static.
- `cp`'s three speeds are within 4% of each other in the run that the table shows, and in its first run O3 came out 9% slower than dev. One sample each does not order them. The copy's profile has 85 of its 123 ms in `write` and 38 in `read`.
- Rung 6 ran after the skill gained what rung 1 found.

What no recording covers, from the sessions' own reports:

- `hello`: a short or failed write. The spec leaves the write's result free, so it allows a prefix of the text with status 1.
- `cat`: no recording fills the buffer of 131,072 bytes.
- `cat FILE`: a failed `openat`, a failed read, a short write, a closed descriptor 1, a file that is its own output, and a file of more than 131,073 bytes. The one failing run in the evidence is a write to `/dev/full`. The spec still allows a failed open followed by the two closes, which the program does, with no recording behind it. The program writes no message to descriptor 2. With no argument, several, or a path of 4,096 bytes or more, it ends with status 2 and makes no call.
- `wc -l`: a failed read, after which the original prints the count so far and this program prints nothing and ends with status 1; and a count of 2^64 or more.
- `cp`: a failed `openat`, a failed read, a short write, a write error other than `ENOSPC`, and a source of more than 131,073 bytes. Three kept runs have a target that is there, and the program overwrites it as the original does. The program differs from the original where the original looks first with `newfstatat`, which is not among the kept calls: `cp F F` empties F and ends with status 0, where the original refuses; a B that is a directory is refused, where the original copies into it; and an A that is a directory leaves an empty B. The mode is the recorded 0644, which the original takes from the source. That the target's content equals the source's is read off the spec's rules for status 0, and is not a checked theorem about file contents.
- `ls`: `getdents64` is not kept, so the spec does not tie the names written to the directory's. With status 0 it forbids output that is not names in strictly ascending byte order, each followed by a newline, and any other call; it does not forbid a listing that leaves names out or makes them up. That the program reads the directory is shown only by running it. Given a regular file, the original prints its name and this program ends with status 2.
