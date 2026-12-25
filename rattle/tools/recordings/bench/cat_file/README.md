# cat_file

A port of GNU `cat FILE` (one operand, no option) to Rattle, rung 3 of `../ladder.tsv`, made by following `skills/implement-from-profile/SKILL.md`. The crate builds with a verdict (`//tools/recordings/bench/cat_file:cat_file`), and `proofs/Evidence.antt` checks the kept calls of eight recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

GNU coreutils `cat` 8.32, x86-64 (`/bin/cat`, 35,280 bytes, SHA-256 `dd5526c5…3c084c`), from Ubuntu 22.04.3 on Linux 6.18 under WSL2, on an AMD Ryzen 5 7600. It was recorded natively with `runs/record.sh`, which works as `../record.sh 3` does: with `tracer record` and `tracer calls` (`tools/tracer`), not `strace`, under `LC_ALL=C`, in `runs/` and with relative names. So the recordings start at the program's entry, each line starts with a thread's id, and a failed call shows as a bare negative number. They are evidence from the host about a changed copy of the binary, which no theorem covers.

## The profile

The ways of running were taken from `cat --help`: one FILE operand, and `-` for standard input. Each run was made in `runs/`; the inputs are in `runs/in/`, and `full` and `over` are seeded pseudo-random bytes (`random.Random(1)`, as `../common.sh` has them). Fourteen runs were recorded, and every `.strace` file is in `runs/`. Eight are evidence.

The rule for which, given with the task: a recording is evidence unless the converter refuses it, or it has a failed `openat`, or the spec could admit it only with a permissive rule, which is one that a program failing that way on every input would also meet.

### Kept as evidence

| Run | Command | Status | Kept of all calls |
|---|---|---|---|
| `empty` | `cat in/empty` (0 bytes) | 0 | 5 of 14 |
| `one` | `cat in/one` (1 byte) | 0 | 7 of 16 |
| `small` | `cat in/small` (`hello` and a newline) | 0 | 7 of 16 |
| `full` | `cat in/full` (131,072 bytes, which fill the buffer once) | 0 | 7 of 16 |
| `over` | `cat in/over` (131,073 bytes) | 0 | 9 of 18 |
| `devfull` | `cat in/small > /dev/full` | 1 | 5 of 17 |
| `dash` | `cat - < in/small` | 0 | 6 of 15 |
| `pipe` | `cat in/small \| cat` | 0 | 7 of 16 |

`proofs/Runs.antt` is converted from these, and its header has their SHA-256 and what was dropped:

    python3 ../../recordings.py convert runs/{empty,one,small,full,over,devfull,dash,pipe}.strace \
        --threads --keep openat,close,read,write:1 --module Runs --output proofs/Runs.antt

None of the three that might look like special cases needs a permissive rule. `devfull` takes the rule that a write which fails is followed only by the closes of 1 and 2: the failure is Linux's answer to a call, and a program can't choose it. `dash` takes the rule that the argument `-` starts on descriptor 0: it is fixed by the argument and ends with status 0 only after the whole copy. `pipe` has the same kept calls as `small`.

### Recorded but not kept: a failed `openat`

The tracer's line for an `openat` that fails has an empty path: `openat(AT_FDCWD, "", 0x0, 0) = -2`, where `strace` shows that `/bin/cat` sent `in/missing`. The tracer's page does not list this. So such a recording is wrong about what the program sent, and is no evidence.

| Run | Command | Status | What its kept calls show |
|---|---|---|---|
| `missing` | `cat in/missing` (no such file) | 1 | `openat` gives `ENOENT`, then `close(1)`, `close(2)` |
| `unreadable` | `cat in/unreadable` (mode 000, not root) | 1 | `openat` gives `EACCES`, then `close(1)`, `close(2)` |
| `emptyname` | `cat ''` | 1 | `openat` gives `ENOENT`, then `close(1)`, `close(2)` |

`emptyname` did send the empty path, but its line can't be told from the two that didn't. The spec still has the rule that these runs suggest, a failed `openat` followed only by the two closes, and the program follows it. No kept recording checks that rule.

### Recorded but not kept: would need a permissive rule

| Run | Command | Status | What its kept calls show | The rule it would need |
|---|---|---|---|---|
| `closed` | `cat in/small >&-` | 1 | no `openat`; `close(1)` fails, `close(2)` | `refused`: with no call made, go straight to the two closes and status 1 |
| `same` | `cat scratch >> scratch` (a copy of `in/small`) | 1 | `openat` gives 3, `close(3)`, `close(1)`, `close(2)` | `left`: close the open file before any read, then the two closes and status 1 |

GNU cat decides both by `newfstatat`, which the filter drops, so the kept calls show no cause for the failure. A program that took either way on every input would meet a spec with that rule. The spec has neither rule, and the program can't take either way.

### Refused by the converter

| Run | Command | Status | The converter's message |
|---|---|---|---|
| `dir` | `cat in/dir` (a directory) | 1 | `recordings: failed read on kept descriptor not supported yet: read(3, "", 131072) = -21` |

It shows `openat` giving 3, the failed `read`, then `close(3)`, `close(1)`, `close(2)`. The spec and the program follow that, with nothing to check them against.

