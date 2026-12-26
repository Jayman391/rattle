# The combined branch

`integration/os-ports-and-compiler-perf` is `anthropics/rattle` at `3237c1496` with 27 of its open pull requests merged. Each has a merge commit of its own, so `git log --first-parent` lists them and `git revert -m 1` takes one out. Their authors' commits are unchanged.

## What is in it

| PR | Author | What it adds |
|---|---|---|
| [3](https://github.com/anthropics/rattle/pull/3) | eugenebokhan | arm64 executables for macOS and iOS, from the AnTT bootstrap (stage 0) |
| [1704](https://github.com/anthropics/rattle/pull/1704) | msrusu87 | `rattle --target x86_64-windows` and `--target aarch64-linux`, which is also for Android |
| [1659](https://github.com/anthropics/rattle/pull/1659) | drussilla | AnTT on Windows, a checkout that works there, a small Windows ARM64 compiler, and a model of ARM64 |
| [228](https://github.com/anthropics/rattle/pull/228) | Martin-0909 | An object emitter for scalar functions on ARM64 Linux |
| [83](https://github.com/anthropics/rattle/pull/83), [317](https://github.com/anthropics/rattle/pull/317), [134](https://github.com/anthropics/rattle/pull/134), [1429](https://github.com/anthropics/rattle/pull/1429) | kimjooyoon, jiayaoqijia, Kilbex, ibrahimafridi7 | AnTT's cache, memory limit, tests and scripts on macOS |
| [220](https://github.com/anthropics/rattle/pull/220), [1547](https://github.com/anthropics/rattle/pull/1547), [1628](https://github.com/anthropics/rattle/pull/1628) | woahwhattheheck | O3: spill slots, large switches, runs of loads, and the assembler's memory |
| [1548](https://github.com/anthropics/rattle/pull/1548), [1629](https://github.com/anthropics/rattle/pull/1629), [1635](https://github.com/anthropics/rattle/pull/1635) | woahwhattheheck | Layout of large enums, and faster interface files |
| [249](https://github.com/anthropics/rattle/pull/249), [392](https://github.com/anthropics/rattle/pull/392) | woahwhattheheck | The interpreter on large byte arrays |
| [219](https://github.com/anthropics/rattle/pull/219), [226](https://github.com/anthropics/rattle/pull/226) | woahwhattheheck | The prover on wide patterns and authored proofs |
| [259](https://github.com/anthropics/rattle/pull/259), [1165](https://github.com/anthropics/rattle/pull/1165) | woahwhattheheck | The driver on large crates and large crate graphs |
| [52](https://github.com/anthropics/rattle/pull/52), [61](https://github.com/anthropics/rattle/pull/61) | vincentkoc | Incremental builds and `--watch` |
| [382](https://github.com/anthropics/rattle/pull/382), [1605](https://github.com/anthropics/rattle/pull/1605) | woahwhattheheck, Fernand0Devel0per | Bootstrap planning, and a bootstrap that needs less memory |
| [1440](https://github.com/anthropics/rattle/pull/1440), [1616](https://github.com/anthropics/rattle/pull/1616) | Yassir-aykhlf, alok-108 | Two soundness fixes in AnTT's handling of files: it refuses a check if it can't remove an earlier check's parts, and lets no interface stand for a text that it can't look at |
| [391](https://github.com/anthropics/rattle/pull/391) | Jayman391 | Rebuilding Linux binaries from recorded runs. It includes 390. |

## What was reconciled

- 3 and 1704: 1704 lists `x86_64-windows` in the library's `#![targets(..)]`, and 3 refuses a target that it doesn't know. Git saw no conflict, but the bootstrap would have stopped at `core`. The reference front end now knows the name.
- 3 and 228: 3 gives `no_crates` a platform, so 228's emitter passes `linux`. Git saw no conflict here either.
- 3 and 1605: each round of a large crate's imports passes the platform on.
- 83 and 317: `antt-process-sys` has both the Mach-O header and the memory queries.
- 3 and 1659: the README describes both.

## What was checked

On x86-64 Linux, with 4 cores and 15 GiB of memory:

- The whole bootstrap, at `6fbb08ee6`: all 214 crates of the compiler build, and stages 4 and 5 are equal. It took about five hours with `JOBS=3 JOB_MEMORY=2 ./bootstrap.sh`. That was before 1440 and 1616, which change `antt-elab`, and the bootstrap has not been run since.
- 494 of the programs under `rattle/tests`, built by that compiler at `-O3` for x86-64 and ARM64 Linux and without `-O3` for x86-64. The 466 that need only `std` print the same and end with the same status in all three, with ARM64 under QEMU. The other 28 need crates or options that this run didn't give, so they weren't built.
- 148 AnTT libraries under `rattle/` and `arm64-model/`, among them the proofs of the bootstrap's backends. They were checked again with 1440 and 1616 in. Results in AnTT's cache were trusted.
- The tests of the AnTT crates that the merges change, but for `antt-cli` and `antt-export`: 7,250 pass. Four in `antt-elab` fail, and the same four fail at `3237c1496`. The tests of `antt-elab` and of the command line (five of its files, `cli_interface` among them) ran with 1440 and 1616 in. The other crates' ran before.
- The tests of the ARM64 Linux emitter, under QEMU.

Not checked:

- **The compiler's own proofs**, `//compiler:proved` and `//compiler:verdicts`. The O3 and layout changes in 220, 1547, 1548 and 1628 need them, so the claim that the O3 backend is verified is open on this branch until they pass.
- The proofs of the library and the examples, and the recordings of 391.
- Any program on Windows, macOS, iOS or Android. A Windows executable was built, but not run.
- The authors' performance figures.

## What no theorem covers

The proved path is still x86-64 Linux only. Treat all of these as unproved, whatever their own documents prove about parts of them:

- What `rattle` writes for `x86_64-windows` and `aarch64-linux`. The command itself has no verdict either, since it contains both.
- Whole programs for macOS and iOS. [Their proof status](rattle/compiler/backend/refinement/darwin/README.md#open-obligations) lists what is open. The ports also have no full standard library.
- The Windows ARM64 compiler, outside [the parts that it lists](rattle/windows-arm64/README.md), and the ARM64 Linux emitter.

These merges change files that proofs rest on, so read them before you rely on a proof: `antt/kernels/judge/src/raw.rs` (memory mapping on Windows), `rattle/third_party/minirust/logic/semantics/language/src/Target.antt` (a target for Apple), `rattle/logic/guarantees/src/Proofs/Threads.antt`, `rattle/reference/` and `rattle/compiler/syntax/expand/src/conditions.rt` (the front ends), and `x86-model/x86-run` (the runner, from 391).

## What was left out

- [105](https://github.com/anthropics/rattle/pull/105) speeds up AnTT's kernel, not the compiler, by adding a shortcut to its conversion check. That is in the trusted base, so it needs a review of its own.
- [49](https://github.com/anthropics/rattle/pull/49) and [57](https://github.com/anthropics/rattle/pull/57) fix the Windows checkout, as 1659 does.
- [116](https://github.com/anthropics/rattle/pull/116) (Nix) and [341](https://github.com/anthropics/rattle/pull/341) (a container) package the Linux build, and [98](https://github.com/anthropics/rattle/pull/98), [127](https://github.com/anthropics/rattle/pull/127) and [242](https://github.com/anthropics/rattle/pull/242) speed up AnTT and its editor support.
- [1571](https://github.com/anthropics/rattle/pull/1571) claims support for Windows but only shuffles the contents of files.
