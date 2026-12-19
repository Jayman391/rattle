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
| `Threads` | `darwin_threads_are_correct` |

## What these statements are worth today

They are weaker than their Linux counterparts, and no compiler proves them yet.

- `RunsAs` has no `is_defined`, and an instruction with no step makes the process stop silently. So a file that hangs at once meets `IsCompiledFrom` for any program.
- A store's address and value, and the memory after a POSIX call or at a thread's start, aren't tied to the registers. LSE atomics can't step.
- A `MachOFile` is a record, not parsed from bytes, so the code-signing lemmas only show that fields no one reads don't matter.
- `darwin_threads_are_correct` takes the simulation that it concludes from as a premise.
