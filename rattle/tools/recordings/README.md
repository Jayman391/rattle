# recordings

`recordings.py` turns recordings of a small Linux tool into AnTT evidence that a Rattle crate's IO spec admits them. A recording is a file of system calls, written by `strace -xx`, by `x86-run --calls` or by `tracer record` and `tracer calls`. An `openat` line of `x86-run --calls` is not accepted: it shows the directory and the flags as decimal numbers, so keep `openat` only from the other two. The skill `skills/implement-from-profile/SKILL.md` says how to use it in a session. Python 3, standard library only.

    python3 recordings.py convert RUN.strace... --keep read:0,write:1 --module Runs --output proofs/Runs.antt

`--keep` lists the calls that count as behaviour, each as `name` or `name:descriptor`. Every other call is dropped. The output is one AnTT module: for each input file, with stem `NAME`, `NAME-calls : List Exchange` and `NAME-status : ℕ`. It starts with a comment that names each source file and its SHA-256, the `--keep` list and the number of dropped calls by name, and `coverage: KEPT of TOTAL calls` per run (signals are not calls), so that a reviewer sees what was left out. Stems must match `[a-z][a-z0-9-]*`, and a file's name may hold only letters, digits, `.`, `_` and `-`, since it goes into that comment.

`read`, `write`, `openat` and `close` can be kept. `openat` is kept only as `openat(AT_FDCWD, "…", FLAGS[, MODE])` with the path as hex bytes (`strace -xx`) and the flags by name from a table of x86-64 `O_*` names; its exchange has `arguments = [ 0xffffff9c, flags, mode ]` and `sent = [ path and a zero byte ]`, as `specs.fs.IsOpenWith` says, and `mode` is 0 unless the flags have `O_CREAT` or `O_TMPFILE`, whatever the line shows. `close`'s is `arguments = [ descriptor ]`. With `:FD`, an `openat` is matched by the descriptor it returned (a failed one is dropped) and a `close` by its argument. A failed call is `negsuc (e - 1)` for error number `e`. A recording may show it as the error's name (`= -1 EPIPE (Broken pipe)`, with the name in `LINUX_ERRNO`) or, as `x86-run --calls` does, as a bare negative result (`= -32`). A failed `read` on a kept descriptor is not supported yet.

It refuses, with a message and status 1:

- a run with more than one process or thread, unless `--threads` is given (below)
- a recording whose lines have no process number and in which `fork`, `vfork`, `clone` or `clone3` succeeded, with or without `--threads`: the child's calls are not in it ("record with strace -f and convert with --threads")
- an unfinished or resumed call
- a run killed by a signal
- a signal that the program took and survived, unless `--signals` is given (below)
- a buffer that `strace` cut short (`...`), or one whose length is not the call's size or result
- a kept call that is not `read`, `write`, `openat` or `close`
- an `openat` whose directory is not `AT_FDCWD`, whose path is cut short (`...`) or holds a zero byte, or with a flag that is not in the table (the message names it)
- an error name that is not in `LINUX_ERRNO`
- a failed `read` on a kept descriptor ("failed read on kept descriptor not supported yet")
- a `read`, `write` or `close` on a negative descriptor, when `--keep` names that call for any descriptor: `tracer calls` prints a bad descriptor so ("cannot parse")
- a `--keep` item whose name is not one of those four, or whose descriptor is not a number ("bad --keep item")
- a file stem that is not a valid run name ("bad run name"), a file name with other characters ("bad file name"), a `--module` that is not a name or names joined by dots ("bad --module name"), or two inputs with the same stem ("two input files have the same name")
- a run with no exit line ("no exit line"), a line of the first thread after its exit line ("line after the exit line"), or a line it does not recognise
- a first thread's exit line whose status differs from that of an `exit_group` call in the process

With `--threads` it takes a `strace -f` recording, in which each line starts with a process number, when every kept call comes from one thread. Java needs this, since it runs `main` on a second thread. The status is that of the process `strace` was given: its first thread's exit line, on which `strace` prints the status of the whole process. Where that thread has no exit line, as in a tracer recording when another thread ends the process, it is the status of the first `exit_group` call by a thread of the process. A plain `exit` ends one thread, so it gives the status only when it is the first thread's and the last line of the process. A dropped call that another thread's line split in two is counted once; a split kept call, or kept calls from two threads, is refused. So is a kept call from a child of `fork` or `vfork`, which is another process: only a `clone` with `CLONE_THREAD` makes a thread. `strace` prints that flag by name. `tracer calls` prints `clone`'s flags as a number, in which the converter looks for the bit `0x10000`. It does not print `clone3`'s flags, which glibc 2.34 and later use for `pthread_create`; there the converter goes by what the tracer does show, which is a call that makes a process a second time, in the child with the result 0. So the new id of a tracer's `clone3` is a thread unless that id has such a line. The header comment records the option.

`tracer record` is a third source, beside `strace` and `x86-run --calls`. It makes a copy of the program that writes its calls to a file as it runs, and `tracer calls` prints the file. Each line starts with a thread's id, so convert it with `--threads`:

    tracer record /bin/cat copy "$PWD/small.calls"
    chmod +x copy
    ./copy < small.in
    tracer calls small.calls > small.strace
    python3 recordings.py convert small.strace --threads --keep read:0,write:1 --module Runs --output proofs/Runs.antt

It needs x86-64 Linux 5.11 or later, and no `strace`. Like `x86-run --calls` it shows a failed call as a bare negative result. It shows the flags of an `openat` as one number, which the converter takes. It has none of the loader's calls, which start before the program does, and none of a program that the recorded one starts. [The tracer's page](../tracer/README.md#recording-a-programs-calls) has the rest of what it leaves out.

With `--signals` it drops a line for a signal that the program took and survived, such as `--- SIGSEGV {...} ---` (a Java runtime takes one as it starts), and counts it in the header as `(signal)`. A run that a signal killed is still refused. A signal's effect on the program is then no part of the evidence.

## Tests

    python3 -m unittest                  # in this folder; no Bazel
    bazel test //tools/recordings:all    # from the rattle/ folder, runs the same tests
    sh bench/must_not_build.sh           # a recording with one byte changed must be refused
    bash bench/bench_test.sh             # the benchmark's scripts; or bazel test //tools/recordings/bench:all

The worked example is `bench/cat`, which is also rung 2 of the benchmark. Its crate was built, and its theorem checked, on x86-64 Linux. `must_not_build.sh` needs Bazel. It builds `bench/cat/planted`, which is `cat` with one byte of the `small` run's write changed, and passes only if the build fails with status 1 and its output names `Evidence.antt` and then `Runs.small-calls`, the planted run.

`x86-model/x86-run/calls_check.sh` checks that `x86-run --calls` and `strace` give the same converted module for `cat`. It needs native x86-64 Linux 6.7 or later, `strace` and `lake`; run it from `x86-model/x86-run`:

    sh calls_check.sh

It changes to its own folder and builds the runner first. It records `cat` with both, and prints `ok` on success; on a mismatch it prints `differs: NAME` and the diff. It also checks that a threaded program is refused by the converter and that an unwritable `--calls` file gives the message "cannot write the calls to".

`tools/tracer/tests/record_check.sh TRACER recordings.py` checks the same for `tracer record` and `strace`, that a shell's signal handler, child processes and threads write what `strace` sees, and that the converter takes the threads' recording with `--threads`. It needs native x86-64 Linux 5.11 or later, `strace` and `gcc`, and prints a `RESULT:` line for each of its four cases.
