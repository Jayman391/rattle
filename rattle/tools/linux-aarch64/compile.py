#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Cross-compile one experimental, unverified scalar Rattle function."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent


def lower(source, work):
    # Feed bytes as data. Neither source text nor a user-supplied path becomes
    # AnTT syntax. The reference front end supplies the exported name.
    project = {
        "name": "Input",
        "mounts": {
            "Aarch64": str(HERE),
            "RattleReference": str(HERE.parents[1] / "reference"),
        },
        "native-extensions": ["nat", "char", "string"],
    }
    (work / "antt-project.json").write_text(json.dumps(project), encoding="utf-8")
    (work / "src").mkdir()
    (work / "src/Lib.antt").write_text(
        "from Aarch64 use compile\n"
        "from RattleReference.Prelude use Outcome, Text, List, ℕ, [], ◌∷◌, accepted, refused\n"
        "abbrev pub value : Outcome (Text × List ℕ)\n"
        "value = compile [ " + ", ".join(map(str, source)) + " ]\n",
        encoding="utf-8",
    )
    result = subprocess.run(
        [os.environ.get("ANTT", "antt"), "nf", "--whole", "--step-limit",
         "1000000000", str(work / "src/Lib.antt"), "value"],
        capture_output=True, encoding="utf-8",
    )
    if result.returncode:
        raise SystemExit(result.stderr + result.stdout)
    # Accept exactly the two nonempty lists produced by a successful run.
    numbers = r"((?:[0-9]+ ∷ )+)\[\]"
    match = re.fullmatch(r"accepted \(" + numbers + ", " + numbers + r"\)", result.stdout.strip())
    if not match:
        raise SystemExit("AArch64 lowering failed: " + result.stdout.strip())
    name, words = ([int(n) for n in re.findall(r"[0-9]+", field)] for field in match.groups())
    symbol = "".join(map(chr, name))
    if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", symbol):
        raise SystemExit("expected an ASCII C identifier")
    if any(word >= 1 << 32 for word in words):
        raise SystemExit("invalid A64 instruction word")
    return symbol, words


def assemble(symbol, words, output):
    # GNU as supplies ELF metadata only. The instruction words come from AnTT.
    assembly = [
        ".text", ".p2align 2", f".global {symbol}", f".type {symbol}, %function",
        f"{symbol}:", *(f".inst 0x{word:08x}" for word in words),
        f".size {symbol}, .-{symbol}", '.section .note.GNU-stack,"",%progbits',
    ]
    assembler = os.environ.get("CROSS_COMPILE", "aarch64-linux-gnu-") + "as"
    subprocess.run([assembler, "-EL", "-o", output, "-"],
                   input="\n".join(assembly) + "\n", text=True, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("-o", dest="output", required=True, type=Path)
    args = parser.parse_args()
    if args.source.resolve() == args.output.resolve():
        parser.error("source and output must be different files")
    with tempfile.TemporaryDirectory() as tmp:
        symbol, words = lower(args.source.read_bytes(), Path(tmp))
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        obj = Path(tmp) / "function.o"
        assemble(symbol, words, obj)
        obj.replace(args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
