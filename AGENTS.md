# Working with this repository

Rattle is a Rust-like language whose contracts and proofs are written in AnTT, a proof assistant. Neither is Rust, Lean or Agda, so read the matching skill before you write any.

| To write | Read |
|---|---|
| Rattle code, contracts or proofs (`.rt` files, `specs/`, `proofs/`) | [skills/rattle/SKILL.md](skills/rattle/SKILL.md), then the one below |
| AnTT definitions or proofs (`.antt` files) | [skills/antt/SKILL.md](skills/antt/SKILL.md) |
| A Rattle implementation of an existing Linux binary | [skills/implement-from-profile/SKILL.md](skills/implement-from-profile/SKILL.md), then the two above |

To run a whole session that implements a binary, use the agent [agents/build-binary.md](agents/build-binary.md).

The compiler has to be [built from source](rattle/README.md#building-from-source) first, which takes hours. Check for `rattle/build/rattle` before you start that.
