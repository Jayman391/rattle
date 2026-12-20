# cat_file

A port of GNU `cat FILE` to Rattle: rung 3 of the port benchmark (`../ladder.tsv`). The crate builds with a verdict, and `proofs/Evidence.antt` checks the kept calls of the three recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

GNU coreutils `cat` 8.32, x86-64, from Ubuntu 22.04.3, on Linux 6.18 under WSL2. `../record.sh 3` recorded it with the repository's `tracer record`, not `strace`, so each recording is of the tracer's copy of the binary, from the program's entry on, and each line starts with a thread's id.

## The runs

Each run was `cat in/NAME` with `runs/` as the working directory and the output sent to `/dev/null`. The inputs are in `runs/in/`.

- `empty`: an empty file
- `small`: `hello` and a newline
- `big`: 300,000 seeded pseudo-random bytes, which takes three reads

`proofs/Runs.antt` is converted from `runs/*.strace` and never edited; its header has their SHA-256:

    python3 ../../recordings.py convert runs/big.strace runs/empty.strace runs/small.strace --threads \
        --keep openat,close,read,write:1 --module Runs --output proofs/Runs.antt

## The filter

`--keep openat,close,read,write:1 --threads`. Every other call is dropped: in each run `brk` 2, `exit_group` 1, `fadvise64` 1, `getrandom` 1, `mmap` 1, `munmap` 1 and `newfstatat` 2. The kept calls are 5 of 14 (`empty`), 7 of 16 (`small`) and 11 of 20 (`big`). No `write` to another descriptor was made in these runs, so `write:1` dropped none.

## The spec

`specs/Lib.antt`. With `path` the second of exactly two arguments (no zero byte, under 4096 bytes):

- After each call (`Serving`, `Copying`): the first call is `openat(AT_FDCWD, path, O_RDONLY)` or the same with `O_NOCTTY`. If it failed, there is no other call. Otherwise every later call is a `read` of the descriptor that it gave or a `write` to descriptor 1, until the closes; what was written is a prefix of what was read, with at most 131072 bytes read and not yet written; and the closes are, in order, the first of `close(file)`, `close(1)`, `close(2)`.
- At the end (`Ends`, `Exits`): status 0 only if no read or write failed, the last of them was a read that gave 0, all that was read was written, and then exactly the three closes were made and none failed. Status 1 only if the last call failed. Status 2 only with other arguments, and then there is no call.

GNU cat opens with no flag. Rattle's `os::linux::openat` opens nothing without `O_NOCTTY`, so the program sets it and the spec allows both; this is the one kept call in which the program differs from the recordings.

## Checked

- The build (`bash ../build.sh LOG //tools/recordings/bench/cat_file:cat_file`, from `rattle/`) checks the program against the spec and the three recordings against the spec, for any name of the program as the first argument.
- A recording with one byte of a write changed is refused by the build, in `Evidence.antt`: tried for `small` and for the last write of `big`, then reverted. No such variant is checked in.
- The build also refused the program when it wrote to descriptor 2, when it returned 0 after a failed `close(1)`, and when it stopped after the first write.
- Run from `runs/`, the built program gives the same output and status as `/bin/cat` for `in/empty`, `in/small` and `in/big`.

## Not covered

No recording covers these.

- Any failure: a missing or unreadable file, a directory, a failed write (`/dev/full`), a failed close. The program stops at the first failed call with status 1 and prints nothing. GNU cat prints a message to standard error, and still closes its output; the spec allows neither.
- No argument (GNU cat copies its input), several files, options, or `-`. The program makes no call and exits with 2. So does it for a path of 4096 bytes or more, which GNU cat passes to Linux.
- A write that takes 0 bytes. The program then writes again, forever.
- Copying with `copy_file_range`, which newer coreutils may use and `recordings.py` cannot convert.
- The dropped calls. The program makes none of GNU cat's `newfstatat`, `fadvise64`, `mmap` or `munmap`, and the spec says nothing of the calls its own runtime makes before `main` (`sysinfo`, `getrlimit`, `rt_sigaction`, `mmap` and the like).
- What "the content of the file" means beyond the calls: the spec is about what the reads returned. It says nothing of a file that changes while it is read, or of what Linux does with the bytes written.
