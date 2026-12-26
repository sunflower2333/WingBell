"""Collect AGP's ABI splits while keeping the existing public download names."""
from pathlib import Path
import json
import shutil
import zipfile

from version import current

app = Path(__file__).resolve().parents[1] / "app"
source = app / "androidApp/build/outputs/apk/release"
dest = app / "out"
dest.mkdir(exist_ok=True)
names = {"arm64-v8a": "arm64", "x86_64": "x86-64", None: "generic"}
metadata = json.loads((source / "output-metadata.json").read_text(encoding="utf-8"))
version, build = current()
found = set()
for item in metadata["elements"]:
    if (item["versionName"], item["versionCode"]) != (version, build):
        raise ValueError(f"Expected {version} (build {build}) in {item['outputFile']}")
    abi = next((v["value"] for v in item["filters"] if v["filterType"] == "ABI"), None)
    if abi not in names or abi in found:
        raise ValueError(f"Unexpected ABI {abi}")
    found.add(abi)
    path = source / item["outputFile"]
    with zipfile.ZipFile(path) as apk:
        actual = {p.split("/")[1] for p in apk.namelist() if p.startswith("lib/") and p.endswith(".so")}
        expected = {abi} if abi else {"arm64-v8a", "x86_64"}
        if actual and actual != expected:
            raise ValueError(f"Unexpected ABI set in {path.name}: {actual}")
    shutil.copyfile(path, dest / f"wingbell_{names[abi]}.apk")
if found != set(names):
    raise ValueError(f"Missing release outputs {set(names) - found}")
