#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TTY_FD=""
TTY_OUT_FD=""
if [[ -t 0 && -t 1 ]]; then
  exec 3<&0 4>&1
  TTY_FD=3
  TTY_OUT_FD=4
else
  exec 3</dev/null 4>/dev/null
fi
exec python3 - "$SCRIPT_DIR" "$TTY_FD" "$TTY_OUT_FD" "$@" 3<&3 4>&4 <<'PY'
from __future__ import annotations

import argparse
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path

VARIABLES = ("INSTALL_KVM", "INSTALL_PODMAN", "INSTALL_NVIDIA", "INSTALL_RKE2")
PROFILES = {
    "legacy-compliance": {
        "label": "Legacy Compliance Host (+ NVIDIA extension)",
        "description": (
            "CVD profile: KVM + Podman. NVIDIA is the requested extension; RKE2 is off."
        ),
        "values": {
            "INSTALL_KVM": "true",
            "INSTALL_PODMAN": "true",
            "INSTALL_NVIDIA": "true",
            "INSTALL_RKE2": "false",
        },
    },
    "modern-hybrid-rke2": {
        "label": "Modern Hybrid Host (local RKE2 adaptation)",
        "description": (
            "KVM + local RKE2. The CVD specifies K3s + KubeVirt; those installers are not in these YAMLs."
        ),
        "values": {
            "INSTALL_KVM": "true",
            "INSTALL_PODMAN": "false",
            "INSTALL_NVIDIA": "false",
            "INSTALL_RKE2": "true",
        },
    },
    "base-sles": {
        "label": "Base SLES 16 host",
        "description": "No KVM, Podman, NVIDIA, or RKE2 installation.",
        "values": {
            "INSTALL_KVM": "false",
            "INSTALL_PODMAN": "false",
            "INSTALL_NVIDIA": "false",
            "INSTALL_RKE2": "false",
        },
    },
}

CVD_URL = (
    "https://www.cisco.com/c/en/us/td/docs/unified_computing/ucs/"
    "UCS_CVDs/cisco_unified_edge_suse_edge_design.html"
)


def fail(message: str) -> "NoReturn":
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(2)


TERMINAL_FD: int | None = None
TERMINAL_OUT_FD: int | None = None


def has_controlling_terminal() -> bool:
    return TERMINAL_FD is not None


def terminal_input(prompt: str) -> str:
    if TERMINAL_FD is None:
        fail("interactive mode requires a controlling terminal; use CLI options with --yes")
    try:
        os.write(TERMINAL_OUT_FD, prompt.encode("utf-8"))
        response = bytearray()
        while True:
            char = os.read(TERMINAL_FD, 1)
            if not char or char in {b"\n", b"\r"}:
                break
            response.extend(char)
        return response.decode("utf-8", errors="replace")
    except OSError as exc:
        fail(f"cannot read the controlling terminal: {exc}")


def parse_bool(value: str, option: str) -> str:
    normalized = value.strip().lower()
    if normalized not in {"true", "false"}:
        fail(f"{option} must be true or false")
    return normalized


def load_config(path: Path) -> tuple[str, dict, dict[str, str]]:
    try:
        original = path.read_text(encoding="utf-8")
        document = json.loads(original)
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        fail(f"cannot read JSON-formatted YAML {path}: {exc}")
    if not isinstance(document, dict) or not isinstance(document.get("files"), list):
        fail(f"{path} does not have the expected Agama files list")

    matches: dict[str, list[str]] = {name: [] for name in VARIABLES}
    for item in document["files"]:
        if not isinstance(item, dict) or not isinstance(item.get("content"), str):
            continue
        content = item["content"]
        for name in VARIABLES:
            pattern = re.compile(rf"(?m)^{re.escape(name)}=(true|false|force)$")
            matches[name].extend(m.group(1) for m in pattern.finditer(content))

    for name in VARIABLES:
        if len(matches[name]) != 1:
            fail(f"{path}: expected exactly one {name}= assignment in embedded file content")
    return original, document, {name: matches[name][0] for name in VARIABLES}


