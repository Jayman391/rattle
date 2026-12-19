# Darwin arm64 process refinement model

This library defines the formal 64-bit arm64 Mach-O loader, `dyld` non-interposed binding,
`libSystem.B.dylib` AAPCS64 contracts (including Darwin's special TLV calling convention and
thread-local `*__error()` errno model), multi-threaded Darwin process semantics coupled to
`RattleArm64.Memory`, and the top-level refinement statements for `apple_arm64` targeting macOS
(`1`), iOS device (`2`), and iOS Simulator (`7`).

## Modules

- `MachO`: 16 KiB-paged 64-bit arm64 Mach-O image model (`MH_EXECUTE` / `MH_OBJECT`), W^X checks,
  exports, and `LC_CODE_SIGNATURE` preservation lemmas.
- `Dyld`: Non-interposed `dyld` GOT and TLV binding into `TrampolineTable` and `LoadedMachO`.
- `LibSystem`: AAPCS64 contracts for `libSystem.B.dylib` calls (`read`, `write`, `open`, `close`,
  `mmap`, `munmap`, `mprotect`, `pthread_create`, `pthread_detach`, `pthread_self`, `pthread_exit`,
  `sched_yield`, `__ulock_wait`, `__ulock_wake`, `clock_gettime`, `_exit`, `abort`, `__error`, TLV).
- `Behavior`: 16 KiB `DarwinRuntimeConfig`, `darwin_bytes_for`, `DarwinSource`, `Explains`,
  `Allows`, `MayReach`, and `IsSafe` (reusing page-independent definitions from `RattleBehavior`).
- `Traces`: Trace projection and pre-exit event ordering helpers (`only_grows`, `count_grows`,
  `logs_request`, `HeldBeforeExit`, `before_exit`).
- `Process`: Multi-threaded `DarwinTask`, `DarwinLaunch`, `DarwinProcess`, `MemStep` (coupled to
  `RattleArm64.Memory`), `DarwinStep`, `DarwinFairRun`, `darwin_process_preserves_wx`, and
  `run_unkilled_when_alive`.
- `Executable`: `MayShow`, `RunsAs`, `IsExecutableOf`, `IsCompiledFrom`, and `codesign` transport
  (`LoadedSlicesPreserved`, `codesign_preserves_executable`, `codesign_preserves_compiled`).
- `Threads`: `DarwinBuild`, `DarwinStubs`, `IsDarwinLinked`, `HasFairSimulation`, and
  `darwin_threads_are_correct` (`HasFairSimulation → RunsAs`). The general
  `IsDarwinLinked → HasFairSimulation` lowering proof will be discharged by the arm64 backends in
  Milestones 2 and 4.
- `Claim`: `ShowsOnly`, `KeepsClaim`, `RunsWell`, `MeetsClaim`, `executable_meets_claim`, and
  `codesign_preserves_claim`.
- `Library`: `is_declared_export`, `IsCompiledLibraryFrom`, `library_implements_exports`, and
  `codesign_preserves_library` for verified `MH_OBJECT` / linked `extern "C"` Mach-O outputs.
