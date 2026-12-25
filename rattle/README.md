# Rattle

This folder contains the Rattle language: its compiler, program logic, standard library and examples. If you are new to Rattle, build the compiler below and then read [the guide](docs/GUIDE.md).

## How it works

- **Contracts**: Functions declare `requires` and `ensures` contracts written in AnTT. The compiler turns each function into proof obligations, discharges the routine ones from the borrow checker, and leaves the rest to a tactic or [handwritten proof](docs/BY_HAND.md).
- **Verified unsafe code**: `unsafe` blocks are verified along with everything else, so a verified program without foreign code has no undefined behavior.
- **A Rust dialect**: Rattle supports a Rust dialect, similar to how Rust handles editions. You can start from [ordinary Rust](tests/dialect/README.md) without contracts and get memory safety proofs, often without manual proof effort.
- **A verified backend**: Proofs are about MIR, the compiler's intermediate representation, and [the backend's theorem](compiler/backend/refinement/README.md) carries them down to the executable for programs without foreign code. The front end, which lowers source to MIR, is proven memory safe apart from its calls into AnTT, but we trust it to be correct.
- **Self-hosting**: The compiler is written in Rattle and [bootstraps from AnTT](#bootstrapping).

## Bootstrapping

The Rattle compiler is written in Rattle, so something else has to compile it first. We use AnTT for this, which means that you can [build the whole toolchain from source](#building-from-source) without a prebuilt Rattle binary.

1. **Build AnTT**: Cargo builds AnTT, which can run programs as well as check proofs. This currently trusts the production implementation of AnTT in Rust.
2. **Build a first compiler**: AnTT runs a small Rattle compiler that is itself written in AnTT, with a reference front end and a simple, verified backend. This compiles the real compiler's source into an executable.
3. **Self-host**: The compiler then rebuilds itself multiple times, ending with two O3 builds that must match byte for byte.

The final `rattle` executable is not verified, since it statically links AnTT and we build it without checking proofs. To avoid trusting it to check its own backend, we also [recheck those proofs](bootstrap/recheck/README.md) with AnTT alone. See [the bootstrap's README](bootstrap/README.md) for each stage and what is trusted.

## Limitations

The verified, self-hosted Rattle compiler targets x86-64 Linux. The language and standard library are [incomplete](docs/GUIDE.md#what-is-missing).

Two experiments target other systems with compilers of their own:

- An [Apple bootstrap](#apple-bootstrap) builds and verifies arm64 Mach-O executables (with `getpid`, `write` and `close`) and multi-function scalar C/Swift exports for macOS and iOS.
- The [Windows ARM64 experiment](windows-arm64/README.md) compiles a small subset with byte arithmetic, functions, branches, loops and console output to native Windows executables using an AnTT model.

A verified program can still abort by running out of stack or heap, and the backend's theorem allows a stack overflow at any call. [The threat model](docs/THREAT_MODEL.md) enumerates the trusted base and lists known holes.

## Getting started

You will need x86-64 Linux with AVX2, 16 GiB of memory, about 10 GB of disk, network access, gcc, and [Bazelisk](https://bazel.build/install/bazelisk) installed as `bazel`. [Build the compiler from source](#building-from-source), which takes four to six hours and also needs rustup and 32 GiB of memory, and then run the following from this folder.

```sh
echo hello | bazel run //tests/programs/cat   # prove a program that copies its input, and run it
bazel test //tests/runner/stack:stack_test    # run a crate's #[test] functions
```

The first build checks the logic and standard library, which takes about 5 minutes on 12 cores. See [`tests/outside`](tests/outside) for how to use Rattle from your own Bazel module.

## Apple bootstrap

[Stage 0](reference/stage0/README.md#apple-targets) compiles Rattle source to arm64 Mach-O with Rattle’s own linker. AnTT checks the [function contracts and file layout](compiler/backend/refinement/darwin/README.md#what-is-proved). The full runtime and process proofs are still open.

The reference compiler can generate arm64 code for `macos`, `ios` and `ios-simulator`, which Xcode's assembler and linker wrap into a thin Mach-O file. AnTT then checks the instruction bytes in that file. On an Apple silicon Mac with Xcode and rustup, run these commands from this folder.

```sh
(cd ../antt && cargo build --locked --release -p antt)
mkdir -p build
cat > build/hello.rt <<'PROGRAM'
fn main() -> u8 {
    let bytes = b"Hello from Rattle!\n";
    let n = unsafe { core::darwin::write(1, &raw const bytes[0], 19) };
    if n == 19 { 0 } else if n < 0 { 2 } else { 1 }
}
PROGRAM
bootstrap/apple/build.sh macos build/hello.rt build/hello
build/hello
```

### Executables

`build.sh` compiles single-file or multi-file (`mod` declaration) crates against the bodyless [Apple core](bootstrap/apple/core.rt) and selects either a leaf or a framed `fn main() -> u8`.

- Leaf `main` runs with no visible events and returns the verified exit byte.
- Framed `main` can issue multiple [Darwin calls](bootstrap/apple/core.rt) (`getpid`, `write`, `close`), directly or through local helpers, structs, enums, `Option`, `Result`, generics, and bounded loops including partial-write retry loops advancing `&raw const buf[done]`.
- `getpid` checks every positive signed 32-bit PID. `write` compares the exact outgoing bytes with MIR and covers `-1` and `0..=len` replies (returning `-1` or bytes written). `close` covers `-1` and `0` replies.

Running on an iPhone requires packaging and signing. To check the signed executable, use `bootstrap/apple/build.sh --verify ios build/hello.rt Example.app/Example`. A crate can restrict its targets with `#![targets("aarch64-macos", "aarch64-ios")]`.

### C and Swift

```sh
cat > build/distance.rt <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn distance(a: u32, b: u32) -> u32 {
    if less(a, b) { b - a } else { a - b }
}
fn less(a: u32, b: u32) -> bool { a < b }
PROGRAM
bootstrap/apple/build.sh --object ios build/distance.rt build/distance.o
```

Link the object into your app. Declare `uint32_t distance(uint32_t, uint32_t);` in a C header with `<stdint.h>`. Swift can import it through a bridging header (`swiftc -import-objc-header`).

The [scalar compiler](bootstrap/apple/src/Scalar.antt) accepts one or more `#[unsafe(no_mangle)] pub extern "C"` exports across modules. Each export takes zero to eight scalar arguments (`bool`, `u8`, `u16`, `u32`, `u64`, `usize`, `i8`, `i16`, `i32`, `i64`, `isize`, freely mixed) and returns a scalar or `()`. It supports arithmetic (including signed division/remainder and wrapping operations), bitwise operations, shifts, rotates, `abs`/`wrapping_abs`, `min`/`max`, `black_box`, `select_unpredictable`, strict `as` and `truncating_cast`, nested `if`/`match`, `while` and `loop` with `break` and `continue`, and early returns.

Direct calls to local helpers (including structs, enums, `Option`, `Result`, and generics) are inlined. The proof follows the original MIR calls, loops and returns. Arguments, loop-carried values and temporaries share sixteen registers, with parallel register moves before backward branches. The scalar compiler rejects recursion, indirect calls, addressable locals and word loops whose trip count depends on symbolic inputs.

AnTT checks all 256 inputs for single-argument `u8 -> u8` and `i8 -> i8` data-dependent loops (including entry sub-register masking) or a [symbolic proof](bootstrap/apple/src/Word.antt) for words, mixed widths, signed operations, and fixed-count loops. In `distance`, the comparison proves each subtraction safe on the path that executes it.

Use `--verify --object` to check an existing object; `MachO.antt` verifies the exact exported symbol count and `__TEXT,__text` size so unverified extra definitions are rejected. To check linked instructions, keep the symbols exported and run `bootstrap/apple/build.sh --verify --linked ios build/distance.rt Example.app/Example`. The [Mach-O reader](bootstrap/apple/src/MachO.antt) requires strong exports in the [dyld trie](bootstrap/apple/src/Dyld.antt) and matching entries in `LC_FUNCTION_STARTS`.

### Proof scope

[AnTT](bootstrap/apple/src/Lib.antt) checks that the selected `main` or exported symbols return results permitted by the MIR. For framed runtime calls it also checks branches, arguments and replies. The prologue, epilogue and import stub are matched as fixed instruction words whose effects are assumed, not derived from an arm64 model. [The exit proof](bootstrap/apple/src/Darwin.antt) gives a fair MIR run that ends with the same exit byte.

The proofs trust the reference front end, the script passing MIR and file words to [AnTT](../antt/README.md#trusted-base), and the loader mapping the checked bytes unchanged. Object-only checks also trust the linker. They assume 16 KiB pages, [Apple's arm64 ABI](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms), a valid return address and no guarded control stack. Runtime calls need 96 writable bytes below the aligned stack pointer, disjoint from the image. They assume dyld binds the checked pointers without interposition and libSystem honors the calls. The checks exclude startup, signing, caller behavior, signals, `errno` and blocked calls.

Run `bootstrap/apple/check.sh SIMULATOR_UDID` to exercise the Mac and simulator builds and cross-compile for iPhone.

## Building without proofs

`rattle build --unproved` skips all proofs, which is the fastest way to iterate. Rattle makes no guarantees for these builds, and even safe code can corrupt memory.

```sh
bazel build --output_groups=code //library/{core,os,access,heap,global,alloc,std}
build/rattle build --unproved --crate-name bank --output build/bank \
    --library-crates core,os,access,heap,global,alloc,std \
    $(for c in core os access heap global alloc std; do echo $c=bazel-bin/library/$c/$c.rti; done) \
    bank=tests/first_programs/bank/src/main.rt,core,std
build/bank
```

## Building from source

Bootstrapping the compiler takes four to six hours on 12 cores with 32 GiB of memory. You will need [rustup](https://rustup.rs), network access, Bash 4.4 or later, the GNU command line tools (coreutils 8.31 or later), and the x86 model in `../x86-model`. Then run:

```sh
(cd ../antt && rustup target add x86_64-unknown-linux-musl)
./bootstrap.sh
```

This builds AnTT with Cargo, uses AnTT to build a first compiler, and then rebuilds the compiler with itself four times, checking that the last two builds match byte for byte. The result is in `build/rattle`. A healthy run can be silent for an hour, and it prints a harmless note that some functions aren't compiled. After editing the compiler or the logic, run `./bootstrap.sh build/rattle` to rebuild from your existing compiler in about 45 minutes.

A machine with 16 GiB of memory is enough if fewer jobs run at once. `JOBS=4 JOB_MEMORY=2 ./bootstrap.sh` took three and a half hours on a laptop with 12 threads, and its processes held under 8 GiB together. The largest single process takes 7.3 GiB, whatever those two are. Without `JOBS`, the first compiler is built by as many jobs of 4 GiB as the free memory fits.

## Testing

The tests run unverified programs, so we recommend running them in a sandbox. These take about 90 and 45 minutes on 12 cores, and you should allow 32 GiB of memory and 100 GB of disk.

```sh
bazel test --define checked=off //...              # tests, and proofs of the logic, library and examples
bazel test //compiler:proved //compiler:verdicts   # the compiler's own proofs
```

The `rattle` executable checks these proofs itself, and it is not verified since it links AnTT and musl. You can [recheck the backend's proofs](bootstrap/recheck/README.md) with AnTT alone.

## Layout

| Folder | Contents |
|---|---|
| `compiler/` | The compiler, as ordinary Rattle crates |
| `library/` | `core`, `alloc`, `std` and the allocators, with their proofs |
| `logic/` | The semantics of MIR and the program logic, as AnTT libraries |
| `bootstrap/`, `reference/` | The backend and front end, written in AnTT, that bootstrap the compiler |
| `examples/` | Larger verified programs, such as [a compiler](examples/exprc/README.md), [zlib](examples/zlib/README.md) and [a ray tracer](examples/ray_tracer/README.md) |
| `tests/` | Compiler tests and [smaller verified programs](tests/programs/README.md) |
| `docs/` | The guide, the threat model, and references for [macros](docs/MACROS.md) and handwritten proofs |
| `tools/` | [The formatter](tools/format/README.md), [a tracer](tools/tracer/README.md) and other utilities |
| `bazel/`, `antt/` | Bazel rules and links to AnTT's libraries |
| `third_party/` | Ported code, and the licenses of the projects that Rattle builds on |

Each crate keeps its specifications in `specs/` and its proofs in `proofs/`. See [RELATED_WORK.md](RELATED_WORK.md) and [NOTICE](NOTICE) for the work that Rattle builds on.
