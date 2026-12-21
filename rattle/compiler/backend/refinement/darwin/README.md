# Darwin process model

A model of an arm64 Mach-O process on macOS, iOS and the iOS Simulator. The model is part of the trusted base.

| Module | Contents |
|---|---|
| `MachO` | File bytes, load commands, chained imports, exports and page permissions |
| `Dyld` | Segment loading and binding of the global offset table (GOT) without interposition |
| `LibSystem` | The calling convention and results of the `libSystem.B.dylib` calls that the runtime makes |
| `Behavior`, `Traces` | What a run shows, reusing `RattleBehavior` |
| `Process` | Threads, steps and fair runs, over `RattleArm64` |
| `Instructions` | How a Darwin instruction step matches the processor and its store buffer |
| `Executable`, `Claim`, `Library` | `IsCompiledFrom`, `MeetsClaim` and `IsCompiledLibraryFrom` |
| `Threads` | `darwin_simulation_runs_as` derives `RunsAs` from a fair simulation |

## Stage 0

For Rattle source, use [the Stage 0 driver](../../../../reference/stage0/README.md#apple-targets). It checks the target, the 2 GiB image bound and both Mach-O layouts. Signing may change the header page and `__LINKEDIT`. The driver compares every byte between them. The [build proof](../../../../bootstrap/arm64/Compiled.antt) uses those bytes, the generated MIR and the directory. AnTT checks that the unsigned file contains the supplied pieces in order. It still trusts the driver to supply the results of `antt nf` and the actual file bytes.

The [smoke test](../../../../bootstrap/arm64/smoke.sh) builds a fixed MIR program with Rattle's arm64 linker. With AnTT and `build/mounts` ready, run these commands from `rattle/`.

```sh
bootstrap/arm64/smoke.sh
bootstrap/arm64/smoke.sh ios-simulator build/smoke-sim
bootstrap/arm64/smoke.sh ios build/smoke-ios
```

The first command runs the program on macOS. It checks the exact output `ARM64_STAGE0_OK` followed by a newline and exit status 42. Closing stdout, occupying descriptor 100 and opening descriptor 9999 exercise exits 1, 2 and 3. The other commands write ad hoc signed executables. For a provisioned app, run `bootstrap/arm64/smoke.sh --check-layout ios Example.app/Example` after signing. Stage 0 targets macOS 14.4 or iOS 17.4 and later.

## What is proved

For each smoke image, AnTT checks the file before and after signing. The check covers the arm64 header, segment and section mappings, platform, entry point, requested stack size, chained bindings, exports and signature range. The smoke test also checks the first three instructions against their expected encodings.

The script gives AnTT the file words, layout and compiler output from `antt nf`. It checks the same byte range as the driver, including the runtime, import slots, relocation table, constants and initialized variables. [`loaded_functions`](../../../../bootstrap/arm64/proof/src/Placed.antt) also checks each function at its relocated address. This trusts the script to supply the intended program and the right file.

The [linker proof](../../../../bootstrap/arm64/proof/src/Linker.antt) starts with a successful result for each piece. It recovers the sections, pointer list and code slots, including startup, the fixed runtime routines and the requested Darwin wrappers. The BSS and thread-local jobs check their entries even though they emit no bytes. For each linked thread-local variable, the proof checks the slot against the MIR layout and shows that its bytes start writable and zero-filled.

The [loader proof](../../../../bootstrap/arm64/proof/src/Relocations.antt) shows that dyld binds imports inside the GOT page. The relocation table and constants retain their bytes and are read-only. Initialized variables start writable. Each 24-byte relocation record has two readable offsets and names a writable eight-byte destination above the table.

For each valid launch, [`startup`](../../../../bootstrap/arm64/proof/src/Relocations.antt) constructs a Darwin execution that flushes each store immediately. [Entry](../../../../bootstrap/arm64/proof/src/Startup.antt) saves `argc`, `argv` and `envp` in X19–X21 and computes the image base in X22. The [relocation loop](../../../../bootstrap/arm64/proof/src/RelocationLoop.antt) writes the pointers. The [input loops](../../../../bootstrap/arm64/proof/src/InputLoop.antt) record all six input bounds without changing the code or import slots.

The [stack check](../../../../bootstrap/arm64/proof/src/StackProbe.antt) subtracts the size reported by [libpthread](https://github.com/apple-oss-distributions/libpthread/blob/main/src/pthread.c#L929-L1001) from the top of the current thread’s stack. If SP has at least 8 MiB plus 4,112 bytes below it, the process reaches the linked `main` with the required calling convention. SP is unchanged, X27 holds the stack limit, X28 is zero and X30 points to the exit sequence. Otherwise the process takes the overflow trap. One smoke run uses exactly the required space. A second launch with 16 bytes less traps before `main`.

The model assumes the three pthread calls succeed on entry and report the mapped stack bounds. It leaves libSystem’s own stack use unspecified.

For a safe MIR program, [`initial`](../../../../bootstrap/arm64/proof/src/InitialMemory.antt) places the static variables at their linked addresses and the input arrays at their launch addresses. [`main_memory`](../../../../bootstrap/arm64/proof/src/StaticBytes.antt) proves that the blocks are disjoint, lie outside the call stack and have the permissions MIR needs. Every initialized byte agrees with RAM, including zero-filled storage and relocated pointers. Uninitialized bytes may have any value.

The [input proof](../../../../bootstrap/arm64/proof/src/InputBytes.antt) checks the strings, both null-terminated pointer vectors and the six bounds. It also checks which MIR block each pointer refers to. If both vectors are empty, the empty string block starts just after `envp`.

[`observe`](../../../../bootstrap/arm64/proof/src/Relocations.antt) matches either startup outcome to MIR. At `main`, MIR is about to [reserve the first frame](../../../../bootstrap/arm64/proof/src/Entering.antt). For the trap, MIR declines that reservation. Both paths have an empty trace and satisfy the resource bounds.

With enough stack space, [`runs_main`](../../../../bootstrap/arm64/proof/src/Main.antt) starts the simulation with the registers and memory reached by startup. The proof checks the page permissions at entry and shows that the main thread can take its first instruction, even if the linker placed an overflow stub there. [`functions_compose`](../function/src/Proofs/Compose.antt) follows nested and recursive calls into their callees. Runtime calls still rely on their contracts.

For a ready thread in a live process, [`instruction_step`](src/Instructions.antt) requires a matching instruction fetch outside the library trampolines and Darwin permissions for the accesses the processor allows. With a drained buffer the thread can advance. Even with earlier stores pending, each `advancing` step by that thread matches a processor step using the bytes the thread sees. Atomic updates require both read and write permission. If an exclusive store discards its status in `WZR`, the [memory effect](tests/src/Lib.antt) distinguishes success from failure.

[`execute`](../../../../bootstrap/arm64/proof/src/Main.antt) constructs one such path from the function proof’s `Executes` contract. It can flush pending stores in order first. The same module proves that a matching instruction or any permitted flush by that thread preserves executable bytes, import slots, stack bounds, the event trace and the resource ledger. It assumes no pending store targets a read-only byte and no page is both writable and executable. Startup establishes both facts.

The [launch model](src/Process.antt) follows [XNU’s stack layout](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_exec.c#L5484-L5604). It assumes adjacent null-terminated `argv` and `envp` vectors above SP, followed by a possibly separate block of consecutive argument and environment strings. `argv_word`, `envp_word` and `string_byte` prove what the process reads there. The smoke tests inspect all six bounds at `main` with both lists empty, either list empty, and both populated.

On macOS, the iOS Simulator and an iPhone XS Max, the [argument example](../../../../reference/stage0/README.md#apple-targets) printed `Z` and exited 90 for `Z`, then printed `A` and exited 65 for `Alpha`. AnTT checked the developer-signed iPhone executable.

In a second test a helper replaced the middle bytes of a 32-bit word through a pointer. The caller read back `0x0a434241`, printed `ABC` and exited 66 on all three platforms. Changing one bit in the helper changed `C` to `B`. The re-signed macOS copy exited 3 before printing. Its layout passed, but AnTT rejected the modified code.

A test program followed two links in a cycle and added the values it found (25 and 17). Redirecting the first link to itself and re-signing the file changed the exit code from 42 to 34. The program printed the same text. The layout check passed and the payload check rejected the changed file.

[MatchesMIR](../../../../bootstrap/arm64/backend/tests/src/Lib.antt) checks six complete runs of the same typed program. Each starts at a valid launch with a nonzero slide, checks both fields of the message struct and the stack bounds at `main`, and reaches an exit with the same status and full event trace as a possible MIR execution. This includes the bytes sent to `write` and the stack argument to `fcntl`. The four native cases above are joined by a short write and an interrupted `dup` in the model.

In the [source example](../../../../reference/stage0/README.md#apple-targets), changing `ADD` to `SUB` in a copy of `plus` and signing it again changed the exit status from 37 to 31. The Mach-O layout checks passed. AnTT rejected the code comparison and could no longer derive the function contract for that file.

[`matches_return`](../../../../bootstrap/arm64/proof/src/Main.antt) assumes matching executions through the body of `main`, including the visible calls. It takes the last two MIR steps and uses source safety to show the result is a byte. Given the same execution invariant at return, `drain_for_exit` flushes the remaining stores and supplies the [exit proof](../../../../bootstrap/arm64/proof/src/Exit.antt) with the state it needs to call [`_exit`](../../../../bootstrap/arm64/proof/src/Bindings.antt). The final status and visible calls match MIR.

The [test driver](tests/src/Lib.antt) drains stores in order, supplies specific library replies and checks each step against `DarwinStep`. Changing the return value on the unused `math_test` branch from 99 to 98 in a copy of the executable left all six traces unchanged. The placement check rejected the modified file. Other schedules, replies and programs still require a compiler proof.

The [command proof](../../../../bootstrap/arm64/proof/src/Commands.antt) covers every stage-0 command, including overlapping moves. Given aligned code, a valid frame and the access rights in `CanRun`, the arm64 instructions produce the specified bytes outside temporary storage and preserve the saved registers.

[`compiled_body`](../../../../bootstrap/arm64/proof/src/Invariant.antt) recovers the frame plan from a placed function. [`assignment_done`](../../../../bootstrap/arm64/proof/src/Simple.antt) covers copies, unary and binary operations, casts, pointer arithmetic, funnel shifts, `choose_bits`, `size_of`, `align_of`, `const_value`, widening multiplies (`wide`), `select`, `black_box` and `prefetch`/`spin_loop` hints. [`aggregate_runs`](../../../../bootstrap/arm64/proof/src/Aggregates.antt) covers `construct`, `extract`, `variant_of`, `repeat` and `transmute`. [`Callees`](../../../../bootstrap/arm64/proof/src/Callees.antt) covers `size_from`, `align_from`, `is_same`, `function_pointer` and `table_pointer` using relocated descriptor and witness-table bytes from [`Tables`](../../../../bootstrap/arm64/proof/src/Tables.antt). [`Floats`](../../../../bootstrap/arm64/proof/src/Floats.antt) covers scalar IEEE-754 `f32`/`f64` arithmetic, comparisons and `rounding_cast` conversions.

[`linked_implements`](../../../../bootstrap/arm64/proof/src/Entering.antt) proves the function contract for descriptor calls (way 1) with no specialized instances, passing `has_tables` via `with_tables` for relocated descriptors and tables in `__DATA`. It derives the entry addresses and instruction bytes from the directory and loader. The proof requires an Apple arm64 program, a successful build, a valid launch, an image layout at most 2 GiB and unchanged bytes in the code section. The directory check requires each valid compiled body to pass `supports_body`. If the compiler emitted an overflow stub instead, the proof covers the stub.

The default smoke test applies the same theorem to its example and runs the native program. MIR checks argument and result types. The first six words arrive in X0–X5 and the rest on the stack.

The [stack guard](../../../../bootstrap/arm64/proof/src/Stack.antt) checks for subtraction wraparound and a stack pointer below X27. Either failure jumps to the runtime overflow routine while MIR can still decline the frame reservation. Compiler stubs use the same jump. The fixed-width jump adds 24 bytes per function. On success, execution skips it, saves X29 and X30, recovers the image base and copies the arguments into their local slots.

Two additional image checks start at `main` with deliberately constrained registers. Each reaches the linked `BRK #1` and takes a Darwin overflow step with unchanged memory and trace. These checks exercise the guard in isolation.

[`body_runs`](../../../../bootstrap/arm64/proof/src/Control.antt) covers supported assignments, [`bulk`](../../../../bootstrap/arm64/proof/src/Bulk.antt) (`copy_bytes`, `copy_nonoverlapping`, `fill_bytes`, `compare_bytes`), lane [`vector`](../../../../bootstrap/arm64/proof/src/Vectors.antt) statements, labels, Boolean branches, integer switches, blocks, loops, exits, returns, aborts, `with_witness`, direct/indirect/trait-table calls and late-method table traps. A switch tests keys in order, including both words of a 128-bit key. Each loop back edge pairs one silent MIR step with an arm64 branch, so both sides make progress even in an empty loop. Reaching `unreachable` or falling off the end of a function faults in MIR.

A [`with_storage` block](../../../../bootstrap/arm64/proof/src/Storage.antt) allocates an aligned stack slot, writes its address into the pointer local and releases it on fallthrough, exit or return. The proof tracks live slots across calls and loop iterations.

[Static, thread-local and exposed-provenance pointers](../../../../bootstrap/arm64/proof/src/Addressing.antt) require the linker to supply the correct offsets. The code adds X28 for thread-local storage. For [loads, stores, `variant_at` and `read_constant` on known witnesses](../../../../bootstrap/arm64/proof/src/Accesses.antt), MIR establishes which bytes the code may access. The proof checks the address and byte encoding, including unaligned accesses, zero-sized stores and the choice of NaN bits. It keeps the saved frame and unrelated locals intact.

For [direct, indirect and trait-table calls](../../../../bootstrap/arm64/proof/src/Calling.antt), the [argument proof](../../../../bootstrap/arm64/proof/src/Passing.antt) tracks the target in X9, the arguments, the result address in X8 and the return address in X30. The simulation pairs `BLR X9` with a MIR call. A matching callee exit lets the [caller resume](../../../../bootstrap/arm64/proof/src/Resuming.antt) with its other locals intact.

The example keeps an eight-argument sum live across a nested call that reuses a 128-bit input slot for its result. `main` reads a relocated pointer, writes the sum plus six to thread-local storage and copies the low byte through a mapped page.

[Runtime calls](../../../../bootstrap/arm64/proof/src/Routines.antt) cover page mapping, unmapping and remapping, thread creation, wait, wake and named system calls. Given the linked entries, the proof checks the arguments and pairs the native call with the MIR operation through `by_routine`. It resumes the caller for every answer allowed by that contract. Named calls pass up to six words. MIR keeps the complete operand list, including path lengths.

At the linked panic and overflow handlers, a live thread takes the corresponding Darwin trap step if the code, execute permission and trampoline bindings are preserved. Calls through `by_routine` still assume their runtime contracts. The current runtime declines thread creation and returns a null pointer for remapping. Both failures are allowed.

On a defined return, [`return_runs`](../../../../bootstrap/arm64/proof/src/Returning.antt) puts the value in X0 or the caller’s buffer, restores the saved registers and stack pointer, and resumes at the caller’s return address. Check these results with `antt check --no-cache bootstrap/arm64/proof/src` from `rattle/`.

`fetch_text_word` proves that file-backed instructions in `__TEXT` survive loading and GOT fixups. The separate [`LoadedSlicesPreserved`](src/Executable.antt) theorem requires identical bytes before `__LINKEDIT`, including the header. When signing changes that header, the driver checks each file separately.

`IsCompiledFrom` requires a defined `main` and a valid launch. On every permitted launch of a safe source, `RunsAs` requires each runnable thread to have a non-crashing step once its stores drain. A pending buffer can flush its oldest store. The [tests](tests/src/Lib.antt) prove the exit-zero example and rule out replacing its first instruction with a store to an unmapped page.

The POSIX call model reconstructs arguments from registers and the variadic stack slot, then uses the [Darwin call table](../../../../logic/darwin/calls/src/Rows.antt) to read the outgoing buffers. It saves the output destinations until the reply. A successful reply can overwrite only the returned prefixes of writable buffers. An error updates the thread's four-byte `errno` cell. These writes invalidate overlapping exclusive monitors.

## Open obligations

- The instruction proof still needs to be composed with MIR memory operations and runtime calls throughout `main`. A full process proof must establish the permissions for each access, preserve the execution invariant across other threads’ steps and show fair progress. Stage 0 also needs proofs for inline atomics, thread/sync steps and statements outside `supports_body`.
- The executable checker recognizes the linker's command order. It does not authenticate signatures or model the OS loader in full. The process model treats `__LINKEDIT` as loader metadata. The object-file model still takes its section and export records as inputs.
- The model cannot yet describe vectored I/O, `kevent`, or buffers whose sizes must be read through pointers. Those requests cannot step. Descriptor lifetimes, signal handling and child-thread startup still need a model.
