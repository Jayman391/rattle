# Darwin process model

A model of an arm64 Mach-O process on macOS (platform 1), iOS (2) and the iOS simulator (7), and the statements that a compiler for it would prove. It is part of the trusted base and isn't tested against Darwin.

| Module | Contents |
|---|---|
| `MachO` | A 16 KiB-paged image as a record of its parsed fields, and the W^X check |
| `Dyld` | Binding of GOT and thread-local slots without interposition |
| `LibSystem` | The calling convention and results of the `libSystem.B.dylib` calls that the runtime makes |
| `Behavior`, `Traces` | What a run shows, reusing `RattleBehavior` |
| `Process` | Threads, steps and fair runs, over `RattleArm64` |
| `Executable`, `Claim`, `Library` | `IsCompiledFrom`, `MeetsClaim` and `IsCompiledLibraryFrom` |
| `Threads` | `darwin_simulation_runs_as` derives `RunsAs` from a fair simulation |

## What is proved

`IsCompiledFrom` requires a defined `main` and a valid launch. On every permitted launch of a safe source, `RunsAs` requires each runnable thread to have a non-crashing step once its stores drain. A pending buffer can flush its oldest store. The [tests](tests/src/Lib.antt) prove the exit-zero example and rule out replacing its first instruction with a store to an unmapped page.

Stores use the decoded operands and the registers before writeback. Atomic updates require read and write access to every affected byte. Exclusive stores must report a status consistent with the memory change.

## Open obligations

- A compiler must still construct the fair simulation, including progress at every related state. The stage-0 compiler has no such proof yet.
- A `MachOFile` supplies parsed fields. The signing proofs assume the loaded byte slices are preserved.
- POSIX calls and new threads still need tighter constraints on registers and memory.
