# ARM64 model

This is an experimental, single-threaded A64 model in AnTT. The [core](arm64/src)
has no Rattle, zlib or OS imports. From the repository root, with the
[native checker](../rattle/windows-arm64/README.md#build-and-run) built, run

```powershell
./antt/target/release/antt.exe check -j 1 --no-cache arm64-model/arm64/src
```

- [Integer](arm64/src/Integer.antt) and [Vector](arm64/src/Vector.antt) define
  the scalar and vector operations used in the original checksum model.
- [Encoding](arm64/src/Encoding.antt) gives the small compiler's instruction
  words and 32-bit arithmetic. Branch fixups here use word offsets.
- [Decode](arm64/src/Decode.antt) extracts instruction fields independently.
  [Machine](arm64/src/Machine.antt) executes them at absolute byte PCs, with
  little-endian memory, X and packed SIMD registers, and NZCV flags.
  Its function runner stops at the first RET. Always check the return and
  fault fields. Running out of fuel does not establish a normal return.
- [Consistency](arm64/src/Consistency.antt) connects the compiler's three
  arithmetic operations on W1 and W0 to decoding and executing their words.

The [arithmetic](../rattle/windows-arm64/model/src/Lib.antt) and
[control](../rattle/windows-arm64/control/src/Lib.antt) certificates retain
their specialized stack and initialization checks. The
[zlib proofs](../rattle/windows-arm64/zlib/README.md) import the decoder and
machine directly. The portable kit includes the shared sources.

[Examples](arm64/src/Examples.antt) checks signed overflow in a branch,
FP/LR stack writeback, byte addressing, indirect branches and 16-lane
byte addition and exclusive OR. The conditional forms cover EQ through LE.

## Execute a flat binary

```powershell
./arm64-model/arm64-run/Run.ps1 ./program.bin -Base 4096 -Fuel 4096
./arm64-model/arm64-run/Test.ps1
```

[Run.ps1](arm64-run/Run.ps1) reads little-endian 32-bit instruction words
and asks AnTT to normalize [Program.execute](arm64/src/Program.antt).
Code starts at the aligned base. Initial data and registers are zero
except for SP (1 MiB) and a sentinel link register. Nested returns
resume execution. A return to the sentinel reports W0, SP, FP and LR.
A bad fetch, unsupported word, BRK or timeout is an error. The input
is never executed natively. The generated project remains in
`arm64-model/build/run`. Use a separate `-Directory` for concurrent runs.
Pass `-Checker` for an alternate AnTT executable.

## Compare with hardware

Run `./arm64-model/hardware/Test.ps1` on Windows ARM64 with LLVM MinGW.
The [probe](hardware/probe.s) exercises a stack frame, signed compare,
branches, W arithmetic and NEON. Its C driver prints the linked words
and 209 native results (81 boundary pairs and 128 deterministic pairs).
AnTT runs those words on each pair at a synthetic address and checks
the result and restored model frame. This tests one function on a
finite input set. It does not prove the hardware implements the model.

## Windows user processes

After `Test.ps1` and `TestControl.ps1` in `rattle/windows-arm64` have built
the small examples, run from the repository root

```powershell
./arm64-model/arm64-run/Run.ps1 -PE rattle/windows-arm64/build/count/count.exe
./arm64-model/arm64-user/Test.ps1
```

[Image.ps1](arm64-run/Image.ps1) is a trusted extractor for the small
compiler's [PE32+](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format)
layout. It requires the entry point at the beginning of .text. It reads
.rdata and the three named KERNEL32 import slots when present. The
[AnTT model](arm64-user/src/Lib.antt) installs synthetic addresses there
and follows the actual linked instructions through the console adapter
and import thunks. It models [GetStdHandle](https://learn.microsoft.com/en-us/windows/console/getstdhandle)
for stdout, synchronous [WriteFile](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-writefile)
from the message table and ExitProcess. Use `-WriteMode Short` or
`-WriteMode Fail` to exercise the adapter's error returns.

This checks the modeled SP alignment at API calls and restores SP, FP
and LR on normal return. The initial register state is fixed, API calls
preserve other registers, and output is captured as bytes. This is one
execution under explicit assumptions. It omits arbitrary DLLs, relocation,
page protections, unwinding and OS internals. The zlib filters require
a C runtime and remain outside this loader's supported programs.

## Rattle MIR proofs

Run the instruction-selection proofs from the repository root with

```powershell
./antt/target/release/antt.exe check -j 1 --no-cache arm64-model/arm64-mir/src
```

[Arithmetic](arm64-mir/src/Arithmetic.antt) constructs Rattle MIR
statements of the form `local0 = local1 op local0` for strict `u8`
addition, subtraction and multiplication. It uses the upstream
[binary_value](../rattle/logic/semantics/language/src/Operators.antt)
to evaluate the operators. Local 1 lives in W1 and local 0 in W0.
Both X registers must initially contain byte values.

- `compiled` proves that selecting instructions for any sequence of
  these assignments produces the expected words.
- `preserves` proves that the MIR result is undefined exactly when
  an intermediate range check fails. The hardware instructions
  themselves wrap at 32 bits and do not enforce the byte range.
- `correct` proves that when all checks pass, decoding and executing
  the selected words leaves the MIR result in register 0.

[Compare](arm64-mir/src/Compare.antt) connects the six unsigned
comparisons to the Windows control checker's branch decisions and the
flags after `CMP W1, W0`. It proves the PC update given a decoded
conditional branch, with concrete forward and backward encoding checks.

[Expressions](arm64-mir/src/Expressions.antt) connects the arithmetic
compiler's expanded expression trees to the same strict MIR operators.
For every tree accepted by `winarm.valid` it proves that the two evaluators
agree. [Build.ps1](../rattle/windows-arm64/Build.ps1) applies this theorem
to each arithmetic-only program in the generated `mir_value` certificate.
This covers trees that require spills as well as single operations.

The statement evaluator and selector here are specific to this layout.
The proofs leave register allocation, control-flow graphs, instruction
fetch, parsing and the LLVM compilation of zlib outside their scope.

## Scope

This models selected instruction forms and operand combinations from
trusted programs. The memory function is total. Callers must justify byte
ranges, valid operands, nonwrapping addresses and access permissions.
Unknown words fault, but successful decoding alone does not establish a
valid A64 program. This is not a sandbox. Exceptions, translation,
concurrency, weak memory and privileged execution are outside the model.
