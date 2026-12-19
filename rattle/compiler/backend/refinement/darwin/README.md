# Darwin arm64 process refinement model

This library defines the formal 64-bit arm64 Mach-O loader, `dyld` non-interposed binding,
`libSystem.B.dylib` AAPCS64 contracts (including Darwin's special TLV calling convention and
thread-local `*__error()` errno model), multi-threaded Darwin process semantics coupled to
`RattleArm64.Memory`, and the top-level refinement statements:

- `IsCompiledFrom` / `MeetsClaim` / `executable_meets_claim` for `MH_EXECUTE` binaries targeting
  macOS (`1`), iOS device (`2`), and iOS Simulator (`7`), with `codesign_preserves_compiled`.
- `IsCompiledLibraryFrom` / `LibraryMeetsClaim` / `library_meets_claim` for verified `MH_OBJECT`
  and linked/signed `extern "C"` Mach-O libraries.
