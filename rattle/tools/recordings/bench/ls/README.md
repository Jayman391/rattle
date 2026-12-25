# ls

A port to Rattle of `LC_ALL=C ls DIR | cat`: GNU `ls` given one directory, with its output in a pipe. It prints the names in the directory one per line in byte order, and exits with 0. This is rung 6 of the port benchmark (`../README.md`), made by following `skills/implement-from-profile/SKILL.md`.

The crate builds with a verdict, and `proofs/Evidence.antt` checks the kept calls of the two recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

`/bin/ls`. On the machine where the crate was built it is GNU coreutils `ls` 8.32, x86-64, from Ubuntu 22.04.3 under WSL2 (Linux 6.18). The recordings were made before the port, with `../record.sh 6`, which records with the repository's own `tracer record` and prints with `tracer calls`. It does not use `strace`. A tracer recording is of a changed copy of the binary, and has the calls from the program's entry on, so none of the loader's.

## The runs

Both were recorded with `runs/` as the working directory:

- `none`: `LC_ALL=C ls in/none | cat`, where `in/none` is an empty directory
- `three`: `LC_ALL=C ls in/three | cat`, where `in/three` holds the empty files `a`, `b` and `c`

git does not keep an empty directory, so `runs/in/none` is not in the repository. To run the port on it, make it again with `mkdir -p runs/in/none`, and put nothing in it.

`proofs/Runs.antt` is converted from the recordings, and its header has their SHA-256. From `runs/`:

    python3 ../../../recordings.py convert none.strace three.strace --threads --keep openat,close,write:1 --module Runs --output ../proofs/Runs.antt

No run that fails was recorded.

## The filter

`--keep openat,close,write:1`, with `--threads` because each line of a tracer recording starts with a thread's id. Every other call is dropped, and each recording's header counts them by name: `getdents64` (2 in each run), `ioctl`, `newfstatat`, `statx` and `exit_group`. 4 of 11 calls are kept in `none` and 5 of 13 in `three`.

`getdents64` is the call that reads the directory, and the converter cannot represent it yet. So the kept calls show the directory being opened and closed and the names being written, but not where the names came from.

## The spec

`specs/Lib.antt`. After each call, the program's calls so far are a start of this, in this order, with no other calls (`Listing`). With status 0 they are all of it (`Exits`):

1. one `openat` of the first argument's bytes and a zero, in the working directory, with mode 0 and the flags `O_RDONLY|O_NONBLOCK|O_DIRECTORY|O_CLOEXEC`, with or without `O_NOCTTY`
2. any number of `getdents64` calls on the descriptor that the `openat` gave, with any size
3. `close` of that descriptor
4. writes to descriptor 1 that together send `lines names`, for some `names` with `ascends [] names ≡ true`: each name is after the one before it in byte order, so none is there twice, none is empty, and none is `.` or `..`. `lines` puts a newline after each name. Each write sends all that is left, and what Linux did not take is sent again.
5. `close` of descriptor 1, then `close` of descriptor 2

What it must not allow was given as: output that is not the names in DIR, one per line, in byte order, excluding `.` and `..`. Of that the spec forbids, with status 0, output that is not names in ascending byte order with a newline after each, output with `.`, `..`, an empty name or a name twice, and output that is cut short. It also forbids any call but those above, such as opening another path than the argument, opening it to write, or writing to another descriptor.

The spec does not forbid output whose names are not those in DIR. It allows a listing that leaves names out, has names that are not in the directory, or is empty, since nothing ties `names` to what `getdents64` gave. The evidence could not check such a tie, because the recordings do not keep that call. The program does read the directory, and its output was compared with `/bin/ls` (below), but no theorem says so.

Decisions in the spec that no person made:

- The flags may have `O_NOCTTY` (0x90900) or not (0x90800). GNU `ls` opens without it, as the recordings show. Rattle's `os::linux::openat` refuses an open without it, so the port opens with it. The recordings are checked against the first form and the program is proved against the second.
- Status 2 claims nothing about the end, only `Listing` as after every call. The port exits with 2 after any failure, as GNU `ls` does for a directory that it cannot open. No failing run was recorded, so the evidence checks nothing about it.
- `getdents64` may be called any number of times, and not at all, with any buffer size. The recordings have no such call, so they are checked with none.
- The closes of descriptors 1 and 2 are part of status 0, since both recordings end with them. The answer of a `close` is not looked at by the spec. The port exits with 2 if a close of 1 or 2 fails.
- No name in a listing is empty. The first name is compared with the empty name, which is before every other.
- The directory is `path_of arguments`, the argument after the program's own path. Later arguments are ignored. The spec says nothing of a run without an argument, beyond that it makes no call that `Listing` does not allow: the port exits with 2 without a call.

## The program

`src/main.rt` reads the directory with `getdents64` into a buffer of 32768 bytes, as GNU `ls` does in the recordings, and keeps each name that does not start with a dot, which is how GNU `ls` leaves out `.`, `..` and hidden files. It sorts the names with the library's `sort_unstable`, and then `check` tests that each name is after the one before it and none is `.` or `..`. The proof rests on that test, not on the sort: if the test fails, the port exits with 2 and writes nothing. It closes the directory after sorting and before writing, so the kept calls are in the order of the recordings.

## The planted variant

`planted/` is this crate with `proofs/Runs.antt` converted from a copy of `three.strace` in which the first byte written is `d` (`\x64`) in place of `a` (`\x61`), so that the run writes `d`, `b`, `c`. It must not build. Its target is `manual`:

    bazel build //tools/recordings/bench/ls/planted:ls

The checker refuses it in `proofs/Evidence.antt`, at the write of `three`: "the two types differ only where one has `97` (expected) and the other has `100` (found)". That shows that the evidence written for `three` does not fit the planted run. It is not a proof that no other evidence could, though `d`, `b`, `c` do not ascend.

## Checked by running

From `runs/`, as `LC_ALL=C PROGRAM in/NAME | cat`, the built program and `/bin/ls` gave the same output and exit status on `in/none` and `in/three`, and on a scratch directory with 10000 empty files named 1 to 10000 (`seq 10000 | xargs touch`), where byte order is 1, 10, 100, 1000, 10000, 1001 and so on. They also agreed on a directory with hidden files, a subdirectory and names with a space, a newline and bytes above 127, and on a directory that does not exist (status 2; the messages on standard error were not compared).

## Not covered

No recording covers these, and the spec does not claim them:

- Where the names come from. See above.
- Any failure: a directory that is missing or cannot be read, a write that fails (such as to `/dev/full`), closed output. GNU `ls` writes a message to standard error. The port writes none, and the spec allows no write to descriptor 2.
- An argument that names a file and not a directory. GNU `ls` prints the name and exits with 0. The port exits with 2.
- No argument, several arguments, or any option. GNU `ls` lists `.` when there is no argument. The port exits with 2.
- Output to a terminal, where GNU `ls` writes columns, and any locale but `C`.
- A directory whose records need more than one `getdents64` call to read: the recorded directories fit in one. The port was run on 10000 files, which need several, but no recording shows GNU `ls` doing so.
- Names that are not valid UTF-8 or hold control bytes were compared by running only, in one directory.
- The calls that the filter drops: `ioctl`, `statx`, `newfstatat`, `getdents64`, `exit_group`. The port makes none of the first three.
- The optimized build `ls.o3` was not built here.
