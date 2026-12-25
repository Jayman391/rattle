# Native ARM64 Windows experiment

This is a small compiler for a subset of Rattle syntax. AnTT checks the A64
instructions and execution result for each submitted program. The PowerShell
driver uses LLVM MinGW to assemble and link an ARM64 Windows console executable.
The regular Rattle compiler, Bazel rules, library and x86 Linux proofs are unchanged.

For a larger **unverified** dialect, see [compiling zlib](zlib/README.md).
The [independent backend](zlib/LLVM.ps1) reads the original encoder, decoder
and checksum modules and emits LLVM IR for ARM64. The host compiler is written
in Rust. Once built, it can compile the codecs without a Rust toolchain.
For these zlib filters, [optional AnTT checks](zlib/README.md#antt-checks-on-the-linked-filters)
connect decoded ARM64 arithmetic to the Adler-32 block proof and check
the whole checksum routine for arbitrary bytes at 134 selected lengths.
They also cover the buffer bound, stored-block lengths, canonical Huffman
construction, selected decoder paths and padded backreferences.
The earlier rustc extension remains available for standalone programs.
The checked compiler remains the default.

```powershell
./rattle/windows-arm64/Build.ps1 -Source ./rattle/windows-arm64/examples/count.rt -UnverifiedDialect -Run
```

See the [frontend notes](frontend/dialect/README.md) for the scope of each path.

## Build without a Rust installation

Use the [portable kit](Portable.md) with PowerShell 7.4 or newer and ARM64
LLVM MinGW. Extract the archive and run these commands from its root.

```powershell
Set-Location rattle/windows-arm64
./Build.ps1 -Source examples/count.rt -Run
./zlib/LLVM.ps1 -Verify
./zlib/Test.ps1 -LLVM
./zlib/Benchmark.ps1 -LLVM -Level 6  # Optional, downloads Canterbury and both C baselines
```

The archive contains native ARM64 executables for the checked front end,
LLVM front end and AnTT, plus the example sources and proof dependencies.
Both build paths compile the supplied `.rt` files on the destination machine.
The archive contains no LLVM IR, object files or prebuilt filters. The
`tools` directory selects packaged mode. A missing packaged tool is an
error. The older `-UnverifiedDialect` path and Rust adapter require rustc
and are excluded.

To create the kit on a development machine with the toolchain below,
run these commands from the repository root.

```powershell
./rattle/windows-arm64/New-Portable.ps1
./rattle/windows-arm64/TestPortable.ps1
```

The build produces `rattle/windows-arm64/build/rattle-windows-arm64.zip`
and prints its SHA-256. The test extracts a clean copy into a new directory
under `build`, hides Rust in a child process and runs both compiler suites,
the LLVM build, round trips, linked proofs, mutation tests and native probes.
It leaves the extracted programs available for inspection.

## Build and run

Use PowerShell 7 on Windows ARM64 with Rust's native
`stable-aarch64-pc-windows-gnullvm` toolchain and LLVM MinGW on PATH. The checkout
needs working Git symlinks, including those under `antt/lib`. AnTT requires LF
in its project files and sources, including the modules embedded at build time.
Run these commands from the repository root.

```powershell
cargo +stable-aarch64-pc-windows-gnullvm build --locked --manifest-path antt/Cargo.toml -j 4 -p antt
./rattle/windows-arm64/Build.ps1 -Run
./rattle/windows-arm64/Build.ps1 -Source ./rattle/windows-arm64/examples/count.rt -Run
./rattle/windows-arm64/Test.ps1
./rattle/windows-arm64/TestControl.ps1
```

The example [answer.rt](examples/answer.rt) returns 42 as the process exit code.
To inspect the instructions or run the program again, use the following commands.

```powershell
$exe = './rattle/windows-arm64/build/answer/answer.exe'
llvm-objdump -d $exe
llvm-readobj --unwind $exe
& $exe
$LASTEXITCODE
```

To compile another file, pass `-Source ./program.rt`. Use a simple filename
containing letters, digits, hyphens or underscores. The driver writes a generated
AnTT project, assembly and executable under `build/<basename>/`. Pass `-Checker`
to select a different local AnTT executable. Only use trusted sources and tools.

## Functions, branches, loops and output

[count.rt](examples/count.rt) adds 1 through 6 in a loop, calls a helper on each
iteration, selects a message and returns 42. Run the linked program directly
to see its stdout and exit status.

```powershell
& ./rattle/windows-arm64/build/count/count.exe
$LASTEXITCODE
```

The driver selects the [Rust front end](frontend/main.rs) when it sees control
flow, extra functions or printing. In a source checkout it builds the front
end with the installed ARM64 Rust toolchain on first use. Pass `-ControlFlow` to use this path for
an arithmetic-only file too.

- Each function returns `u8` and takes zero, one or two named `u8` parameters.
  Functions can be declared in either order. The entry is `fn main() -> u8`.
  Calls evaluate their arguments left to right. Recursion is bounded.
- Use `let x: u8 = ...;` or `let mut x: u8 = ...;`. Mutable bindings allow
  `=`, `+=`, `-=` and `*=`. Arithmetic supports decimal bytes, parentheses,
  `+`, `-` and `*`. An out-of-range intermediate on the evaluated path fails the build.
- Use `if`, `else` and `while` with two expressions compared by `==`, `!=`,
  `<`, `<=`, `>` or `>=`. A function can end in a value or a complete
  `if/else` with a value in each arm. Early `return expression;` is supported.
- `print!("text");` and `println!("text");` write literal UTF-8 bytes.
  Newline, tab, carriage return, quote and backslash escapes are supported.
  No format arguments, arbitrary FFI or input are available. The parser accepts
  `#[unconfined]` without checking Rattle's effect rules.

The compiler accepts up to 1,024 tokens and 512 program instructions.
Each function saves FP and LR in a 64-byte frame and has 12 aligned word slots
for parameters, locals and temporaries. The evaluator bounds calls to depth 32,
evaluation to 4,096 steps, and output to 128 events of at most 255 bytes each.
The model has a separate limit of 2,048 steps. A comparison and its conditional
branch count as one step. Build success requires both bounds to hold.

### What the control-flow check covers

The front end evaluates the closed program and separately lowers it to
[assembly and AnTT encoder expressions](frontend/backend.rs). After linking,
the driver reads the program words from the PE entry point. The generated
certificate checks equality with the AnTT encoding and then checks the
[machine model](control/src/Lib.antt) against the reference evaluator's
expected exit status and ordered output IDs for arbitrary initial W0 and W1.
Only a passing candidate is
promoted to the named executable. The model tracks relative PC, LR, stack frames,
initialized slots, W0 and W1. It checks the executed path of this program.

The certificate trusts the [Windows output adapter](frontend/write.s). Its instructions,
message data, import thunks and Windows itself are outside the certificate.
The model assumes each adapter call writes the requested message. The adapter
uses `GetStdHandle` and `WriteFile`, and calls `ExitProcess(256)` on failure
or a short write. With `-Run` the driver captures stdout and compares the raw
bytes and exit status with the reference result. The test suite also checks
the imports and deliberately corrupts two certificate claims.

The separate [ARM64 model](../../arm64-model/README.md#windows-user-processes)
can execute the linked examples including the adapter and import thunks
under modeled Windows calls. Its [MIR proofs](../../arm64-model/README.md#rattle-mir-proofs)
relate strict byte arithmetic and unsigned branch conditions to Rattle's
operator semantics under a fixed two-register assignment.

## Arithmetic-only path

The original PowerShell parser handles one function, `fn main() -> u8`, zero or more immutable
`let name: u8 = expression;` bindings, and a final expression. Supported
expressions are decimal byte literals, previous bindings, parentheses, addition,
subtraction and multiplication. Multiplication binds more tightly. Operators
at the same precedence associate to the left. Line comments begin with `//`.

The parser substitutes bindings before code generation. It rejects arithmetic
outside 0–255, more than 48 binary operations after expansion, and expressions
that require over four simultaneous stack slots. There are no calls, loops,
pointers, imports, contracts, input or output other than the exit status.
The parser does not perform general Rattle syntax, type or borrow checking.

### What the arithmetic check covers

[Lib.antt](model/src/Lib.antt) defines the expression evaluator, encoder,
decoder and a small operational semantics for an A64 leaf function. The model
maintains a PC offset, SP, W0, W1 and byte-addressed stack memory. The initial
SP is represented by 65536. The frame occupies the 16 bytes below it. Only
aligned 32-bit loads and stores in that frame are supported. Loads require all
four bytes to have been written. Arithmetic wraps at 32 bits. The instruction
stream is an immutable little-endian integer with the first word in its low
32 bits. Fetch advances sequentially. There is no branch except return through
the unchanged link register.

| Instruction form | Effect |
|---|---|
| `sub sp, sp, #16` | Allocate the frame at entry |
| `movz w0, #imm16` | Load a constant |
| `str w0, [sp, #offset]` | Spill the left operand |
| `ldr w1, [sp, #offset]` | Reload the left operand |
| `add`, `sub`, `mul w0, w1, w0` | Compute a 32-bit result |
| `add sp, sp, #16` | Restore the stack pointer |
| `ret` | Return W0 with the original SP |

Each build generates closed equalities for the expanded expression. They check
that it fits the byte and frame bounds, evaluates to the expected value, and
that executing the encoded instructions in the model returns that value
for any incoming W0 and W1. A separate equality checks the exact packed
integer printed by AnTT against the encoder definition.
The `mir_value` equality uses the [expression theorem](../../arm64-model/arm64-mir/src/Expressions.antt)
to check that Rattle's strict `u8` operators give the same value.
The generated project imports the language semantics, enabling AnTT's
`nat`, `char` and `string` extensions. This starts at the expanded expression
tree and assumes the parser and binding substitution produced that tree correctly.
The driver checks the PE32+ machine type, entry point and every byte of the
linked `.text` section. With `-Run` it compares the observed Windows exit code
against the expected value.

The proof covers this expression in this model. Trust still includes the parser,
the native AnTT port and its kernel, the instruction definitions, the PE inspection
code, the Windows loader and entry convention, and the hardware. This does not
establish a general compiler theorem, model Windows services, or cover exceptions,
page tables, concurrency, weak memory ordering or the full Arm instruction set.
The [Windows ARM64 ABI](https://learn.microsoft.com/en-us/cpp/build/arm64-windows-abi-conventions)
and [PE specification](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format)
describe the platform conventions.

## AnTT host limitations

The Windows port uses `VirtualAlloc` and `VirtualFree` with a conservative 1 GiB
sizing budget for the small-arena paths. The evaluator keeps committed pages until
the corresponding allocation is dropped. Use one worker and `--no-cache` for this
experiment. The Unix process accounting, abort hook and inode tracking have no
equivalent guarantees here. The upstream Linux-only integration tests and full
Rattle bootstrap are outside this experiment.

The judge test `objects_past_32_bits_are_told_from_those_below` allocates a
heap of 2³³ eight-byte cells plus other tables. Windows charges the full commit
for those 64 GiB up front. That test fails at allocation on the 16 GB test host.
