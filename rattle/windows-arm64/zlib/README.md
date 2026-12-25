# Native zlib on Windows ARM64

## Independent LLVM build

This path compiles the original `faster` and `lean-zip` encoder, decoder,
zlib wrapper and Adler-32 sources to LLVM IR. Clang emits native Windows
ARM64 executables. The target build uses no Rust compiler, generated Rust
source, C compression library or x86 emulation. **The backend remains experimental.**
It assumes trusted, well-typed source and uses the example's portable algorithms.
The x86 verification result does not carry over. The optional AnTT checks below
cover specific parts of the ARM64 output.

Use PowerShell 7.4 or newer with ARM64 LLVM MinGW on PATH. Start in
the [portable kit](../README.md#build-without-a-rust-installation) to build
and verify with no Rust installation. In a source checkout the default
build uses Cargo with `stable-aarch64-pc-windows-gnullvm` for the host
compiler.

```powershell
Set-Location rattle/windows-arm64/zlib
./LLVM.ps1
'hello' | ../build/llvm/compress.exe 6 | ../build/llvm/decompress.exe
'hello' | ../build/llvm/lean_compress.exe 6 --raw | ../build/llvm/decompress.exe --raw
./Test.ps1 -LLVM
```

With a prebuilt host compiler, pass its path to skip Cargo and rustc entirely.
The benchmark also needs `llvm-ar`, Windows tar and the pinned downloads.

```powershell
$compiler = '../frontend/dialect/target/debug/rt-kernel.exe'
./LLVM.ps1 -Compiler $compiler
./Benchmark.ps1 -LLVM -Compiler $compiler
./Benchmark.ps1 -LLVM -Compiler $compiler -Corpus silesia
```

The output directory `../build/llvm/` contains the LLVM modules, ARM64
objects, four filters and separate benchmark data. Compression defaults
to level 6 and accepts 0 through 10. Use `--raw` on both ends for DEFLATE
without the zlib header and checksum. Invalid streams exit with code 2.
The [small C runtime](llvm/runtime.c) supplies binary standard I/O, argument
parsing and temporary allocation. It reads a whole input and releases
temporary storage after each operation. It is single-threaded. Failed runtime
guards and allocation failures can abort the process.

The optional cross-build test uses the earlier Rust adapter as a byte oracle.
Run `./Build.ps1` and `./Prepare.ps1` first, then
`./Test.ps1 -LLVM -CompareAdapter -Canterbury`. This compares both encoders
at all 11 levels on all 11 files and checks cross-decoding. The regular LLVM
test also checks raw streams with .NET. See the [compiler scope](../frontend/dialect/README.md).

## AnTT checks on the linked filters

Use the bundled checker or build the [native AnTT checker](../README.md#build-and-run)
first. From this directory, with `llvm-nm` on PATH, use any of the following
commands.

```powershell
./LLVM.ps1 -Verify        # Build, then check the linked instructions
./Verify.ps1              # Check existing binaries without running them
./Verify.ps1 -Samples     # Also run the four trusted local filters
./TestVerification.ps1    # Test rejection, then recheck the real build with samples
```

`LLVM.ps1 -Verify`, `Verify.ps1` and `TestVerification.ps1` accept `-Checker`
for another AnTT binary. `Verify.ps1` also accepts `-Directory` for a
directory containing the four unstripped LLVM executables. The checker runs
with one worker, no cache and no holes. A failed post-link check leaves the
files on disk for inspection. Different LLVM versions or CPU tuning may produce
a different instruction sequence and fail the check.

To check a small, trusted zlib stream against the format specification,
pass its path to the verifier. Both native decoders must succeed and agree.
AnTT then checks that `Zlib.decode` returns those bytes on that input.
The checker can run out of memory for large streams or long outputs.

```powershell
'hello' | ../build/llvm/compress.exe 6 > ../build/hello.zlib
./Verify.ps1 -StreamPath ../build/hello.zlib
```

### What the proofs establish

[Frame.adler32_correct](proof/Frame.antt) is the entry-to-return theorem
for the ARM64 **block model**. Given a readable input of any representable
length, it returns the example's [Adler-32 specification](../../examples/zlib/format/specs/Adler32.antt)
over the original bytes. It restores SP, returns to the incoming X30 and
preserves X18, X19–X29 and the low halves of V8–V15. This includes empty
input, which returns 1 without loading any input bytes.

| Model | Proof |
| --- | --- |
| [Dispatch](proof/Dispatch.antt) | Derives the chunk size, vector and scalar counts from the remaining length. Neither bounds check reaches BRK on a valid slice. |
| [Address](proof/Address.antt) and [Rows](proof/Rows.antt) | Compute the eight row bases, bound the scheduled reads and show the sums fit in 32 bits. |
| [Simd](proof/Simd.antt) and [Scalar](proof/Scalar.antt) | Account for all eight lanes, leftover columns and the single-byte and four-byte tails. |
| [Bridge](proof/Bridge.antt) | Uses the original [column-sum identity](../../third_party/adler2/checksum/proofs/Sums.antt) and [register arithmetic](proof/src/Lib.antt) to prove that a chunk update agrees with folding `Adler32.step`. |
| [Kernel](proof/Kernel.antt) | Initializes the checksum, reads the input at X0, advances X0 and X1, and proves by induction that the loop finishes in at most `ceil(length / 4096)` iterations. |
| [Frame](proof/Frame.antt) | Models the 192-byte frame, the two SIMD scratch slots, the spill and reload instructions and normal return. Proves that stack writes leave the input unchanged. |

For every filter the [PE reader](proof/Image.ps1) reads the linked words
and resolves the six ADRP/LDR pairs into `.rdata`. AnTT compares **all 308
words** from entry through the trailing BRK with [Layout.image](proof/Layout.antt),
including the relocated immediates. It also checks all 96 constant bytes.
[Audit](proof/Audit.antt) checks the body between the saves and restores for
stores outside the two scratch locations and writes to X18, X29 or SP.
It applies only to the instruction forms in this layout.

### Instruction-level checks

[Decode](../../../arm64-model/arm64/src/Decode.antt) reads bit fields from ARM64 words.
[Machine](../../../arm64-model/arm64/src/Machine.antt) fetches an instruction at the current PC,
updates registers, C and Z flags and little-endian byte memory, and follows
the resulting PC. It models packed 128-bit SIMD registers and the instruction
forms used here. Every linked Adler-32 word must decode.

[Native.adler32_correct](proof/Native.antt) connects decoded arithmetic to
the entry-to-return theorem for arbitrary valid inputs. For each chunk it
executes the SIMD loop and reduction, feeds the three resulting registers
to the scalar columns, processes the tail and branches on the decoded
chunk update. It proves equality with the block model, including the
empty case and multi-chunk inputs.

The theorem uses a scheduler that supplies live registers at region
boundaries. It indexes each chunk from zero, computes iteration counts
for the scalar and tail loops, and uses the block model's guard and
frame logic. A proof that a single PC-driven run of the whole linked
function always establishes these region entry conditions remains open.

The following symbolic checks cover the individual regions.

| Instructions | What AnTT checks |
| --- | --- |
| Eight-word `compress_bound` | For `2*n < 2^64`, execution returns `Zlib.stored_size n` to X30. |
| [Prologue and epilogue](proof/Spills.antt) | The 192-byte frame saves and restores X19–X28, X30 and D8–D15. The body may change temporary registers and both scratch vectors. It must preserve SP, X18, X29 and the saved slots. |
| [Chunk update and packing](proof/Refine.antt) | The decoded update produces the block model's registers and branch target. ORR packs the result. |
| [Dispatch and guards](proof/Gates.antt) | Each PE's relocated loads and scratch stores have the expected effects. With valid bounds, the row and tail checks bypass BRK. The 64-byte threshold selects SIMD. |
| [SIMD data path](proof/Vector.antt) | [Packed](proof/Packed.antt) relates 128-bit register values to the exact sums for all eight lanes. The proof covers shuffles, widening, weights, prefix sums and multiply-adds. |
| [SIMD loop](proof/Flow.antt) | Starting with the specified constants and row pointers, PC-driven execution follows the back edges through every batch and [reduces](proof/Lanes.antt) the results to W20, W19 and W7. |
| [Scalar loop](proof/Residual.antt) | PC-driven execution of the 36-word body carries the eight row pointers and three sums across every back edge. It reaches the exit at +0x3e4 with unchanged memory and matches [Columns](proof/Columns.antt) modulo 2³². |
| [Tails](proof/Suffix.antt) | A continuous run from +0x3ec follows the length and bounds checks, the single-byte loop and the optional four-byte group. It reaches the chunk update at +0x80 with the expected sums and unchanged memory. |

[Continuous.result](proof/Continuous.antt) connects a single PC-driven
run to the same Adler-32 specification. For each of the four filters,
the generated `*_all_*` proofs cover **every byte string at 134 lengths**
(0 through 128, then 255, 256, 512, 1024 and 2048). They use fixed input
and stack addresses, seeded registers and the linked constant pool. Each
`*_exact` equality connects the modeled image to the linked words. The
run must return within 10,000 instructions with the right checksum, SP,
return address and preserved registers. Symbolic runs at 4095 and 4096
exceeded the checker's term memory limit on this machine.

For each PE, AnTT also runs the **actual linked checksum words** in the
instruction model at their linked addresses. The six aligned SIMD constants
must form one contiguous pool. The input is a byte ramp starting at 65 and
wrapping at 256. The 12 lengths are 0, 1, 7, 8, 63, 64, 71, 127, 128, 4095,
4096 and 4097. Each replay must return within 10,000 instructions, agree
with `Adler32.adler32` and preserve the seeded registers, SP and return
address. These checks use synthetic input and stack memory.

### DEFLATE stored blocks

[Stored](proof/Stored.antt) checks three fragments in each filter. With
an empty bit buffer and a 16-bit length, the five-word and seven-word
sequences in `write_stored` store LEN and 65535 − LEN respectively and
advance the cursor by two bytes each. The stores are eight bytes wide.
The proof also checks the little-endian halfwords read back when the
second store starts two bytes after the first.

The seven instructions in `rt_codec.inflate` assume X23, X8 and X10 address
the two fields and X9 holds the available input after them. AnTT proves the
branch falls through exactly when LEN fits and LEN + NLEN equals 65535,
the complement check in [Deflate.stored](../../examples/zlib/format/specs/Deflate.antt).
The surrounding alignment, capacity checks, possible flush and payload
copy remain outside these proofs.

### Huffman codes and backreferences

[Codes](proof/Codes.antt) proves the rank arithmetic and 15-bit reversal
in the shared `Code.set` path, assuming valid lengths, ranks and table
contents. It also checks the 11-bit primary lookup in lean's symbol loop.

[Construction](proof/Construction.antt) counts lengths, computes bucket
offsets and thresholds, and proves that placing symbols in input order
preserves the canonical ranks. [Tables](proof/Tables.antt) serializes
these fields and the reversed words into the ARM64 object layout. Its
`decode` theorem starts with at most 288 lengths of at most 15 bits, a
final threshold at most 32768, nonwrapping table space and an intact,
disjoint reversal table. It derives the canonical table conditions and
runs the faster lookup on the modeled bytes.

The checker compares all 201 words of [Code.set](proof/SetCode.antt)
with each linked image and checks the addresses of the reversal table,
`memmove` and `memset`. It models the two library calls by their memory
effects. Six entry-to-return cases per layout cover empty, all-zero,
sparse, 15-bit, oversubscribed and fixed-distance codes.
[SetLoops](proof/SetLoops.antt) proves one iteration of symbol collection,
histogram counting and stable placement, including guards and loop
branches, from their register and memory conditions.
[Totals.prefix](proof/Totals.antt) checks the 96 instructions that turn
a correct histogram into thresholds and offsets, including the decision
to skip sorting. It uses fixed object and scratch addresses.

[Lean](proof/Lean.antt) checks four fragments of the lean symbol loop.
They cover direct and secondary lookups, the subtable index and available
bit checks, bit consumption, and the branches for literals, end of block
and reserved symbols. These proofs assume the incoming lookup entries.

For faster, [Find.correct](proof/Find.antt) runs the complete 100-word
`Code.find` image with a budget of 71 instructions. The proof follows the
PC through reversal, all length choices, rank, bounds checks, the two
output stores and return, including the two possible trap paths for
malformed tables. The checker compares the entry and reversal table
addresses with the linked PE's preferred addresses.

[Canonical.find_symbol](proof/Canonical.antt) proves the original
[`Code.find` contract](../../examples/zlib/common/src/code.rt) for every
input word given valid canonical tables in memory. It uses the example's
[At predicate](../../examples/zlib/lemmas/specs/Look.antt) and
[limit lemmas](../../examples/zlib/lemmas/specs/Limits.antt). A positive
length identifies the symbol at the low bits of the input. A zero length
means no symbol matches. Both cases return to X30 without a trap.
The caller must supply readable tables and a writable result pair.
The proof assumes the code lengths, thresholds, first indices and sorted
symbols agree, and that the reversal table is loaded at its checked address.

AnTT checks each PE's 256 reversed bytes, fixed code lengths,
distance and length bases and extra-bit counts, and the dynamic header's
code-length order against the example specifications.

[Copy.correct](proof/Copy.antt) proves that the logical output prefix of
the padded-window copy model equals [Deflate.copy_back](../../examples/zlib/format/specs/Deflate.antt).
It assumes a positive match length, a valid distance into prior output,
nonwrapping addresses and 64 spare bytes after the logical end. The
decoder may overwrite padding.

| Distance | Checked path |
| --- | --- |
| 1 | Verify the arguments and linked call target, then use the byte-fill contract of `memset`. |
| 2–31 | [Matches](proof/Matches.antt) follows the ARM64 back edge and proves that doubling the stride through 32 preserves the repeating pattern. |
| 32 and above | [Far](proof/Far.antt) follows the 64-byte loop. The second load sees the preceding store, which matters for distances 32–63. |

These proofs start with the copy routine's register and memory conditions.
They exclude the caller, frame handling, the final cursor store, the
unpadded fallback and the implementation of `memset`. A general proof that the linked
constructor establishes the modeled fields across all iterations remains
open. The lean table builder, full symbol loop, bitstream parser and codec
also lack an end-to-end ARM64 proof.

### Scope and assumptions

The checksum input must contain bytes and have a nonwrapping end pointer.
The caller supplies an aligned SP and a writable 192-byte frame disjoint
from the slice. The constant pool must remain intact across scratch writes.
The instruction semantics, AnTT and its native arithmetic extension,
symbol lookup, PE extraction, Windows loader and hardware remain trusted.
The results cover normal returns. Exceptions, unwinding and compiler
correctness remain outside the theorems.

### Inspecting the results

`../build/llvm-proof/src/Evidence.antt` records word equalities and replays.
The driver copies the format specifications and fills in their five literal
tables from `format/src/tables.rt`. With `-Samples`, `Samples.antt` records
captured zlib streams and decoded bytes for binary data at level 0, repeated
bytes at level 6 and empty input at level 10. Both native decoders must
reject a flipped checksum, a truncated header, corruption of each LEN/NLEN
byte and a short payload with a valid complement. AnTT independently evaluates
`Zlib.decode` on these cases. Eleven additional fixtures exercise fixed and
dynamic Huffman codes, overlapping matches, reserved symbols, out-of-range
distances and an oversubscribed tree. The longest matches copy 258 bytes
at distances 1 and 33. One fixture forces a secondary lookup with 15-bit
codes sharing an 11-bit prefix. Another copies from a preceding stored
block. Native execution and capture are trusted.

The negative test changes 46 code and data ranges across four disposable
copies. It requires an AnTT mismatch for every range and never executes the
changed binaries. It also compares 188 native checksum trailers to a
byte-at-a-time oracle, including all-255 input at 4096 bytes.

`TestVerification.ps1` uses Clang and the build's `checksum.obj` to link a
[Windows guard-page probe](llvm/adler_probe.c). It runs the same layout
checks on that executable with `-IncludeProbe` before calling the checksum.
For every length from 0 through 8193, the test puts the read-only input
against each inaccessible boundary in turn, compares the answer to an
independent byte recurrence and [checks the saved registers](llvm/checked_call.s).
These 16,388 calls exercise native code separately from the formal proof.

[TestHuffman.ps1](TestHuffman.ps1) exposes internal functions to a
[native probe](llvm/huffman_probe.c) with assembler aliases and checks
the object code against the original `.text` bytes before linking.
For each codec it checks 16 construction cases and compares all 32,768
prefixes for 15 tables against an independent canonical code calculation.
The faster probe calls `Code.find`. The lean probe reads the tables
produced by `Table.fill`, resolving links in C. The stream fixtures above
exercise the actual lean decoder. `TestVerification.ps1` runs both probes.

## Earlier rustc-assisted build

Run these commands from the repository root in PowerShell 7.4 or newer with
Rust's `stable-aarch64-pc-windows-gnullvm` toolchain, Cargo, LLVM MinGW for
ARM64, and `llvm-ar` on PATH. Cargo fetches the locked frontend dependencies
on the first build.

```powershell
Set-Location rattle/windows-arm64/zlib
./Direct.ps1
'hello' | ../build/zlib/compress.exe 6 | ../build/zlib/decompress.exe
./Test.ps1 -Direct
./Benchmark.ps1 -Direct
./Benchmark.ps1 -Direct -Corpus silesia
```

`Direct.ps1` compiles the original [zlib example](../../examples/zlib/README.md)
and its dependencies. Both `faster` and `lean-zip` provide `compress`,
`decompress`, `sized`, and `round_trip`. The latter variant uses a `lean_`
prefix. The build also includes the reference decoder and upstream timing
driver. All are native Windows ARM64 binaries.

This path is **unverified**. The [dialect frontend](../frontend/dialect/README.md)
loads the original modules and uses rustc for the shared executable grammar.
Its native kernel backend emits `../build/zlib/checksum.ll` directly from
the Adler-32 library. Clang builds the ARM64 object and the filters link it
statically. The build uses no generated Rust source files, regex adapter or
C compression library. It does not run AnTT or the upstream self-hosted
Rattle compiler. The original x86-64 theorem does not cover these binaries.

Direct runs write binaries and timings in `../build/zlib/`. Benchmark inputs
and the two C baselines are shared with the adapter under `./build/`.
To compare both encoders byte for byte on the binary fixture, build both
paths and run `./Test.ps1 -Direct -CompareAdapter`.

## Original adapter baseline

Use PowerShell 7.4 or newer for binary pipelines between native programs.
Install the Rust `stable-aarch64-pc-windows-gnullvm` toolchain with rustup and
put LLVM MinGW for ARM64 on PATH. Start in the repository root.

```powershell
Set-Location rattle/windows-arm64/zlib
./Build.ps1
'hello' | ./build/compress.exe 6 | ./build/decompress.exe
'hello' | ./build/lean_compress.exe 6 | ./build/lean_decompress.exe
./Test.ps1
```

The first pair uses `faster`, the second uses Rattle's translation of
`lean-zip`. Both accept compression levels 0 through 10 and default to 6.
They read whole inputs into memory. Use binary pipes or redirected files for
compressed data. An invalid stream exits with code 2. The tests inspect PE
machine types, cross-decode binary data at every level, and exercise empty,
truncated and checksum-damaged streams.

`Build.ps1` reads the example and its dependencies directly from the checkout.
It writes Rust sources and binaries under `build/`. The adapter removes
contracts, ghost declarations and proofs, selects the portable code following
assembly blocks, and specializes the planner for `Kernels::None`. It adapts
slice, allocation, SIMD and CLI operations to stable Rust. Rust and LLVM
compile the result at optimization level 3 for this CPU. This is specific to
the current source layout and syntax. Review the generated files and rerun
the checks after changing the example. The AVX-512 variant is excluded.

## Compare

From the same directory run any of the following. The benchmark also needs
`clang`, `llvm-ar`, Windows `tar.exe` and internet access on the first run.

```powershell
./Benchmark.ps1
./Benchmark.ps1 -Corpus silesia -Level 6
./Benchmark.ps1 -Corpus canterbury -Level (1..9)
./Benchmark.ps1 -Corpus canterbury -Level 6 -ReportOnly
```

The default is Canterbury at level 6 with five repeats. `Prepare.ps1` uses the
upstream [source list](../../examples/zlib/benchmark/sources.txt), checks
zlib's archive and libdeflate's source tree, and checks each input against
[corpus.sha256](../../examples/zlib/benchmark/corpus.sha256). It compiles
the two C libraries with Clang at `-O3 -mcpu=native`. Only the benchmark
links those libraries. Each run writes raw times in nanoseconds to
`build/<corpus>-<level>.csv` and a summary beside it.

## What the benchmark measures

Each repeat runs in a new single-threaded process. Synthetic inputs warm
the codecs and test cross-decoding and checksum rejection. Then each encoder
compresses each corpus file once. Every decoder reads each of the four
streams, and every result is checked byte for byte outside the timed call.
File and codec order rotate. The driver reuses 64 MiB buffers and C library
state. The ports allocate their own tables per call. The report takes the
median time for each file and encoder, then the geometric mean of speeds.
Decoding weights all four encoders equally.

This is a subset of the [upstream benchmark](../../examples/zlib/benchmark/README.md).
It times the zlib wrapper including Adler-32. It omits raw DEFLATE, cold
starts, the held-out set, PGO, large pages, CPU pinning and the other
libraries. The original authors used both of these corpora for tuning.
Scheduling and CPU frequency can affect the measurements, especially on
small files. Treat close results as ties.
