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

The self-hosted compiler and standard library target x86-64 Linux. A separate [Apple bootstrap](#apple-bootstrap) handles closed programs, a call to Darwin's `getpid`, and single-function arm64 objects. The language and standard library are [incomplete](docs/GUIDE.md#what-is-missing).

A verified program can still abort by running out of stack or heap, and the backend's theorem allows a stack overflow at any call. [The threat model](docs/THREAT_MODEL.md) enumerates the trusted base and lists known holes.

## Getting started

You will need x86-64 Linux with AVX2, 16 GiB of memory, about 10 GB of disk, network access, gcc, and [Bazelisk](https://bazel.build/install/bazelisk) installed as `bazel`. [Build the compiler from source](#building-from-source), which takes four to six hours and also needs rustup and 32 GiB of memory, and then run the following from this folder.

```sh
echo hello | bazel run //tests/programs/cat   # prove a program that copies its input, and run it
bazel test //tests/runner/stack:stack_test    # run a crate's #[test] functions
```

The first build checks the logic and standard library, which takes about 5 minutes on 12 cores. See [`tests/outside`](tests/outside) for how to use Rattle from your own Bazel module.

## Apple bootstrap

On an Apple silicon Mac with Xcode and rustup, build the checker once from this folder.

```sh
(cd ../antt && cargo build --locked --release -p antt)
mkdir -p build
```

### Calling Rattle from C or Swift

Use `--object` for a function that takes a byte at runtime. Put this in `build/scramble.rt`.

```rattle
#[unsafe(no_mangle)]
pub extern "C" fn scramble(x: u8) -> u8 {
    let y = x ^ 165u8;
    (y << 3) | (y >> 5)
}
```

```sh
bootstrap/apple/build.sh --object macos build/scramble.rt build/mac.o
bootstrap/apple/build.sh --object ios build/scramble.rt build/device.o
bootstrap/apple/build.sh --object ios-simulator build/scramble.rt build/simulator.o
```

Link the matching object into your target. Declare `uint8_t scramble(uint8_t);` in a C header that includes `<stdint.h>`. Swift can use the same header through a bridging header.

The [scalar compiler](bootstrap/apple/src/Scalar.antt) accepts one public C export per object.

| Rattle parameters and result | C type | Arguments |
|---|---|---|
| `u8` | `uint8_t` | 1 |
| `u32` | `uint32_t` | 1–8 |
| `u64` | `uint64_t` | 1–8 |

Use the same type for every parameter and the result. For example, `fn mix64(x: u64, key: u64) -> u64` receives its arguments in X0 and X1 and returns in X0. The compiler supports local bindings, addition, subtraction, multiplication, bitwise AND, OR, XOR and shifts. Arguments and temporary values share sixteen registers. The function cannot take local addresses, spill to the stack, branch, or call other functions yet.

The [object check](bootstrap/apple/src/Lib.antt) looks up the exported symbol and checks its ARM64 instructions against MIR for every input. For bytes, it enumerates all 256 values. For words, AnTT checks a [symbolic proof](bootstrap/apple/src/Word.antt) over all incoming register values. The build fails if the compiler cannot prove that each operation is defined. For example, `x + 1` overflows at the largest input, while `(x >> 1) + 1` fits. The proof search can also reject valid programs. Use `--verify --object` to repeat the check on an existing object.

### Checking an export after linking

Pass the executable inside the app bundle, using the same destination and source you used for the object.

```sh
bootstrap/apple/build.sh --verify --linked ios build/scramble.rt build/Example.app/Example
```

The [Mach-O reader](bootstrap/apple/src/MachO.antt) follows the [dyld export trie](bootstrap/apple/src/Dyld.antt) to `_scramble` and checks that the function starts there and fits inside executable `__TEXT,__text`. The `linked_call` theorem checks instruction fetches from that file at the caller's load address. It covers a call that enters at that export. It doesn't establish which function an arbitrary caller invokes.

This check accepts thin arm64 executables with a regular, strong export and `LC_FUNCTION_STARTS`. Keep the function exported when linking. Binaries with hidden or stripped exports, encrypted code, or data embedded in the instruction stream are unsupported.

### Running a closed program

A standalone program has a `fn main() -> u8` and no library dependencies.

```sh
echo 'fn twice(n: u8) -> u8 { n + n } fn main() -> u8 { twice(21) }' > build/example.rt
bootstrap/apple/build.sh macos build/example.rt build/example
build/example
echo $?   # 42
bootstrap/apple/build.sh ios build/example.rt build/device
bootstrap/apple/build.sh ios-simulator build/example.rt build/simulator
```

The iOS outputs are standalone Mach-O executables. The device build still needs packaging and signing to run on a phone. To test on macOS and an installed iOS simulator, run `bootstrap/apple/check.sh SIMULATOR_UDID`. A crate can restrict this path with `#![targets("aarch64-macos")]` or `#![targets("aarch64-ios")]`.

The [reference front end](reference/README.md) lowers the file to MIR. The [MIR evaluator](logic/semantics/machine/tests/src/Run.antt) must find a run that returns a byte with an empty event trace within its evaluation limits. The bootstrap emits that result as a constant return and invokes the SDK linker.

[AnTT checks](bootstrap/apple/src/Lib.antt) that the linked entry instructions return the same byte as a possible run of the MIR. The `exit_allowed` theorem explains that exit using a fair MIR run. If the MIR has a separate proof of `IsCorrect`, `meets_claim` carries its postcondition to the returned byte. To repeat the entry check, use `bootstrap/apple/build.sh --verify macos build/example.rt build/example`.

### Calling Darwin

With `--runtime`, `main` starts with one call to [`core::darwin::getpid`](bootstrap/apple/core.rt). It can use straight-line integer arithmetic on the reply. This is the only runtime call supported so far.

```sh
cat > build/pid.rt <<'PROGRAM'
fn main() -> u8 {
    let pid = unsafe { core::darwin::getpid() } as u32;
    ((pid ^ 7) & 255) as u8
}
PROGRAM
bootstrap/apple/build.sh --runtime macos build/pid.rt build/pid
build/pid & pid=$!
status=0
wait "$pid" || status=$?
test "$status" -eq "$(( (pid ^ 7) & 255 ))"
```

The `runtime_call` theorem checks the [stack frame](bootstrap/apple/src/Frame.antt), follows the branch from the entry point through the stub, and checks that the stub loads the pointer listed for libSystem's `_getpid`. For every positive signed 32-bit PID, it proves a [MIR run](bootstrap/apple/src/Darwin.antt) with that request, reply and exit status. The mask matters. A direct cast to `u8` fails at PID 256. Use `--verify --runtime ios build/pid.rt Example.app/Example` to check the signed executable.

The caller must provide 16 writable bytes below the aligned stack pointer, separate from the image. The proof assumes dyld resolves the checked pointer in `__got` or `__la_symbol_ptr` without interposition, and that libSystem returns the process ID according to the ABI.

### What the checks assume

The proofs start at the MIR printed by `antt nf`. They trust the reference front end, the script that passes that MIR and the file's words to AnTT, and the [AnTT checker](../antt/README.md#trusted-base). They assume a target with 16 KiB pages, an ordinary arm64 call with a valid return address and no guarded control stack, and a loader that maps the checked bytes unchanged. An object-only check also trusts the static linker to preserve those bytes. The caller must use the matching signature and [Apple's arm64 calling convention](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms). The checks cover the selected function only. They do not check source contracts, all possible MIR runs, dynamic libraries, signing, or startup and shutdown. Use trusted inputs only.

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
