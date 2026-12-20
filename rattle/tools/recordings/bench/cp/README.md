# cp

A port of GNU `cp A B` (two operands, no option) to Rattle, rung 5 of `../ladder.tsv`, made by following `skills/implement-from-profile/SKILL.md`. The crate builds with a verdict (`//tools/recordings/bench/cp:cp`), and `proofs/Evidence.antt` checks the kept calls of thirteen recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

GNU coreutils `cp` 8.32, x86-64 (`/bin/cp`, 141,824 bytes, SHA-256 `5cbd6e8d…f430b94c`), from Ubuntu 22.04.3 on Linux 6.18 under WSL2, on an AMD Ryzen 5 7600. It was recorded natively with `runs/record.sh`, which works as `../record.sh 5` does: with `tracer record` and `tracer calls` (`tools/tracer`), not `strace`, under `LC_ALL=C`, in `runs/` and with relative names, by a user who is not root. So the recordings start at the program's entry, each line starts with a thread's id, and a failed call shows as a bare negative number. They are evidence from the host about a changed copy of the binary, which no theorem covers.

## The profile

The ways of running were taken from `cp --help`: `cp SOURCE DEST` and, when DEST is a directory, `cp SOURCE DIRECTORY`. Each run was made in `runs/`; the inputs are in `runs/in/`, and `full` and `over` are seeded pseudo-random bytes (`random.Random(1)`, as `../common.sh` has them). `copy` is the target, which the script removes or sets up before each run. Twenty-four runs were recorded, and every `.strace` is in `runs/`. The converter accepted all of them, with `--keep openat,close,read,write --threads`.

Which of them are evidence was ruled with the task. A recording that the converter accepts is evidence, unless (1) it has a failed `openat`, or (2) the spec could admit it only by a rule that a program failing that way on every input would also meet.

### Kept: thirteen runs, all in `proofs/Runs.antt` and `proofs/Evidence.antt`

| Run | Command | Status | Kept of all calls |
|---|---|---|---|
| `empty` | `cp in/empty copy` (0 bytes, no target) | 0 | 8 of 19 |
| `one` | `cp in/one copy` (1 byte) | 0 | 10 of 21 |
| `small` | `cp in/small copy` (`hello` and a newline) | 0 | 10 of 21 |
| `full` | `cp in/full copy` (131,072 bytes, which fill the buffer once) | 0 | 10 of 21 |
| `over` | `cp in/over copy` (131,073 bytes) | 0 | 12 of 23 |
| `exist` | `cp in/one copy`, `copy` there with 6 bytes | 0 | 10 of 21 |
| `existlong` | `cp in/small copy`, `copy` there with 16 bytes, more than the source | 0 | 10 of 21 |
| `existempty` | `cp in/empty copy`, `copy` there with 16 bytes | 0 | 8 of 19 |
| `tgtdir` | `cp in/small in/dir` (a directory) | 0 | 10 of 21 |
| `tgtdirexist` | `cp in/small in/dir`, `in/dir/small` there with 16 bytes | 0 | 10 of 21 |
| `devnull` | `cp in/small /dev/null` | 0 | 10 of 21 |
| `devfullempty` | `cp in/empty /dev/full` | 0 | 8 of 19 |
| `devfull` | `cp in/small /dev/full` (the write fails, ENOSPC) | 1 | 13 of 24 |

    python3 ../../recordings.py convert runs/{empty,one,small,full,over,exist,existlong,existempty,tgtdir,tgtdirexist,devnull,devfullempty,devfull}.strace \
        --threads --keep openat,close,read,write --module Runs --output proofs/Runs.antt
    python3 runs/evidence.py runs > proofs/Evidence.antt

`record.sh` checks after each successful run that the original left the target with the source's content (`cmp`), so in `exist`, `existlong`, `existempty` and `tgtdirexist` the 6 or 16 bytes that were there are gone.

`tgtdir` and `tgtdirexist` are checked as runs of `cp in/small in/dir/small`: that is the path that their second `openat` sends, and `Evidence.antt` has to give the spec the operand that the opens show. They are evidence about a target that is a file in a directory, and no evidence that a directory as B is handled.

### Recorded but not kept, by rule 1: a failed `openat`

The tracer prints an `openat` that fails with an empty path (`openat(AT_FDCWD, "", 0xc1, 0644) = -17`) whatever path was sent, so these recordings are wrong about what the program sent.

| Run | Command | Status | The failed open |
|---|---|---|---|
| `unreadable` | `cp in/unreadable copy` (source of mode 000) | 1 | the source's, EACCES (-13) |
| `unwritable` | `cp in/small copy`, `copy` there with mode 000 | 1 | the target's with O_TRUNC, EACCES |
| `readonly` | `cp in/small copy`, `copy` there with mode 444 | 1 | the target's with O_TRUNC, EACCES |
| `nodir` | `cp in/small in/nodir/copy` (no such directory) | 1 | the target's with O_CREAT and O_EXCL, ENOENT (-2) |
| `dangling` | `cp in/small copy`, `copy` a link to no file | 1 | the target's with O_CREAT and O_EXCL, EEXIST (-17) |

