# Compile Rattle programs on Windows ARM64

Extract the entire zip. Open PowerShell 7.4 or newer in the extracted folder.
Use native ARM64 LLVM MinGW on PATH, including clang, llvm-nm and llvm-readobj.
The linked-code proofs currently target the output of LLVM MinGW 20261117
(Clang 23.1.6) with -mcpu=native on Snapdragon X. Different code generation
can cause AnTT checks to fail even when the programs run.

```powershell
Set-Location rattle/windows-arm64
./Build.ps1 -Source examples/count.rt -Run
./zlib/LLVM.ps1 -Verify
./zlib/Test.ps1 -LLVM
'hello' | ./build/llvm/compress.exe 6 | ./build/llvm/decompress.exe
```

The kit includes prebuilt native front ends and the AnTT checker. They were
built with Rust. Using them requires no Rust installation, Cargo, Git or
symlink support. Edit the included sources and rerun the build commands.
The checked compiler handles small closed programs like the two examples.
The separate experimental LLVM compiler accepts the included zlib dialect
and assumes trusted, well-typed inputs. Verification checks selected ARM64
routines and tables and does not prove complete codec correctness.

Run `./Test.ps1` and `./TestControl.ps1` for the checked compiler suites.
Run `./zlib/TestVerification.ps1` after the LLVM build for negative tests,
sample proofs and native checksum and Huffman probes. For a small trusted
zlib stream, run `./zlib/Verify.ps1 -StreamPath ./sample.zlib`. Both native
decoders must agree and AnTT must derive the same bytes from the format
specification. This checks that individual stream.

To compare against zlib and
libdeflate, run `./zlib/Benchmark.ps1 -LLVM -Level 6`. This needs llvm-ar,
Windows tar and the pinned downloads. Results go to
`build/llvm/canterbury-6-summary.csv`. The legacy rustc dialect, adapter
and compiler bootstrap are separate developer workflows.

After building the count example, run the linked Windows program on the
AnTT model and inspect its output and exit status using

```powershell
../../arm64-model/arm64-run/Run.ps1 -PE ./build/count/count.exe
```

The PE runner covers the small compiler's examples and their console
adapter. The zlib filters use separate function-level proofs.

Check the proofs for strict byte arithmetic and unsigned comparisons
against Rattle's MIR operators from the same directory with

```powershell
./tools/antt.exe check -j 1 --no-cache ../../arm64-model/arm64-mir/src
```

The instruction-selection proofs assume a fixed assignment of two locals
to W1 and W0. Arithmetic-only builds also check the expanded expression
tree against Rattle's strict byte operators using the expression theorem.
