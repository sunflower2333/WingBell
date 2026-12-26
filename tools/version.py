"""Read the app release version and plan builds for the main branch."""
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
NUMBER = r"(?:0|[1-9][0-9]*)"
SEMVER = rf"{NUMBER}\.{NUMBER}\.{NUMBER}"
APP = ROOT / "app/version.yaml"
IOS = ROOT / "app/iosApp/project.yml"
SERVER = ROOT / "server/internal/update/release.go"
SCHEMA = ROOT / "api/openapi.yaml"


def current():
    match = re.search(rf"^version: ({SEMVER})\+([1-9][0-9]*)$", APP.read_text(), re.M)
    if not match:
        raise ValueError("Expected version: major.minor.patch+build in app/version.yaml")
    return match.group(1), int(match.group(2))


def numbers(version):
    return tuple(map(int, version.split(".")))


def bump(version):
    if re.fullmatch(rf"{NUMBER}\.{NUMBER}", version):
        version += ".0"
    old, build = current()
    if not re.fullmatch(SEMVER, version) or numbers(version) <= numbers(old):
        raise ValueError(f"Expected a stable version above {old}")
    build += 1
    changes = [
        (APP, rf"^version: {SEMVER}\+[0-9]+$", f"version: {version}+{build}"),
        (IOS, rf'^( +)MARKETING_VERSION: "{SEMVER}"$', rf'\g<1>MARKETING_VERSION: "{version}"'),
        (IOS, r'^( +)CURRENT_PROJECT_VERSION: "[0-9]+"$', rf'\g<1>CURRENT_PROJECT_VERSION: "{build}"'),
        (SERVER, rf'^var Version = "v{SEMVER}"$', f'var Version = "v{version}"'),
        (SCHEMA, rf"^  version: {SEMVER}$", f"  version: {version}"),
    ]
    updates = {}
    for path, pattern, replacement in changes:
        if path not in updates:
            updates[path] = path.read_text(encoding="utf-8")
        content, count = re.subn(pattern, replacement, updates[path], flags=re.M)
        if count != 1:
            raise ValueError(f"Expected one match for {pattern} in {path}")
        updates[path] = content
    for path, content in updates.items():
        path.write_text(content, encoding="utf-8", newline="\n")
    print(f"{old} -> {version} (build {build})")


def newer(version, published):
    stable = (numbers(tag[1:]) for tag in published if re.fullmatch("v" + SEMVER, tag))
    return numbers(version) > max(stable, default=(-1, -1, -1))


def changed():
    before = os.environ.get("BEFORE", "")
    if re.fullmatch("[0-9a-f]{40}", before) and int(before, 16):
        diff = subprocess.run(
            ["git", "diff", "--name-only", "-z", "--no-renames", before, "HEAD"],
            capture_output=True, cwd=ROOT,
        )
        if diff.returncode == 0:
            return diff.stdout.decode("utf-8", errors="replace").split("\0")
    return ["app/", "server/"]


def plan(published):
    version, _ = current()
    release = newer(version, published)
    paths = changed()
    both = release or any(p in ("tools/version.py", ".github/workflows/publish.yml",
                                "app/version.yaml") for p in paths)
    app = both or any(p.startswith(("app/", ".github/workflows/app.yml")) for p in paths)
    server = both or any(p.startswith(("server/", "api/", ".github/workflows/mcp.yml"))
                         for p in paths)
    print(f"tag=v{version}")
    for key, value in (("app", app), ("server", server), ("release", release)):
        print(f"{key}={str(value).lower()}")


if __name__ == "__main__":
    if sys.argv[1:] == ["--plan"]:
        plan(sys.stdin.read().splitlines())
    elif len(sys.argv) == 2:
        bump(sys.argv[1])
    elif len(sys.argv) == 1:
        print("v" + current()[0])
    else:
        sys.exit("Usage: python tools/version.py [major.minor.patch | --plan]")