Read as they stand, and not checked: after a failed open of the source, only `close(0)`, `close(1)`, `close(2)`; after a failed open of the target, `close` of the source and then those three.

### Recorded but not kept, by rule 2: only a permissive rule would admit it

| Run | Command | Status | Kept calls | The rule it would have needed |
|---|---|---|---|---|
| `missing` | `cp in/missing copy` | 1 | `close(0)`, `close(1)`, `close(2)` | "no call but the three closes, and status 1" |
| `srcdir` | `cp in/dir copy` (source a directory) | 1 | the same | the same |
| `emptyname` | `cp '' copy` | 1 | the same | the same |
| `same` | `cp copy copy` | 1 | the same | the same |
| `samelink` | `cp in/small copy`, `copy` a link to `in/small` | 1 | the same | the same |
| `closed` | `cp in/small copy >&- 2>&-` | 0 | below | "after an open, close its descriptor and go on with any other" |

GNU cp decides the first five with `newfstatat`, which the filter drops, and then opens nothing. A program that made no call but the three closes and ended with 1 on every input would meet a spec with that rule.

In `closed`, descriptors 1 and 2 are closed, so each `openat` gives 1, and GNU cp moves it to 3 or 4 with `fcntl`, which the filter drops, and closes 1. The kept calls then read descriptor 3 and write descriptor 4, which no kept call opened. A rule that admits this lets a program close what it opened and copy from any other descriptor, on every input. (This is this session's reading of rule 2: the run succeeds, so it is not a rule about failing.) The recording also shows `close(1)` and `close(2)` failing with EBADF and status 0.

### Refused by the converter

None.

### Left out of the profile

Every option; one operand, or more than two; `-` or `--` as an operand; a source that is a link, a FIFO, a device or a terminal; a source with holes; a target that is a FIFO or a terminal; a full disk other than `/dev/full`; an interrupted call; and runs as root. They are not `cp A B` of regular files, or could not be set up here without more rights.

## The filter

`--keep openat,close,read,write --threads`: all four calls on every descriptor. It was given with the task and was not narrowed. Dropped in every kept run: `newfstatat` 5, `fadvise64` 1, `mmap` 1, `munmap` 1, `lseek` 1, `geteuid` 1, `exit_group` 1. `proofs/Runs.antt`'s header has the counts and each recording's SHA-256.

The dropped `newfstatat` calls are how GNU cp learns whether the target is there (and so which flags to open it with), whether it is a directory, the source's mode, and whether the two are one file. The spec and the program have none of that.

## The spec

`specs/Lib.antt`. What it must not allow, from the ladder: a B whose content differs from A, or writes to any file other than B; and, for this run of the benchmark, an existing B must end with A's content. `Reaches source target calls state` says that the calls, in order, are just these:

1. `openat(AT_FDCWD, A, flags, 0)` with `flags` 0 or 0x100 (O_RDONLY, with or without O_NOCTTY). If it fails, step 6 follows.
2. The target is opened, in one of two ways:
   - `openat(AT_FDCWD, B, 0xc1 or 0x1c1, 0644)` (O_WRONLY, O_CREAT, O_EXCL), which makes a new file. If it fails, then `openat(AT_FDCWD, B, 0x201 or 0x301, 0)` (O_WRONLY, O_TRUNC), which cuts a file that is there to no bytes. If that fails too, step 5 follows.
   - `openat(AT_FDCWD, B, 0x201 or 0x301, 0)` at once, as GNU cp does when it has seen that B is there. This way is allowed only if the open gives a descriptor.
3. Any number of rounds: one `read` of the source's descriptor with a size above 0, and then `write`s to the target's descriptor. Each write sends just the bytes that the read gave and no write has taken, and the next read comes only when none are left.
4. After a read of 0 bytes, a read that fails or a write that fails: `close` of the target. Between a failed read or write and that close there may be writes to descriptor 2, of any bytes.
5. `close` of the source.
6. `close(0)`, `close(1)`, `close(2)`.

`Exits` says that the status is 0 if a read gave 0 bytes when nothing was waiting and the closes of the target and of the source did not fail, and 1 otherwise. What the last three closes answer does not change it. `main` claims `Copies` after each call and `Ends` at the end, for the two arguments after the program's name. With other arguments it makes no call and ends with 2. `proofs/Guarantee.antt` states the whole claim of the verdict.

So an existing B: the spec has the open with O_TRUNC, which empties it, before any write, and then the same rounds as for a new file. With status 0, the bytes written to B's descriptor are those that the reads of A's descriptor gave, in order, up to a read of 0 bytes, and nothing else was written anywhere. That B's content is then A's is Linux's part: the spec is about calls and says nothing of files. It is not a checked theorem about file contents.

## What the spec leaves free

- The size of each read, if it is above 0. The program asks for 131,072, as every recording does.
- How many bytes a write takes. A short write is followed by one of the rest. No recording has one.
- O_NOCTTY on each open. The original sends none, and the library's `openat` needs it.
- Which way the target is opened: made new first, or opened with O_TRUNC at once. A program may not stop because the open with O_TRUNC failed when that was its first try.
- The descriptor numbers that `openat` gives.
- The text and the number of the writes to descriptor 2 after a failed read or write. The program makes none.
- The mode of a new file is fixed at 0644 (less the mask); the original takes the source's.
- With status 2 and no call, it may refuse any arguments. This program does so only for those below.
- Whether it ends. (A call that is not `openat`, `read`, `write` or `close` is not left free: the claim is about all of the program's calls.)

## What the evidence rule changed

Under "every recording that the converter accepts is evidence", the spec would have needed, and so would have allowed: no call but the three closes with status 1 (`missing`, `srcdir`, `emptyname`, `same`, `samelink`); giving up after a failed open with O_CREAT and O_EXCL without trying O_TRUNC (`nodir`, `dangling`); giving up after an open with O_TRUNC that was the first try and failed (`unwritable`, `readonly`); a descriptor closed after its open and another used in its place (`closed`); and those failed opens checked as runs with an empty name. The spec forbids all of these now. A failed open of the source followed by the three closes is still allowed, since the program does that, but no kept recording shows it.

## Not covered by any kept recording

- Any failed `openat`: of the source (missing, unreadable), and of the target either way. So the rule that a failed O_CREAT|O_EXCL open is followed by an O_TRUNC open, which is how this program overwrites, is checked against no recording: the original never makes that pair. The kept `exist` runs show the O_TRUNC open alone.
- A read that fails, a short write, a close that fails, an interrupted call.
- A write failure other than ENOSPC on `/dev/full`.
- A source larger than 131,073 bytes, an absolute source path, and a path of 4,096 bytes or more.
- Standard descriptors that are closed.
- Everything listed under "Left out of the profile".

## How the program differs from the original

- **`cp F F` empties F.** The original sees that the two are one file and refuses with status 1. This program can't look (`newfstatat` is not among its calls): it opens F to read, fails to make it new, opens it with O_TRUNC, reads 0 bytes and ends with status 0. The same holds when B is a link to A. Don't run it so.
- It does not look before it opens. Where the target is there, it makes a failed `openat` with O_CREAT|O_EXCL and then the O_TRUNC one, where the original makes only the second.
- B a directory: the original copies into it (`tgtdir`). This program fails to open the directory for writing and ends with status 1.
- A a directory: the original refuses and makes nothing. This program opens it, makes an empty B, fails to read, and ends with status 1.
- A missing or unreadable: both end with status 1; this program makes the failed `openat`, and the original stops at `newfstatat` for a missing one.
- B a link to no file: both end with status 1 and make nothing.
- It writes no message to descriptor 2.
- A new file gets mode 0644 less the mask, not the source's mode.
- It opens with O_NOCTTY.
- With one operand, more than two, or a path of 4,096 bytes or more, it makes no call and ends with 2. The original ends with 1, or copies into a directory.
- It makes none of the dropped calls (`newfstatat`, `fadvise64`, `mmap`, `lseek`), and Rattle's runtime makes a few of its own before `main`, which no theorem and no recording is about.

Seen by running the built program beside `/bin/cp`, and not a theorem: the target and the status were the original's for sources of 0, 1, 131,072, 131,073 and 1,048,576 bytes with no target, for a target that was there and longer, for a target that is a link to a file, and for `/dev/null` and `/dev/full`; the status was the original's (1) for a missing or unreadable source, an unwritable or read-only target, a missing directory and a link to no file. Under `strace` its kept calls on `small` with no target and on `/dev/full` were the original's but for O_NOCTTY and the messages, and with a target there they had the one failed open more.

## Checks

- `bash ../build.sh LOG //tools/recordings/bench/cp:cp` builds with a verdict, and checks `Evidence.antt`.
- `planted/` is this crate with one byte of `small`'s write changed in `proofs/Runs.antt` (104 to 105). Its build fails, at `proofs/Evidence.antt` (the `sent` of `small-4`), over `Runs.small-calls`.
- `bazel test //tools/recordings/bench/cp/...` runs the program with one operand, at each optimization level: it makes no call and ends with 2.

`proofs/Evidence.antt` is written by `runs/evidence.py runs`, which walks each recording's kept calls through the spec's rules; the build checks what it wrote. `evidence.py`, `proofs/Steps.antt` and much of `src/main.rt` are adapted from `../cat_file`.
