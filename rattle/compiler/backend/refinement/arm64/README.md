# User-space AArch64 model

A model of user-space ARMv8-A (A64) for `apple_arm64`. The model is part of the trusted base. Hardware comparisons cover a small subset of the instruction set.

| Module | Contents |
|---|---|
| `Words` | Fixed-width arithmetic, shifts, bitfields, bitmask immediates, widening multiplies, divides, condition flags, and little-endian byte packing |
| `Simd` | `V0..V31`, scalar `f32`/`f64` through `RattleIeee`, and NEON integer, bitwise, shift, compare, permute and float operations |
| `Syntax`, `Decode` | The instruction AST and 32-bit encoding and decoding. `svc` doesn't decode, so code can't make raw system calls |
| `Step`, `Processor` | One thread's step, an instance of `RattleFunction.Processor` |
| `Memory` | Stores buffered per thread, exclusive monitors, acquire and release, LSE atomics and `dmb ish` |

## What is proved

`decode` inverts `encode` on the instructions that `encode` produces. The tests also check 46 encodings against the words that clang assembles, and a few bitfield results measured on an M-series CPU.

A thread [sees its own stores](src/Memory.antt) in order, including partial overlaps. Flushing any permitted store preserves that thread’s view. An atomic update can pass buffered writes only if they are disjoint and the update does not require release ordering. The [Darwin instruction proof](../darwin/src/Instructions.antt) connects these rules to the processor step.

`Coupled` relates the memory model to `RattleMachine.World`. Spurious exclusive-store failure preserves it. The proof does not yet cover all transitions or all hardware behaviors. For example, the model never reorders loads.

## What is assumed

Little-endian EL0, round-to-nearest-even with no trapping floating-point exceptions, and a read-only thread pointer in `TPIDRRO_EL0`. An instruction the model can't decode or execute has no step.