def apply_values(document: dict, values: dict[str, str], path: Path) -> str:
    for item in document["files"]:
        if not isinstance(item, dict) or not isinstance(item.get("content"), str):
            continue
        content = item["content"]
        for name, value in values.items():
            pattern = re.compile(rf"(?m)^({re.escape(name)}=)(?:true|false|force)$")
            content, count = pattern.subn(rf"\g<1>{value}", content)
            if count > 1:
                fail(f"{path}: found duplicate {name}= assignments")
        item["content"] = content
    return json.dumps(document, indent=2, ensure_ascii=False) + "\n"


def ask_bool(label: str, default: str) -> str:
    suffix = "Y/n" if default == "true" else "y/N"
    while True:
        answer = terminal_input(f"  {label} [{suffix}]: ").strip().lower()
        if not answer:
            return default
        if answer in {"y", "yes", "true", "on", "1"}:
            return "true"
        if answer in {"n", "no", "false", "off", "0"}:
            return "false"
        print("Enter y or n.")


def show_profiles() -> None:
    print("SLES 16 host types:")
    for key, profile in PROFILES.items():
        print(f"  {key}: {profile['label']}")
        print(f"    {profile['description']}")
    print("  custom: choose KVM, Podman, NVIDIA, and RKE2 individually")
    print(f"Reference: {CVD_URL}")


def stage_write(path: Path, content: str, mode: int) -> Path:
    handle = tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", newline="", prefix=f".{path.name}.",
        suffix=".tmp", dir=path.parent, delete=False
    )
    temp_path = Path(handle.name)
    try:
        with handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temp_path, mode)
    except Exception:
        temp_path.unlink(missing_ok=True)
        raise
    return temp_path


