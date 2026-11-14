"""Content-bound local qualification receipts; not signatures or concurrent-writer locks."""
import argparse
import hashlib
import json
import os
from pathlib import Path


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def regular(path):
    path = Path(os.path.abspath(path))
    for part in (path, *path.parents):
        if part.is_symlink() or (hasattr(part, "is_junction") and part.is_junction()):
            raise ValueError(f"Qualification path traverses a link: {part}")
    return path


def inventory(roots):
    """Include complete directory membership and file bytes."""
    paths = {}
    selected = sorted({str(regular(p)) for p in roots})
    for name in selected:
        root = regular(name)
        if root.is_file():
            paths[str(root)] = digest(root)
        elif root.is_dir():
            for directory, dirs, files in os.walk(root, followlinks=False):
                dirs[:] = sorted(dirs)
                for child in dirs:
                    regular(Path(directory, child))
                for child in sorted(files):
                    path = regular(Path(directory, child))
                    paths[str(path)] = digest(path)
        else:
            raise ValueError(f"Missing qualification input: {root}")
    return {"roots": selected, "files": dict(sorted(paths.items()))}


def verify_inventory(snapshot):
    actual = inventory(snapshot["roots"])
    if actual != snapshot:
        before, after = snapshot["files"], actual["files"]
        changed = [p for p in sorted(before.keys() | after.keys()) if before.get(p) != after.get(p)]
        raise ValueError("Qualified content changed: " + " | ".join(changed[:12]))


def verify_receipt(receipt):
    if receipt.get("schemaVersion") != 1 or not receipt.get("checks"):
        raise ValueError("A qualification receipt needs version 1 and executed checks.")
    for label in ("inputs", "packages"):
        verify_inventory(receipt[label])
    for check in receipt["checks"]:
        if check["exitCode"] != 0 or not check["command"]:
            raise ValueError("Qualification contains a failing or unidentified command.")
        if digest(regular(check["log"])) != check["sha256"]:
            raise ValueError("Qualification log changed: " + check["log"])


def write_receipt(path, inputs, packages, checks):
    receipt = {"schemaVersion": 1, "inputs": inputs, "packages": packages, "checks": checks}
    verify_receipt(receipt)
    with Path(path).open("x", encoding="utf-8") as stream:
        json.dump(receipt, stream, indent=2)
    return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipt", required=True)
    args = parser.parse_args()
    verify_receipt(json.loads(Path(args.receipt).read_text(encoding="utf-8-sig")))
    print("PASS: qualification inputs, packages, command results and logs match.")
