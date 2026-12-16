"""Reconstruct a private maintenance fixture using only pinned content objects."""
import hashlib
import json
import re
import os
from pathlib import Path


def stage(objects, selector_sha256, fixture):
    """Create a fresh inactive fixture. Never consult the installation named in a receipt."""
    if not fixture.is_absolute() or ".." in fixture.parts or fixture.exists():
        raise ValueError("A new private fixture directory is required")
    for path in (objects, *objects.parents, *fixture.parents):
        if path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction()):
            raise ValueError("Linked fixture or object store")

    def read(digest):
        if not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("Invalid content digest")
        file = objects / digest[:2] / digest
        if file.is_symlink() or file.parent.is_symlink() or os.path.isjunction(file.parent):
            raise ValueError("Linked object")
        data = file.read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError("Content object changed")
        return data

    source = json.loads(read(selector_sha256))
    profile = "vaw-maintenance"
    if source["schemaVersion"] != 1 or source["profileId"] != profile:
        raise ValueError("Unexpected source identity")
    inventory = json.loads(read(source["inventorySha256"]))
    generation = Path(source["inventoryPath"]).parent
    edition = generation.name
    roles = ("codex", "claude")
    roots = {role: generation / "packages" / profile / role for role in roles}
    if (not generation.is_absolute() or not re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9._-]*[a-zA-Z0-9]", edition)
            or generation.parent != Path(source["repositoryRoot"]) / ".local/deployments"
            or Path(source["bindingsPath"]) != generation / "registry/maintenance/bindings.json"
            or Path(source["inventoryPath"]) != generation / "maintenance-package-inventory.json"
            or source["packages"] != {role: str(path) for role, path in roots.items()}
            or sorted(inventory["roots"]) != sorted(source["packages"].values())):
        raise ValueError("Unexpected source layout")
    for role, folder in roots.items():
        manifest = json.loads(read(inventory["files"][str(folder / "void-package.json")]))
        if (manifest["agentId"] != role or manifest["profileId"] != profile
                or manifest["profileRevision"] != source["profileRevision"]
                or any(c["id"] == "worktree-closure" for c in manifest["capabilities"])):
            raise ValueError("Ineligible maintenance package")

    files = {}
    for key, digest in inventory["files"].items():
        label = Path(key)
        relative = label.relative_to(generation)
        if (not any(label.is_relative_to(folder) for folder in roots.values())
                or ".." in relative.parts or ":" in str(relative) or relative in files
                or any(part.endswith((" ", ".")) or os.path.isreserved(part) for part in relative.parts)):
            raise ValueError("Invalid or repeated inventory path")
        files[relative] = digest
    files[Path("source-selection.json")] = selector_sha256
    files[Path("maintenance-package-inventory.json")] = source["inventorySha256"]
    files[Path("registry/maintenance/bindings.json")] = source["bindingsSha256"]

    fixture.mkdir()
    target = fixture / "installations/maintenance"
    for relative, digest in files.items():
        destination = target / edition / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        with destination.open("xb") as stream:
            stream.write(read(digest))
        if hashlib.sha256(destination.read_bytes()).hexdigest() != digest:
            raise ValueError("Staged bytes differ")
    receipt = dict(schemaVersion=2, repositoryRoot=str(fixture), profileId=profile,
                   profileRevision=source["profileRevision"], edition=edition,
                   sourceSelectionSha256=selector_sha256)
    with (target / "active.json").open("x", encoding="utf8") as stream:
        json.dump(receipt, stream, sort_keys=True, indent=2)
    return len(inventory["files"])
