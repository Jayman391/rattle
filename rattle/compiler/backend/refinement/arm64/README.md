# User-space AArch64 model

A model of user-space ARMv8-A (A64) for `apple_arm64`. Nothing here is tested against hardware yet, so it is part of the trusted base and may be wrong.

| Module | Contents |
|---|---|
| `Words` | Fixed-width arithmetic, shifts, bitfields, bitmask immediates, widening multiplies, divides, condition flags, and little-endian byte packing |
| `Simd` | `V0..V31`, scalar `f32`/`f64` through `RattleIeee`, and NEON integer, bitwise, shift, compare, permute and float operations |
| `Syntax`, `Decode` | The instruction AST and 32-bit encoding and decoding. `svc` doesn't decode, so code can't make raw system calls |
| `Step`, `Processor` | One thread's step, an instance of `RattleFunction.Processor` |
| `Memory` | Stores buffered per thread, exclusive monitors, acquire and release, LSE atomics and `dmb ish` |

## What is proved

That `decode` inverts `encode` on the instructions that `encode` produces. The tests also check 46 encodings against the words that clang assembles, and a few bitfield results measured on an M-series CPU. Other encodings are not checked against hardware. `Memory` defines `Coupled`, a relation to MIR's `RattleMachine.World`, but no transition is proved to keep it. The model isn't yet shown to allow every behavior that ARMv8 allows: loads are never reordered, for example.

## What is assumed

Little-endian EL0, round-to-nearest-even with no trapping floating-point exceptions, and a read-only thread pointer in `TPIDRRO_EL0`. An instruction the model can't decode or execute has no step.
