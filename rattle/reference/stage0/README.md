# Compiling from source with AnTT

`stage0.sh` compiles Rattle source with AnTT, Bash and the GNU utilities. It builds an x86-64 Linux executable by default. The grammar's spec parses, the reference resolves, types and elaborates, the typed body's spec lowers to MIR, and [the backend](../../bootstrap/README.md) writes the machine code.

```sh
cat > crates <<END
core library/core/src/lib.rt
os library/os/src/lib.rt
access library/access/src/lib.rt os
heap library/heap/src/lib.rt os
global library/global/src/lib.rt
alloc library/alloc/src/lib.rt global
std library/std/src/lib.rt os access heap global alloc
app app/main.rt std
END
reference/stage0/stage0.sh --unproved crates ./app
```

Each line of `crates` has a crate's name, its root file relative to that list, and the earlier crates that it uses. The first is `core`. The last has `main`, which returns a `u8` or an `ExitCode`.

`core` alone takes a few minutes, and the compiler about two hours on 12 cores. Whatever `JOB_MEMORY` is, cutting the compiler's items into batches takes 7.3 GiB in one process, and no crate's names take over 3.7 GiB. A large crate's imports are resolved one round per process, since a process frees its memory only when it ends.

| Variable | Meaning | Default |
|---|---|---|
| `JOBS` | How many copies of AnTT run at once | 8 |
| `JOB_MEMORY` | How many GiB each may take. A batch that needs more is run again, with fewer jobs. | 4 |
| `MAX_TYPE_DEPTH`, `SEARCH_DEPTH`, `MAX_MACRO_DEPTH` | The limits, as the compiler's options of those names give them | The compiler's |
| `SKIPPED`, `UNCOMPILED` | Files that list the items which may be skipped, but for functions' bodies, and the functions which may be left uncompiled | Any may |
| `WORK` | A folder for the steps' results. A run goes on from what is there, so empty it when the source changes. | A new one |

## Apple targets

Use `--target macos`, `--target ios` or `--target ios-simulator` for arm64. On macOS, put Bash 5, GNU coreutils, GNU sed and GNU findutils on `PATH` before the system tools. Set `ANTT` to the absolute path of the release binary. From `rattle/`, run

```sh
mkdir -p build/example
cat > build/example/main.rt <<'END'
fn plus(x: u8) -> u8 { x + 3 }
fn main() -> u8 { plus(34) }
END
printf 'core ../../bootstrap/apple/core.rt\napp main.rt core\n' > build/example/crates
reference/stage0/stage0.sh --unproved --target macos build/example/crates build/example/plus
build/example/plus
echo "$?"  # 37
```

The example uses [Apple core](../../bootstrap/apple/core.rt). The full standard library still targets Linux. If a crate declares `#![targets(...)]`, use `"aarch64-macos"` for macOS and `"aarch64-ios"` for both iOS destinations. Each Apple target uses its own folder under `WORK`.

To try the argument example, replace `build/example/main.rt` and rebuild with a fresh `WORK` directory. Since `envp` follows `argv`, the code checks for 24 bytes before reading `argv[1]`. That leaves room for two pointers and the null terminator on arm64.

```rust
#![targets("aarch64-macos", "aarch64-ios")]
use core::intrinsics::{addr, retype};
use core::ptr::NonNull;

fn main() -> u8 {
    unsafe {
        let bounds: *const [NonNull<u8>; 6] = retype(core::operations::inputs());
        let argv: *const [*const u8; 2] = retype((*bounds)[3]);
        let envp: *const u8 = retype((*bounds)[4]);
        if addr(envp) < addr(argv) + 24 { return 7; }
        let arg = (*argv)[1];
        let byte = *arg;
        if byte == 0 { 8 } else if core::darwin::write(1, arg, 1) == 1 { byte } else { 9 }
    }
}
```

With `Z` as the first argument, the program prints `Z` and exits with status 90. A missing argument returns 7, an empty one returns 8, and a failed write returns 9.

`write` and `close` return `-errno` on failure. Test for a negative result so the same code also handles the `-1` returned by `bootstrap/apple/build.sh`.

Rattle links the Mach-O file and `codesign` signs it ad hoc. Running on an iPhone requires a provisioned app and a developer signature. AnTT checks the function proof and the file layout before and after signing. The [proof scope](../../compiler/backend/refinement/darwin/README.md#what-is-proved) explains the assumptions. The front end still requires `--unproved`.

## Limits

A function, constant or static that the reference refuses is skipped with a note, and is an error only if the program needs it. The program has every static that isn't skipped, so it needs all that those name. So is a function, or any item outside the dialect, whose header is refused. So is an impl, but a function that calls through that overflows as it starts. A look-up passes over a refused header, which can be wrong code with only that note, so give `SKIPPED` where it matters.

A function with over 500 variables isn't checked after elaboration, so a bug of the reference that is an error in a short function can be wrong code in a long one.

Lowering's time and memory grow with the square of a function's length, and elaboration's with the product of a guarded pattern's alternatives. In a generic function, a constant array is built again each time that it is indexed.

It is only for programs that the compiler accepts and that don't panic. It checks no borrows, contracts, impl headers, exhaustiveness, `Send` or `Sync`, and an operator that overflows has no defined result, even in the Rust dialect. `bootstrap/README.md` lists what the backend leaves out.
