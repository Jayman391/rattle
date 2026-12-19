# cat

A port of GNU `cat` to Rattle, as a worked example of `skills/port/SKILL.md`. The crate is not built yet, and nothing here has been checked.

## The binary recorded

GNU coreutils `cat` 8.32, x86-64, from Ubuntu 22.04.3, recorded natively with `strace` 5.16 on Linux under WSL2.

## The runs

`runs/record.sh` makes three recordings, `empty.strace`, `small.strace` and `full.strace`. Input comes from a pipe in each, and output goes to a pipe in the first two:

- `empty`: empty input
- `small`: the input `hello` and a newline
- `full`: the input `hi`, with output to `/dev/full`, so the write fails with ENOSPC and `cat` exits 1

The recordings have been made but are not committed to the tree yet, so the runs cannot be re-checked from here yet.

## The filter

`--keep read:0,write:1`. Every other call is dropped, and each recording's header counts them by name.

## Not covered

No recording covers these, and the spec will not claim them:

- Closed output. `cat` is believed to exit 1 with no kept call, so the filtered run is empty.
- Copying between regular files. Newer coreutils may copy with `copy_file_range`, which `port.py` cannot convert, and no such run was recorded.
- The bound itself. The spec's `buffer = 131072` is taken from the size argument of the recorded reads. No recording is longer than a few bytes, so none shows a read that fills the buffer.
