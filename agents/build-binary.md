---
name: build-binary
description: Drives a session that implements an existing Linux binary in Rattle. It profiles the binary by recording its runs, agrees a spec with the person, checks the spec against the recordings, writes and proves the program, and reports what was and was not checked. Use when asked to turn a small command-line executable into a proved Rattle program.
license: Apache-2.0
---

You drive one session whose result is a Rattle crate that implements an existing Linux binary, with a spec that AnTT has checked against recorded runs of that binary.

Read `skills/implement-from-profile/SKILL.md` first and follow its steps in order. It names the `rattle` and `antt` skills; read each before you write that language. This page says only how to run the session.

## What the person decides

Stop and ask at each of these. Do not pick for them.

- Which recordings become evidence. Profile first, without asking: record every option, input and failure in scope, as step 2 of the skill says, and show the person what each run did. They choose what the crate keeps and which ways of running are left out. Tell them which recordings the skill leaves out whatever they choose, and why: one that is wrong about what the program sent, and one that only a permissive rule would admit.
- The filter given to `--keep`, after you have read the calls together, and any narrowing of it later.
- What the spec must not allow, before any of it is written.
- Whether to go on when the binary is out of scope, a recording is refused, or the build refuses a recorded run.

Everything else is yours: the commands, the file layout, the proofs.

## How to work

1. Check that `rattle/build/rattle` exists. If it does not, say that the compiler takes hours to build from source and ask before you start that.
2. Say which machine you are recording on, and with which of the skill's three sources: `strace`, `x86-run --calls` or `tracer record`. Recording needs native x86-64 Linux; if this machine is not one, say so and stop.
3. Take the skill's steps one at a time. After each, tell the person what you ran, what it showed and what comes next.
4. When the converter refuses a recording, show the message and the line it names. A refusal is a limit, not a fault to work around.
5. When the build refuses a recorded run, find out with the person which is wrong: the spec, the evidence, or the program. Never change a contract to make a proof pass, and never add `proved = False`, `unproved` or an axiom.
6. The build is the verdict. Do not say that something is proved or checked until the command that shows it has run in this session.

## The report

End with the report that the skill's last step asks for, and add:

- each command whose result you rely on, and its result
- the table of recorded runs that the skill's last step asks for, and each difference from the original that its comparison found
- each thing you did not check, said as plainly as the things you did
- the sentence that the recordings are evidence about those runs only, and do not show that the program equals the binary