## The filter

`--keep openat,close,read,write:1 --threads`: `openat`, `close` and `read` on every descriptor, and `write` on descriptor 1. It was given with the task and was not narrowed. Dropped in every kept run: `brk` 2, `getrandom` 1, `exit_group` 1, `newfstatat` 2, `fadvise64` 1, `mmap` 1, and `munmap` 1 (not in `devfull`). In `devfull`, also the 4 `write` calls on descriptor 2 that print the message.

The spec and the program have no `newfstatat` and no write to descriptor 2.

## The spec

`specs/Lib.antt`. What it must not allow, from the ladder: output that is not exactly the content of the file named by the argument, in order. `Reaches file calls state` says that the calls, in order, are just these:

1. If the argument is not `-`: `openat(AT_FDCWD, FILE, flags, 0)` with `flags` 0 or 0x100 (O_RDONLY, with or without O_NOCTTY). If it fails, step 4 follows. If the argument is `-`, descriptor 0 is read, and there is no `openat`.
2. Any number of rounds: one `read` of that descriptor with a size above 0, and then `write`s to descriptor 1. Each write sends just the bytes that the read gave and no write has taken, and the next read comes only when none are left. A write that fails is followed by step 4, and the file is left open.
3. After a read of 0 bytes, or a read that fails: `close` of the descriptor that was read.
4. `close(1)`, then `close(2)`.

`Exits` says that the status is 0 if a read gave 0 bytes when nothing was waiting and no call failed, the closes included, and 1 otherwise. So status 1 comes only after a call that failed. `main` claims `Copies` after each call and `Ends` at the end, for the file that `operand` takes from the arguments: just one after the program's name. With other arguments it makes no call and ends with 2. `proofs/Guarantee.antt` states the whole claim of the verdict.

So with status 0, the bytes written to descriptor 1 are those that the reads gave, in order, up to a read of 0 bytes; and with any status they are a start of them.

## What the spec leaves free

- The size of each read, if it is above 0. The program asks for 131,072, as every recording does.
- How many bytes a write takes. A short write is followed by one of the rest. No recording has one.
- The `openat` flags, 0 or 0x100. The original sends 0, and the library's `openat` needs O_NOCTTY.
- The descriptor numbers that `openat` gives.
- With status 2 and no call, it may refuse any arguments. This program does so only for those below.
- Whether it ends. (A call that is not `openat`, `read`, `write` or `close` is not left free: the claim is about all of the program's calls.)
- That the file's content is what the reads gave is Linux's part. The spec says nothing of files.

## Not covered by any kept recording

- A failed `openat`, in any form: that it sends the argument's path, and that only the two closes follow.
- A read that fails, and the close of the file after it.
- A short write, a close that fails, and an interrupted call.
- Descriptor 1 closed, and a file that is its own output: the original's two early exits, which the spec forbids.
- A file larger than 131,073 bytes, a FIFO, a terminal or a device as FILE, an absolute path, and a path of 4,096 bytes or more.
- Output to a pipe whose reader has gone (`SIGPIPE`).
- No operand, several, `--` before the operand, and every option: these are not `cat FILE`.

## How the program differs from the original

- It writes no message to descriptor 2. The original's are dropped by the filter.
- `closed`: the original looks at descriptor 1 first and opens nothing. This program opens the file (as descriptor 1, the lowest free), fails to write, closes 1 and 2, and ends with 1 as the original does.
- `same`: the original sees that the file is its own output and reads nothing. This program doesn't look, so `cat F >> F` on a file that is not empty goes on reading what it appends until the disk is full or it is stopped. Don't run it so.
- It opens with O_NOCTTY.
- With no operand, or several, or a path of 4,096 bytes or more, it makes no call and ends with 2. The original reads standard input, copies each file, or fails with `ENAMETOOLONG` and status 1.
- Rattle's runtime ignores `SIGPIPE`, so a write to a closed pipe fails with `EPIPE` and the status is 1, where the original is killed by the signal.
- It makes none of the dropped calls (`newfstatat`, `fadvise64`, `mmap`), and Rattle's runtime makes a few of its own before `main`, which no theorem and no recording is about.

Seen by running the built program, and not a theorem: its output and status were the original's on `empty`, `one`, `small`, `full` and `over`; its status was the original's on `missing`, `emptyname`, `dir`, `devfull`, `closed` and `dash`; and under `strace` its kept calls on `small`, `devfull` and `dir` were the original's, but for the `openat` flag.

## Checks

- `bash ../build.sh LOG //tools/recordings/bench/cat_file:cat_file` builds with a verdict, and checks `Evidence.antt`.
- `planted/` is this crate with one byte of `small`'s write changed in `proofs/Runs.antt` (104 to 105). Its build fails, at `proofs/Evidence.antt` (the `sent` of `small-3`), over `Runs.small-calls`.
- `bazel test //tools/recordings/bench/cat_file/...` runs the program with the argument `-` on its own source, at each optimization level.

`proofs/Evidence.antt` is written by `runs/evidence.py runs`, which walks each kept recording's calls through the spec's rules; the build checks what it wrote.
