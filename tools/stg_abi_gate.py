#!/usr/bin/env python3
"""Companion full-GKI .stg ABI gate + Kleaf KMI violation marker check.

Parses all defined `elf_symbol` entries (name + crc) from a GKI `.stg` file
(e.g. `common/android/abi_gki_aarch64.stg`) and compares their CRCs numerically
(`0x%08x`) against `Module.symvers`. Writes any missing symbols or CRC
mismatches to `<mismatch_out>` and exits non-zero on failure.

Optionally verifies that Kleaf's KMI symbol list violation marker exists
(`--kmi-marker <path>`).
"""

import argparse
import os
import re
import sys


_RE_NAME = re.compile(r'^\s*name:\s*"([^"]+)"\s*$')
_RE_CRC = re.compile(r'^\s*crc:\s*(0x[0-9a-fA-F]+|[0-9]+)\s*$')
_RE_IS_DEFINED = re.compile(r'^\s*is_defined:\s*(\w+)\s*$')


def parse_stg_symbols(path: str) -> dict[str, int]:
    """Return {symbol_name: crc_int} for all defined elf_symbol blocks."""
    symbols: dict[str, int] = {}
    in_block = False
    name = None
    crc = None
    is_defined = True

    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not in_block:
                if line == "elf_symbol {":
                    in_block = True
                    name = None
                    crc = None
                    is_defined = True
                continue

            if line == "}":
                in_block = False
                if is_defined and name is not None and crc is not None:
                    symbols[name] = crc
                continue

            m = _RE_NAME.match(raw)
            if m:
                name = m.group(1)
                continue
            m = _RE_CRC.match(raw)
            if m:
                val = int(m.group(1), 0)
                if not (0 <= val <= 0xFFFFFFFF):
                    raise ValueError(f"{path}:{lineno}: CRC out of 32-bit range: {m.group(1)}")
                crc = val
                continue
            m = _RE_IS_DEFINED.match(raw)
            if m:
                is_defined = m.group(1).lower() == "true"

    if in_block:
        raise ValueError(f"{path}: unterminated elf_symbol block")
    if not symbols:
        raise ValueError(f"{path}: parsed 0 elf_symbol entries")
    return symbols


def parse_symvers(path: str) -> dict[str, int]:
    """Return {symbol_name: crc_int} from kernel Module.symvers."""
    symvers: dict[str, int] = {}
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) < 2:
                raise ValueError(f"{path}:{lineno}: malformed Module.symvers line: {line!r}")
            crc = int(parts[0], 0)
            if not (0 <= crc <= 0xFFFFFFFF):
                raise ValueError(f"{path}:{lineno}: CRC out of 32-bit range: {parts[0]}")
            symvers[parts[1]] = crc
    if not symvers:
        raise ValueError(f"{path}: parsed 0 symbols from Module.symvers")
    return symvers


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Full-GKI .stg ABI gate against Module.symvers")
    ap.add_argument("stg", help="Path to android/abi_gki_aarch64.stg")
    ap.add_argument("symvers", help="Path to kernel Module.symvers")
    ap.add_argument("mismatch_out", help="Path to write mismatch report (e.g. stg_mismatch.txt)")
    ap.add_argument(
        "--kmi-marker",
        default="",
        help="Optional path to Kleaf kernel_aarch64_kmi_symbol_list_violations_checked marker",
    )
    args = ap.parse_args(argv)

    try:
        stg_syms = parse_stg_symbols(args.stg)
        actual_syms = parse_symvers(args.symvers)
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    mismatches: list[str] = []
    ok = 0
    crc_bad = 0
    missing = 0

    for sym in sorted(stg_syms):
        want = stg_syms[sym]
        if sym not in actual_syms:
            missing += 1
            mismatches.append(f"MISSING\t{sym}\twant 0x{want:08x}\thave MISSING")
        elif actual_syms[sym] != want:
            crc_bad += 1
            mismatches.append(f"CRC_BAD\t{sym}\twant 0x{want:08x}\thave 0x{actual_syms[sym]:08x}")
        else:
            ok += 1

    marker_failed = False
    if args.kmi_marker:
        if os.path.isfile(args.kmi_marker):
            print(f"stg_abi_gate: kmi_violations_marker=OK ({args.kmi_marker})")
        else:
            marker_failed = True
            msg = f"KMI_MARKER\tMISSING\t{args.kmi_marker}"
            mismatches.append(msg)
            print(f"ERROR: Kleaf KMI violation marker missing: {args.kmi_marker}", file=sys.stderr)

    out_dir = os.path.dirname(os.path.abspath(args.mismatch_out))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.mismatch_out, "w", encoding="utf-8", newline="\n") as out:
        for line in mismatches:
            out.write(line + "\n")

    print(
        f"stg_abi_gate: checked={len(stg_syms)} ok={ok} crc_bad={crc_bad} "
        f"missing={missing} mismatch_lines={len(mismatches)}"
    )

    if mismatches:
        for line in mismatches[:30]:
            print(line)
        if len(mismatches) > 30:
            print(f"... ({len(mismatches) - 30} more lines in {args.mismatch_out})")
        return 1

    return 1 if marker_failed else 0


if __name__ == "__main__":
    sys.exit(main())
