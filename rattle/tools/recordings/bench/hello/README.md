# hello

A port of `hello.c` to Rattle, as rung 1 of the port benchmark and by the steps of `skills/implement-from-profile/SKILL.md`. The crate builds with a verdict, and `proofs/Evidence.antt` checks the kept call of the recording against the spec. The recording is evidence about that run only, and does not show that the program equals the binary.

## The binary recorded

`hello.c`, compiled by `bench/record.sh` with `gcc -O2` (gcc 11.4.0, Ubuntu 22.04.3, x86-64) as `runs/hello`, and recorded natively with `strace` 5.16 on Linux 6.18 under WSL2.

## The run

`runs/hello.strace`: `hello` with no arguments and its output to `/dev/null`. It makes one `write(1, "hello\n", 6)`, which returns 6, and exits with 0. `proofs/Runs.antt` is converted from it; its header has the SHA-256.

## The filter

`--keep write:1`. Every other call is dropped, and the header counts them by name: 1 of 35 calls is kept. The dropped ones are the loader's and the C library's start-up, and `exit_group`.

## The spec

`specs/Lib.antt`. After each call (`Saying`) the program has made just one call, `write(1, "hello\n", 6)`, so it never writes anything else or anywhere else, and never writes twice. At its end (`Exits`) it has made that call, and its status is 0 only if the call took all six bytes; if the call failed or took fewer, the status is 1, as in `hello.c`.

What the spec leaves free:

- The write's result. So after a short write the output is a start of "hello" and a newline, not all of it, and the status is 1. The program does not try again, since `hello.c` does not.
- Calls that are not the program's own system calls through `std::io`, such as how the process starts and exits.

## Not covered

No recording covers these:

- A write that fails (closed output, `/dev/full`) or takes fewer than six bytes. The spec gives status 1 for both, from reading `hello.c`. Running the two binaries with output to `/dev/full` and with output closed gave status 1 and no output from both, but that is a test and no part of the evidence.
- Arguments, which `hello.c` ignores, and the environment.

## Must not build

`planted` is this crate with one byte of the recorded write changed ("hellp"). Its build must fail with the checker refusing `Evidence.antt`:

    bazel build //tools/recordings/bench/hello/planted:hello
