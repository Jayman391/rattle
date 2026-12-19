# Experimental AArch64 Linux object emitter

Use this tool to cross-compile a small Rattle leaf function and call it
from C. It runs the [reference front end](../../reference) with AnTT on
an x86-64 Linux host. The output is a little-endian AArch64 ELF relocatable
object. The regular Rattle compiler, its x86 backends and their proofs are
unchanged.

**This experiment does not verify programs.** Use only trusted source and
build inputs. For `+`, `-` and `*`, the caller must ensure that every
intermediate value fits in `u64`. Overflow faults in strict MIR arithmetic.
The emitted instructions wrap without a check.

## Try it

Start in the repository root on Linux with a checkout that preserves
symlinks. Install Python 3, a C toolchain, rustup, GNU AArch64 binutils,
an AArch64 Linux cross GCC with static libc, and QEMU user mode.
On Ubuntu the cross tools are available as `binutils-aarch64-linux-gnu`,
`gcc-aarch64-linux-gnu`, `libc6-dev-arm64-cross` and `qemu-user`.

```sh
(cd antt && cargo build --release --locked -p antt)
export PATH="$PWD/antt/target/release:$PATH"
cd rattle/tools/linux-aarch64
antt check --no-cache src
./compile.py tests/mixed.rt -o mixed.o
aarch64-linux-gnu-objdump -d mixed.o
./tests/run.sh
```

Set `CROSS_COMPILE` to a different tool prefix, including its trailing
dash, or set `QEMU_AARCH64=qemu-aarch64-static`. The driver also takes
`ANTT` as a path to the checker. No Rattle self-hosting build is needed.

The example exports the symbol `compute`. A C caller can declare it as
`extern uint64_t compute(uint64_t a, uint64_t b);` after including
`<stdint.h>`. To link and run the example separately, use the same cross
tools as the test suite.

```sh
aarch64-linux-gnu-gcc -static -O2 -DTEST_mixed tests/runner.c mixed.o -o mixed
qemu-aarch64 ./mixed
```

## How it works

- [Lib.antt](src/Lib.antt) passes the file bytes to `compile_crate` after
  an empty `core`. It selects one plain public function with an ASCII
  identifier, zero to eight `u64` arguments and a `u64` result. Explicit
  contracts, generics and function attributes are rejected. The reference
  still targets x86-64 for layout. The tool relies on the matching scalar
  representation and does not support target-dependent layouts.
- [Scalar.antt](src/Scalar.antt) walks typed MIR. It follows nested blocks
  and unconditional exits, represents direct local storage as register
  bindings, and emits words for literals, copies, `&`, `|`, `^`, `+`, `-`
  and `*`. Each argument, constant and computed binary result uses one of
  x0 through x15. Copies share registers. There are no spills. Exceeding
  this budget or reaching an unsupported operation fails compilation.
- The function follows the integer subset of
  [AAPCS64](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst).
  It returns in x0, leaves the stack and callee-saved registers untouched,
  and makes no calls. The driver validates AnTT's output and passes
  `.inst` directives to GNU as for ELF packaging.

There is no support for general pointers, conditional branches, loops,
cross-function calls, system calls, threads or the standard library.
The [reference front end's limitations](../../reference/README.md#what-it-doesnt-check)
also apply.

## What is checked

AnTT checks two arithmetic lemmas in `Scalar.antt`. `wide_fields` proves
that the fields packed by `wide` can be recovered and fit in a 32-bit word.
`reassemble` proves that the four halfwords reconstruct any 64-bit unsigned
value. These facts do not establish A64 instruction semantics, MIR refinement
or correctness of the ELF bytes.

The tests link two objects to independent C reference functions and run
each under QEMU on 49 boundary pairs and 4,096 deterministic pseudorandom
pairs. They also compare three short functions' text sections with GNU
assembler output and check four expected diagnostics.
