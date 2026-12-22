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

## Scope

This models selected instruction forms and operand combinations from
trusted programs. The memory function is total. Callers must justify byte
ranges, valid operands, nonwrapping addresses and access permissions.
Unknown words fault, but successful decoding alone does not establish a
valid A64 program. This is not a sandbox. Exceptions, translation,
concurrency, weak memory and privileged execution are outside the model.
