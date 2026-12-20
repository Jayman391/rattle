# cp

A port of GNU `cp A B` to Rattle, rung 5 of `../ladder.tsv`, made by following `skills/implement-from-profile/SKILL.md`. The crate builds with a verdict (`//tools/recordings/bench/cp:cp`), and `proofs/Evidence.antt` checks the kept calls of the three recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

GNU coreutils `cp` 8.32, x86-64 (`/bin/cp`, 141,824 bytes), from Ubuntu 22.04.3 on Linux 6.18 under WSL2. It was recorded natively with `../record.sh 5`, which uses `tracer record` and `tracer calls`, not `strace`. So the recordings start at the program's entry, each line starts with a thread's id, and a failed call would show as a bare negative number. They are evidence from the host about a changed copy of the binary, which no theorem covers.

## The runs

`runs/` was the working directory, and `copy` did not exist before each run:

- `empty`: `cp in/empty copy`, an empty file
- `small`: `cp in/small copy`, the six bytes `hello` and a newline
- `big`: `cp in/big copy`, 300,000 seeded pseudo-random bytes, which take reads of 131,072, 131,072 and 37,856 bytes

The inputs are in `runs/in/`. Each run exited with 0. `proofs/Runs.antt` is converted from the recordings, and its header has their SHA-256:

    python3 ../../recordings.py convert runs/empty.strace runs/small.strace runs/big.strace --threads \
        --keep openat,close,read,write --module Runs --output proofs/Runs.antt

## The filter

`--keep openat,close,read,write --threads`, on every descriptor. The header of `proofs/Runs.antt` counts what was dropped, the same in each run: `newfstatat` 5, and one each of `geteuid`, `fadvise64`, `mmap`, `munmap`, `lseek` and `exit_group`. Kept are 8 of 19 calls (`empty`), 10 of 21 (`small`) and 14 of 25 (`big`). The filter was given with the task and was not narrowed.

The dropped `newfstatat` calls are how GNU cp learns that B doesn't exist and what A's mode is. The spec and the program have no such call.

## The spec

`specs/Lib.antt`. `Reaches source target calls state` says that the calls, in order, are just these:

1. `openat(AT_FDCWD, A, flags, 0)` with `flags` 0 or 0x100 (O_RDONLY, with or without O_NOCTTY). If it fails, nothing follows.
2. `openat(AT_FDCWD, B, flags, 0644)` with `flags` 0xc1 or 0x1c1 (O_WRONLY, O_CREAT and O_EXCL, with or without O_NOCTTY). If it fails, only the close of A follows.
3. Any number of rounds: one `read` of A's descriptor with a size above 0, and then `write`s to B's descriptor. Each write sends just the bytes that the read gave and no write has taken, and the next read comes only when none are left.
4. After a read of 0 bytes, or a read or write that fails: `close` of B's descriptor, then `close` of A's.
5. Then any number of `close` calls on descriptors 0, 1 and 2.

`Exits` says that the status is 0 if a read gave 0 bytes when nothing was waiting and no call failed, and 1 if a call failed. `main` claims `Copies` after each call and `Ends` at the end, for the paths that `operands` takes from the arguments: just two after the program's name, each sent with its zero byte. With other arguments it makes no call. `proofs/Guarantee.antt` states the whole claim of the verdict.

## Decisions made without a person

- O_NOCTTY is allowed on both opens. `linux::openat` requires it, and GNU cp doesn't set it. It matters only if a path names a terminal.
- B must be made new (O_EXCL), since B didn't exist in any recording. GNU cp gives an existing B other flags, which no run shows. The program exits with 1 if B exists.
- The mode of B is fixed at 0644, the value in the recordings. GNU cp takes it from A's mode, by a dropped call.
- The closes of descriptors 0, 1 and 2 are allowed and not required. GNU cp makes them, and the program doesn't.
- The size of a read is not fixed. The recordings and the program use 131072.
- `Ends` lets the program refuse any arguments, with status 1 and no call. The program does so unless it has just two operands, each a path of fewer than 4096 bytes with no zero byte.
- A failed `close` is a failure of the copy, with status 1. No recording has a failed call.
- No message is written. The spec allows no write but to B's descriptor, and GNU cp's messages on standard error are in no recording.

## What was checked

- `bench/build.sh` on `//tools/recordings/bench/cp:cp` exits with 0: the theorem and the verdict are checked, with no `proved = False`, `unproved` or axiom.
- `proofs/Evidence.antt` gives, for each run, a derivation of `Reaches` for every prefix of its kept calls (`NAME-always`), and `Ends` for its status and all its kept calls (`NAME-ends`). The arguments are written there from the command above, since a recording doesn't hold them.
- `planted/` is this crate with one byte of the `small` run's write changed. It must not build, and it doesn't: the checker refuses `Evidence.antt` at `small-4`, where `111` is expected and `112` found. Its target is `manual`.
- The built program and `/bin/cp` were each run as `PROGRAM in/NAME out` on the three inputs, with `out` absent: the same status, 0, and the same bytes in `out`, which are the input's.

## Not covered

- That B's content is A's is read off the rules above, and is not a theorem about files: the claim is about the calls. It assumes that nothing else changes A or B meanwhile.
- After a failure B may be left with a start of A's content, as GNU cp leaves it.
- Any run that fails. No recording has a failed call, so the failure half of the spec is checked against no run.
- An existing B, a directory as B, more than two operands, options, A and B the same file, special files, and a mode of A other than 0644. GNU cp handles each, and the program refuses or differs.
- A write that takes 0 bytes. The program would write again, and nothing says that it ends.
- The other calls of each program. GNU cp's dropped calls are listed above. The Rattle program's runtime makes `sysinfo`, `getrlimit`, `rt_sigprocmask`, `rt_sigaction`, `mmap` and `madvise` before `main`, and `exit_group` after.