def main() -> int:
    global TERMINAL_FD, TERMINAL_OUT_FD
    script_dir = Path(sys.argv[1]).resolve()
    terminal_fd_arg = sys.argv[2]
    terminal_out_fd_arg = sys.argv[3]
    if terminal_fd_arg:
        TERMINAL_FD = int(terminal_fd_arg)
        TERMINAL_OUT_FD = int(terminal_out_fd_arg)
    parser = argparse.ArgumentParser(
        description="Apply a SLES 16 host profile or individual service switches to all sles16-server*.yaml files."
    )
    parser.add_argument("--dir", type=Path, default=script_dir, help="directory containing sles16-server*.yaml files")
    parser.add_argument("--type", choices=tuple(PROFILES), help="apply a predefined SLES host profile")
    parser.add_argument("--individual", action="store_true", help="set the four service switches individually")
    parser.add_argument("--kvm", choices=("true", "false"))
    parser.add_argument("--podman", choices=("true", "false"))
    parser.add_argument("--nvidia", choices=("true", "false"))
    parser.add_argument("--rke2", choices=("true", "false"))
    parser.add_argument("--list-host-types", action="store_true", help="show profile descriptions and exit")
    parser.add_argument("--dry-run", action="store_true", help="show planned changes without writing files")
    parser.add_argument("--yes", action="store_true", help="apply without an interactive confirmation")
    args = parser.parse_args(sys.argv[4:])

    if args.list_host_types:
        show_profiles()
        return 0
    if args.type and args.individual:
        fail("choose either --type or --individual")
    if args.type and any((args.kvm, args.podman, args.nvidia, args.rke2)):
        fail("service switches can only be used with --individual")
    if any((args.kvm, args.podman, args.nvidia, args.rke2)) and not args.individual:
        fail("use --individual when setting individual service switches")

    config_dir = args.dir.expanduser().resolve()
    paths = sorted(p for p in config_dir.glob("sles16-server*.yaml") if p.is_file())
    if not paths:
        fail(f"no sles16-server*.yaml files found in {config_dir}")

    loaded: list[tuple[Path, str, dict, dict[str, str]]] = []
    for path in paths:
        original, document, current = load_config(path)
        loaded.append((path, original, document, current))

    profile_key = args.type
    values: dict[str, str]
    if profile_key:
        values = dict(PROFILES[profile_key]["values"])
    elif args.individual:
        supplied = {
            "INSTALL_KVM": args.kvm,
            "INSTALL_PODMAN": args.podman,
            "INSTALL_NVIDIA": args.nvidia,
            "INSTALL_RKE2": args.rke2,
        }
        if any(value is None for value in supplied.values()):
            if not has_controlling_terminal():
                fail("--individual requires --kvm, --podman, --nvidia, and --rke2; use true or false")
            print("Set each service for all matching OS configuration files:")
            common = {
                name: (loaded[0][3][name] if all(item[3][name] == loaded[0][3][name] for item in loaded) else "false")
                for name in VARIABLES
            }
            for name in VARIABLES:
                if supplied[name] is None:
                    supplied[name] = ask_bool(name.removeprefix("INSTALL_"), common[name])
        values = {name: parse_bool(str(supplied[name]), name) for name in VARIABLES}
    else:
        if not has_controlling_terminal():
            fail("choose --type or --individual, or run interactively with a terminal")
        print("Select a SLES 16 host profile:")
        print("  1) Legacy Compliance: KVM + Podman; NVIDIA extension; RKE2 off")
        print("  2) Modern Hybrid adaptation: KVM + local RKE2; CVD uses K3s/KubeVirt")
        print("  3) Base SLES: no optional services")
        print("  4) Custom: set each service individually")
        choice = terminal_input("Selection [1-4]: ").strip()
        choice_map = {"1": "legacy-compliance", "2": "modern-hybrid-rke2", "3": "base-sles"}
        if choice in choice_map:
            profile_key = choice_map[choice]
            values = dict(PROFILES[profile_key]["values"])
        elif choice == "4":
            common = {
                name: (loaded[0][3][name] if all(item[3][name] == loaded[0][3][name] for item in loaded) else "false")
                for name in VARIABLES
            }
            print("Choose true/false for each component; defaults reflect current settings when consistent:")
            values = {name: ask_bool(name.removeprefix("INSTALL_"), common[name]) for name in VARIABLES}
        else:
            fail("invalid selection")

    new_texts: list[tuple[Path, str, str, int]] = []
    for path, original, document, _current in loaded:
        updated = apply_values(document, values, path)
        try:
            json.loads(updated)
        except json.JSONDecodeError as exc:
            fail(f"internal validation failed for {path}: {exc}")
        mode = stat.S_IMODE(path.stat().st_mode)
        new_texts.append((path, original, updated, mode))

    label = PROFILES[profile_key]["label"] if profile_key else "Individual service selection"
    print(f"\nSolution: {label}")
    if profile_key:
        print(PROFILES[profile_key]["description"])
    print("Files:")
    for path, _original, _updated, _mode in new_texts:
        print(f"  {path.name}")
    print("Selected settings:")
    for name in VARIABLES:
        print(f"  {name}={values[name]}")
    if values["INSTALL_RKE2"] == "true":
        print("Note: the embedded RKE2 install path stops and disables firewalld. Review host and cluster firewall requirements.")
    if values["INSTALL_KVM"] == "true" or values["INSTALL_PODMAN"] == "true":
        print("Note: if the corresponding Cockpit and firewall switches in provisioning.env are true, Cockpit may be enabled on TCP 9090.")
    if args.dry_run:
        print("Dry run only; no files changed.")
        return 0

    if not args.yes:
        if not has_controlling_terminal():
            fail("non-interactive apply requires --yes; use --dry-run to preview")
        answer = terminal_input(f"Apply these settings to {len(new_texts)} file(s)? [y/N]: ").strip().lower()
        if answer not in {"y", "yes"}:
            print("No files changed.")
            return 0

    staged: list[tuple[Path, Path, str, int]] = []
    try:
        for path, original, updated, mode in new_texts:
            if path.read_text(encoding="utf-8") != original:
                fail(f"{path} changed while preparing the update; no staged writes were applied")
            temp_path = stage_write(path, updated, mode)
            staged.append((path, temp_path, original, mode))
        replaced: list[tuple[Path, str, int]] = []
        for path, temp_path, original, mode in staged:
            if path.read_text(encoding="utf-8") != original:
                fail(f"{path} changed during the update; stopping")
            os.replace(temp_path, path)
            replaced.append((path, original, mode))
    except Exception as exc:
        for _path, temp_path, _original, _mode in staged:
            temp_path.unlink(missing_ok=True)
        raise

    print(f"Updated {len(new_texts)} OS configuration file(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
PY
