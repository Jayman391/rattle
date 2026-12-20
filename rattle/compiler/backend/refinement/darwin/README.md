# Darwin process model

A model of an arm64 Mach-O process on macOS, iOS and the iOS Simulator. The model is part of the trusted base.

| Module | Contents |
|---|---|
| `MachO` | File bytes, load commands, chained imports, exports and page permissions |
| `Dyld` | Segment loading and binding of the global offset table (GOT) without interposition |
| `LibSystem` | The calling convention and results of the `libSystem.B.dylib` calls that the runtime makes |
| `Behavior`, `Traces` | What a run shows, reusing `RattleBehavior` |
| `Process` | Threads, steps and fair runs, over `RattleArm64` |
| `Executable`, `Claim`, `Library` | `IsCompiledFrom`, `MeetsClaim` and `IsCompiledLibraryFrom` |
| `Threads` | `darwin_simulation_runs_as` derives `RunsAs` from a fair simulation |

## Stage 0

The [smoke test](../../../../bootstrap/arm64/smoke.sh) builds a fixed MIR program with Rattle's arm64 linker. With AnTT and `build/mounts` ready, run these commands from `rattle/`.

```sh
bootstrap/arm64/smoke.sh
bootstrap/arm64/smoke.sh ios-simulator build/smoke-sim
bootstrap/arm64/smoke.sh ios build/smoke-ios
```

The first command runs the program on macOS. It checks the exact output `ARM64_STAGE0_OK` followed by a newline and exit status 42. Closing stdout, occupying descriptor 100 and opening descriptor 9999 exercise exits 1, 2 and 3. The other commands write ad hoc signed executables. For a provisioned app, run `bootstrap/arm64/smoke.sh --check-layout ios Example.app/Example` after signing. Stage 0 targets macOS 14.4 or iOS 17.4 and later.

## What is proved

For each smoke image, AnTT checks the file before and after signing. The check covers the arm64 header, segment and section mappings, platform, entry point, requested stack size, chained bindings, exports and signature range. For every valid launch, the first three instructions save `argc`, `argv` and `envp` in X19–X21.

The script passes the file words, layout and compiler output from `antt nf` to the checker. [`loaded_functions`](../../../../bootstrap/arm64/proof/src/Placed.antt) checks each function against its file slice, including code outside the tested paths. It proves that every valid launch places those bytes at the aligned, relocated address in the process model. This step trusts the script to supply the compiler output for the intended program.

[MatchesMIR](../../../../bootstrap/arm64/backend/tests/src/Lib.antt) checks six complete runs of the same typed program. Each starts at a valid launch with a nonzero slide, checks the relocated pointer and stack bounds at `main`, and reaches an exit with the same status and full event trace as a possible MIR execution. This includes the bytes sent to `write` and the stack argument to `fcntl`. The four native cases above are joined by a short write and an interrupted `dup` in the model.

The [test driver](tests/src/Lib.antt) drains stores in order, supplies specific library replies and checks each step against `DarwinStep`. Changing the return value on the unused `math_test` branch from 99 to 98 in a copy of the executable left all six traces unchanged. The placement check rejected the modified file. Other schedules, replies and programs still require a compiler proof.

The [command proof](../../../../bootstrap/arm64/proof/src/Commands.antt) covers every stage-0 command, including overlapping moves. Given aligned code, a valid frame and the access rights in `CanRun`, the arm64 instructions produce the specified bytes outside temporary storage and preserve the saved registers.

[`compiled_body`](../../../../bootstrap/arm64/proof/src/Invariant.antt) recovers the frame plan from a placed function. [`assignment_done`](../../../../bootstrap/arm64/proof/src/Simple.antt) covers copies, unary and binary operations, casts, pointer arithmetic and funnel shifts that lower to a single command.

[`implements`](../../../../bootstrap/arm64/proof/src/Entering.antt) proves Rattle’s function contract for descriptor calls (way 1) with no specialized instances. The linker must map entry points to the placed code and resolve the overflow routine. MIR checks the argument and result types. The first six arguments arrive in X0–X5 and the rest on the stack.

The [stack guard](../../../../bootstrap/arm64/proof/src/Stack.antt) checks for subtraction wraparound and a stack pointer below X27. Either failure jumps to the runtime overflow routine while MIR can still decline the frame reservation. Compiler stubs use the same jump. The fixed-width jump adds 24 bytes per function. On success, execution skips it, saves X29 and X30, recovers the image base and copies the arguments into their local slots.

