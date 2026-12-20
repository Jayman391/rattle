# port

`port.py` turns recordings of a small Linux tool into AnTT evidence that a Rattle crate's IO spec admits them. A recording is a file of system calls, written by `strace -xx` or by `x86-run --calls`. The skill `skills/port/SKILL.md` says how to use it in a session. Python 3, standard library only.

    python3 port.py convert RUN.strace... --keep read:0,write:1 --module Runs --output proofs/Runs.antt

`--keep` lists the calls that count as behaviour, each as `name` or `name:descriptor`. Every other call is dropped. The output is one AnTT module: for each input file, with stem `NAME`, `NAME-calls : List Exchange` and `NAME-status : ℕ`. It starts with a comment that names each source file and its SHA-256, the `--keep` list and the number of dropped calls by name, so that a reviewer sees what was left out. Stems must match `[a-z][a-z0-9-]*`.

Only `read` and `write` can be kept. A failed call is `negsuc (e - 1)` for error number `e`. A recording may show it as the error's name (`= -1 EPIPE (Broken pipe)`, with the name in `LINUX_ERRNO`) or, as `x86-run --calls` does, as a bare negative result (`= -32`). A failed `read` on a kept descriptor is not supported yet.

It refuses, with a message and status 1:

- a run with more than one process or thread, unless `--threads` is given (below)
- an unfinished or resumed call
- a run killed by a signal
- a signal that the program took and survived, unless `--signals` is given (below)
- a buffer that `strace` cut short (`...`), or one whose length is not the call's size or result
- a kept call that is not `read` or `write`
- an error name that is not in `LINUX_ERRNO`
- a failed `read` on a kept descriptor ("failed read on kept descriptor not supported yet")
- a `--keep` item whose descriptor is not a number ("bad --keep item")
- a file stem that is not a valid run name ("bad run name"), or two inputs with the same stem ("two input files have the same name")
- a run with no exit line ("no exit line"), or a line it does not recognise

With `--threads` it takes a `strace -f` recording, in which each line starts with a process number, when every kept call comes from one thread. Java needs this, since it runs `main` on a second thread. The status is that of the process `strace` was given. A dropped call that another thread's line split in two is counted once; a split kept call, or kept calls from two threads, is refused. So is a kept call from a child of `fork` or `vfork`, which is another process: only a `clone` with `CLONE_THREAD` makes a thread. The header comment records the option.

With `--signals` it drops a line for a signal that the program took and survived, such as `--- SIGSEGV {...} ---` (a Java runtime takes one as it starts), and counts it in the header as `(signal)`. A run that a signal killed is still refused. A signal's effect on the program is then no part of the evidence.

## Tests

    python3 -m unittest                  # in this folder; no Bazel
    bazel test //tools/port/...          # from the rattle/ folder, runs the same tests
    sh example/must_not_build.sh         # a recording with one byte changed must be refused

`must_not_build.sh` needs Bazel and the `cat_planted` crate, which does not exist yet.

`x86-model/x86-run/calls_check.sh` checks that `x86-run --calls` and `strace` give the same converted module for `cat`. It needs native x86-64 Linux 6.7 or later, `strace` and `lake`; run it from `x86-model/x86-run`:

    sh calls_check.sh

It changes to its own folder and builds the runner first. It records `cat` with both, and prints `ok` on success; on a mismatch it prints `differs: NAME` and the diff. It also checks that a threaded program is refused by the converter and that an unwritable `--calls` file gives the message "cannot write the calls to".
