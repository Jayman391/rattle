# Experimental Windows ARM64 dialect

The checked compiler in the parent directory handles small closed programs.
This separate, opt-in frontend compiles a larger executable dialect. It makes
**no verification claim**. Build only trusted inputs. In particular, ordinary
Rust code and macros can run with the privileges of the compiler or program.

## Source and backend boundaries

- `syntax.rs` tokenizes a source file, skipping trivia, then recognizes named
  and unnamed contract clauses, ghost bindings, proof blocks and assembly
  alternatives. It counts nested braces, preserves source offsets and keeps
  the portable body after an x86 assembly block. It never evaluates AnTT.
- `lib.rs` implements a rustc procedural macro using the shared Rust grammar.
  It loads external modules from the adjacent `.rt` files, parses items with
  syn, lowers runtime paths, removes proof-only model implementations and
  maps a byte entry result to a Windows exit status. The host compiler handles
  structs, enums, generic functions, matching, borrow checking and code
  generation. No temporary Rust source tree is required.
- `runtime.rs` supplies the subset of vector initialization, slice chunks,
  lane operations, byte arguments and standard handles used by the example.
  It uses UTF-8 Rust arguments, fixed-size arrays for vector lanes, and
  standard-library I/O. It does not implement the entire Rattle library.
- `kernel.rs` is a separate compiler for scalar modules. It parses the same
  executable grammar, infers unsigned widths and emits LLVM IR. Stack slots
  hold mutable locals. Explicit branches check bounds, divisors and shifts.
  It supports functions, constants, tuples, shadowing, while loops, immutable
  byte slices and suffixes, casts, arithmetic, comparisons and selected methods.
  The external entry shape is `pub fn(&[u8]) -> u32`. Internal functions may
  have multiple arguments and tuple results. The generated ABI wrapper passes
  a pointer and a length. Both build modes use it for the checksum crate.
- [The whole codec backend](src/whole/mod.rs) is the `codec` subcommand of
  `rt-kernel`. It shares the syntax reader and uses syn as a parser.
  It has its own symbol table, type inference and LLVM emitter.
  [world.rs](src/whole/world.rs) resolves imports, methods, constants,
  structures, enums and signatures across the selected crate graph.
  [expr.rs](src/whole/expr.rs), [flow.rs](src/whole/flow.rs) and
  [methods.rs](src/whole/methods.rs) lower expressions, control flow and
  library operations. Each function receives a pointer to a result slot
  and pointers to argument slots. LLVM promotes scalar slots during
  optimization. [abi.ll](src/whole/abi.ll) bridges that private convention
  to the C runtime. Only reachable functions are emitted.
  [LLVM.ps1](../../zlib/LLVM.ps1) drives this mode without loading the
  procedural macro or the Rust runtime.
- [Dialect.ps1](../../Dialect.ps1) drives both backends. The
  [zlib build](../../zlib/Direct.ps1) specifies the crate dependencies and
  variant aliases explicitly. Windows support for the AVX-512 variant is
  outside this experiment.

The whole codec path targets the current example. Its crate graph and public
entry points are fixed. It implements the generic patterns, vector widths,
matches and slice operations that occur there. It assumes well-typed input.
It does not check ownership or lifetimes. Some invalid or unsupported
constructs cause compiler panics and others may generate incorrect code.
Use the upstream portable fallback bodies for x86 assembly. The scalar and
whole codec compilers have separate type systems and IR generators.

These frontends accept only a subset of Rattle and can differ from its
semantics. The scalar backend treats usize and u64 alike on this target,
uses wrapping unsigned arithmetic and traps on failed runtime guards.
The macro frontend uses optimized Rust semantics. Source errors from rustc
may point at the macro invocation. Neither path proves the user's contracts,
termination, compiler correctness or ARM64 memory behavior.

## Check the compiler

Run in this directory.

```powershell
cargo +stable-aarch64-pc-windows-gnullvm test --locked
../../zlib/LLVM.ps1
../../zlib/Test.ps1 -LLVM
../../zlib/Direct.ps1
../../zlib/Test.ps1 -Direct
llvm-nm ../../build/zlib/checksum.obj
```