Two additional image checks start at `main` with deliberately constrained registers. Each reaches the linked `BRK #1` and takes a Darwin overflow step with unchanged memory and trace. These checks exercise the guard in isolation.

[`body_runs`](../../../../bootstrap/arm64/proof/src/Control.antt) covers supported assignments, labels, Boolean branches, integer switches, blocks, loops, exits and returns. A switch tests keys in order, including both words of a 128-bit key. Each loop back edge pairs one silent MIR step with an arm64 branch, so both sides make progress even in an empty loop. Reaching `unreachable` or falling off the end of a function faults in MIR.

[Static and thread-local pointers](../../../../bootstrap/arm64/proof/src/Addressing.antt) require the linker to supply the correct offsets. The code adds X28 for thread-local storage. For [loads and stores](../../../../bootstrap/arm64/proof/src/Accesses.antt), MIR establishes which bytes the code may access. The proof checks the address and byte encoding, including unaligned accesses, zero-sized stores and the choice of NaN bits. It keeps the saved frame and unrelated locals intact.

For [direct calls](../../../../bootstrap/arm64/proof/src/Calling.antt), the linker must also map each function item to the corresponding way 1 entry. The [argument proof](../../../../bootstrap/arm64/proof/src/Passing.antt) tracks the target in X9, the arguments, the result address in X8 and the return address in X30. The simulation pairs `BLR X9` with a MIR call. A matching callee exit lets the [caller resume](../../../../bootstrap/arm64/proof/src/Resuming.antt) with its other locals intact.

All four smoke functions pass `supports_body` with the required [links](../../../../bootstrap/arm64/proof/src/Host.antt). The example keeps an eight-argument sum live across a nested call that reuses a 128-bit input slot for its result. `main` reads a relocated pointer, writes the sum plus six to thread-local storage and copies the low byte through a mapped page.

[Runtime calls](../../../../bootstrap/arm64/proof/src/Routines.antt) cover page mapping, unmapping and remapping, thread creation, wait, wake and named system calls. Given the linked entries, the proof checks the arguments and pairs the native call with the MIR operation through `by_routine`. It resumes the caller for every answer allowed by that contract. Named calls pass up to six words. MIR keeps the complete operand list, including path lengths.

The proof assumes the runtime meets that contract. The current runtime declines thread creation and returns a null pointer for remapping. Both failures are allowed.

On a defined return, [`return_runs`](../../../../bootstrap/arm64/proof/src/Returning.antt) puts the value in X0 or the caller’s buffer, restores the saved registers and stack pointer, and resumes at the caller’s return address. Check these results with `antt check --no-cache bootstrap/arm64/proof/src` from `rattle/`.

`fetch_text_word` proves that file-backed instructions in `__TEXT` survive loading and GOT fixups. Signature preservation requires a fresh layout check and identical bytes before `__LINKEDIT`. The smoke test checks each signed image separately because signing can change the mapped header.

`IsCompiledFrom` requires a defined `main` and a valid launch. On every permitted launch of a safe source, `RunsAs` requires each runnable thread to have a non-crashing step once its stores drain. A pending buffer can flush its oldest store. The [tests](tests/src/Lib.antt) prove the exit-zero example and rule out replacing its first instruction with a store to an unmapped page.

Stores use the decoded operands and the registers before writeback. Atomic updates require read and write access to every affected byte. Exclusive stores must report a status consistent with the memory change.

The POSIX call model reconstructs arguments from registers and the variadic stack slot, then uses the [Darwin call table](../../../../logic/darwin/calls/src/Rows.antt) to read the outgoing buffers. It saves the output destinations until the reply. A successful reply can overwrite only the returned prefixes of writable buffers. An error updates the thread's four-byte `errno` cell. These writes invalidate overlapping exclusive monitors.

## Open obligations

- Stage 0 still needs proofs for indirect calls, scoped storage and other statements outside `supports_body`. The linker and runtime must establish the function hypotheses and a fair simulation with progress at every related state.
- The executable checker recognizes the linker's command order. It does not authenticate signatures or model the OS loader in full. The process model treats `__LINKEDIT` as loader metadata. The object-file model still takes its section and export records as inputs.
- The model cannot yet describe vectored I/O, `kevent`, or buffers whose sizes must be read through pointers. Those requests cannot step. Descriptor lifetimes, signal handling and child-thread startup still need a model.
