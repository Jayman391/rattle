# wc -l

A port of GNU `wc -l < FILE` to Rattle, made by following `skills/implement-from-profile/SKILL.md`. It reads standard input and prints the count of newline bytes as a decimal number and a newline. The crate builds with a verdict, and `proofs/Evidence.antt` checks the kept calls of the three recordings against the spec. The recordings are evidence about those runs only, and do not show that the program equals the binary.

## The binary recorded

GNU coreutils `wc` 8.32, x86-64, from Ubuntu 22.04.3, recorded natively with `strace` 5.16 on Linux under WSL2, by `../record.sh 4`.

## The runs

Standard input is a file in each, and standard output is `/dev/null`:

- `empty`: empty input, output `0` and a newline
- `small`: the input `hello` and a newline, output `1` and a newline
- `big`: 300,000 seeded pseudo-random bytes, read 16,384 at a time, output `1163` and a newline

The inputs are in `runs/in/`, the recordings in `runs/`, and `proofs/Runs.antt` is converted from them; its header has their SHA-256. Each run exits with status 0.

## The filter

`--keep read:0,write:1`. Every other call is dropped, and the header of `proofs/Runs.antt` counts them by name. The dropped calls on these descriptors are `fadvise64(0, ...)`, `newfstatat(1, ...)`, `ioctl(1, TCGETS)` and the three `close` calls.

## The spec

`specs/Lib.antt`. `main` claims `Counting` after each call and `Exits` at the end:

- After each call, every call so far is a `read` of descriptor 0 or a `write` to descriptor 1, and the bytes written so far start the line for the newlines read so far.
- With status 0, a `read` gave 0 bytes, every call after it was a `write`, no call failed, and the bytes written are exactly the decimal count of the newline bytes read, then a newline.
- With status 1, either the last call failed, or nothing was written and the count had reached 2^64.

`lines_in` is `unfoldable`, not `abbrev`, so that no check walks a long input unless a proof opens it. `Evidence.antt` counts the `big` run one read at a time (`tally`) and proves that this is the same count (`lines_tally`).

## The variant that must not build

`planted/` is this crate with `proofs/Runs.antt` converted from `planted/runs/small.strace`, in which the written `1` is changed to `2`. Building `//tools/recordings/bench/wc_l/planted:wc_l` fails in `Evidence.antt`, at `small-ends` and `small-always`.

## Not covered

No recording covers these, and the spec does not claim that the program does what `wc` does there:

- A failed `read` or `write`. GNU `wc` prints the count so far after a read error; this program stops, and exits with 1.
- A count of 2^64 or more. This program writes nothing and exits with 1.
- Closed or full output, a pipe or terminal as input, and a `read` that gives fewer bytes than the file has left.
- Any other option or argument of `wc`. The program ignores its arguments.
- The size of each `read`. The program asks for 16,384 bytes, as the recordings show, but the spec leaves the sizes of reads and writes free. `wc` writes its line in one call, and the spec allows it in pieces.
- The calls that the filter drops.
