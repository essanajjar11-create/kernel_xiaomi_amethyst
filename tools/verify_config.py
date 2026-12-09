#!/usr/bin/env python3
"""Post-build resolved `.config` verification gate for Sina Kernel v1.1.

Verifies that all required Sina Kernel features survived Kleaf `olddefconfig`
with expected values (built-in `=y`, explicitly disabled/not set, or exact
string values), plus SukiSU-variant checks when targeting SukiSU.
"""

import argparse
import os
import re
import sys


REQUIRED_Y: tuple[str, ...] = (
    "CONFIG_KSU",
    "CONFIG_KSU_SUSFS",
    "CONFIG_BBG",
    "CONFIG_TCP_CONG_BBR3",
    "CONFIG_DEFAULT_BBR3",
    "CONFIG_NET_SCH_FQ",
    "CONFIG_NET_SCH_DEFAULT",
    "CONFIG_DEFAULT_FQ",
    "CONFIG_RCU_LAZY",
    "CONFIG_SYSVIPC",
    "CONFIG_POSIX_MQUEUE",
    "CONFIG_IPC_NS",
    "CONFIG_PID_NS",
    "CONFIG_USER_NS",
    "CONFIG_DEVTMPFS",
    "CONFIG_MACVLAN",
    "CONFIG_OVERLAY_FS",
    "CONFIG_CRYPTO_CHACHA20_NEON",
    "CONFIG_CRYPTO_POLY1305_NEON",
    "CONFIG_CRYPTO_AES_ARM64_CE_CCM",
    "CONFIG_WQ_POWER_EFFICIENT_DEFAULT",
    "CONFIG_NTSYNC",
    "CONFIG_ARM64_4K_PAGES",
    "CONFIG_NOMOUNT",
)

REQUIRED_N: tuple[str, ...] = (
    "CONFIG_KSU_SUSFS_ENABLE_LOG",
    "CONFIG_RCU_LAZY_DEFAULT_OFF",
    "CONFIG_DEVTMPFS_MOUNT",
    "CONFIG_CFS_BANDWIDTH",
    "CONFIG_CGROUP_PIDS",
    "CONFIG_CGROUP_DEVICE",
    "CONFIG_BRIDGE_NETFILTER",
    "CONFIG_NF_TABLES",
    "CONFIG_IPV6_SUBTREES",
)

REQUIRED_STR: dict[str, str] = {
    "CONFIG_DEFAULT_TCP_CONG": '"bbr3"',
    "CONFIG_DEFAULT_NET_SCH": '"fq"',
}

_RE_SET = re.compile(r"^(CONFIG_[A-Za-z0-9_]+)=(.*)$")
_RE_NOT_SET = re.compile(r"^#\s*(CONFIG_[A-Za-z0-9_]+)\s+is not set\s*$")


def parse_config(path: str) -> dict[str, str]:
    """Parse a resolved kernel `.config` into {symbol: value_or_'n'}."""
    cfg: dict[str, str] = {}
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.strip()
            if not line:
                continue
            m = _RE_SET.match(line)
            if m:
                cfg[m.group(1)] = m.group(2)
                continue
            m = _RE_NOT_SET.match(line)
            if m:
                cfg[m.group(1)] = "n"
    if not cfg:
        raise ValueError(f"{path}: parsed 0 CONFIG_* entries")
    return cfg


def verify_config(cfg: dict[str, str], variant: str = "auto", kernel_ref: str = "") -> tuple[str, list[str], int]:
    """Check resolved config entries.

    Returns `(detected_variant, failures, total_checks)`.
    """
    if variant == "sukisu":
        is_sukisu = True
    elif variant == "ksun":
        is_sukisu = False
    else:
        is_sukisu = (
            "sukisu" in kernel_ref.lower()
            or cfg.get("CONFIG_KSU_SUSFS_INLINE_HOOK") == "y"
        )

    detected = "sukisu" if is_sukisu else "ksun"
    failures: list[str] = []
    checks = 0

    for sym in REQUIRED_Y:
        checks += 1
        actual = cfg.get(sym)
        if actual != "y":
            failures.append(f"{sym}: expected '=y', got {actual!r}")

    for sym in REQUIRED_N:
        checks += 1
        actual = cfg.get(sym)
        if actual not in (None, "n"):
            failures.append(f"{sym}: expected not set, got '={actual}'")

    for sym, want in REQUIRED_STR.items():
        checks += 1
        actual = cfg.get(sym)
        if actual != want:
            failures.append(f"{sym}: expected '={want}', got {actual!r}")

    if is_sukisu:
        checks += 1
        actual_inline = cfg.get("CONFIG_KSU_SUSFS_INLINE_HOOK")
        if actual_inline != "y":
            failures.append(f"CONFIG_KSU_SUSFS_INLINE_HOOK: expected '=y' (sukisu), got {actual_inline!r}")

        checks += 1
        actual_kpm = cfg.get("CONFIG_KPM")
        if actual_kpm not in (None, "n"):
            failures.append(f"CONFIG_KPM: expected not set (sukisu), got '={actual_kpm}'")

    return detected, failures, checks


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Verify resolved kernel .config for Sina Kernel")
    ap.add_argument("config", help="Path to resolved .config file")
    ap.add_argument(
        "--variant",
        choices=("auto", "ksun", "sukisu"),
        default="auto",
        help="Kernel variant (default: auto-detect from KERNEL_REF or CONFIG_KSU_SUSFS_INLINE_HOOK=y)",
    )
    args = ap.parse_args(argv)

    try:
        cfg = parse_config(args.config)
    except (OSError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    detected, failures, checks = verify_config(
        cfg,
        variant=args.variant,
        kernel_ref=os.environ.get("KERNEL_REF", ""),
    )

    if failures:
        print(
            f"verify_config: FAILED (variant={detected}, checked={checks}, failures={len(failures)})",
            file=sys.stderr,
        )
        for item in failures:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print(f"verify_config: PASSED (variant={detected}, checked={checks}, total_entries={len(cfg)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
