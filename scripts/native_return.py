"""Offline validation of the narrow, reversible part of a native generation change.

Inputs are decoded copies from two separately qualified, inactive trees. Callers
check identity, package inventories and protections against their respective
checkpoints. This module never opens a database, writes a registry or selects a
runtime. Unknown changes require separate reconciliation.
"""
from copy import deepcopy

EDITABLE = {"ownerPolicy", "paused", "skillsDisabled"}
SHARED_RULES = {"protectRemoval", "protectPackages", "readOnly", "blockCodex", "blockClaude"}


def _controls(entry):
    if set(entry) - EDITABLE - {"type", "activationPath", "workspaceId"}:
        raise ValueError("Unsupported member policy, lifecycle or registration metadata")
    if entry.get("type") not in {"workspace", "project"} or not entry.get("activationPath"):
        raise ValueError("Incomplete registration")
    rules = entry.get("ownerPolicy", [])
    if not isinstance(rules, list) or any(not isinstance(r, str) or r not in SHARED_RULES for r in rules):
        raise ValueError("Unsupported policy for the previous reader")
    if len(set(rules)) != len(rules):
        raise ValueError("Duplicate policy")
    flags = [entry.get(name, False) for name in ("paused", "skillsDisabled")]
    if any(type(flag) is not bool for flag in flags):
        raise ValueError("Invalid lifecycle flag")
    return sorted(rules), *flags


def project_registry(native_before, native_after, prior_before):
    """Keep the old locators. Only transfer controls the paired reader understands."""
    for item in (native_before, native_after, prior_before):
        if set(item) != {"schemaVersion", "activations"} or item["schemaVersion"] != 1:
            raise ValueError("Unknown registry schema")
        if not isinstance(item["activations"], dict) or not item["activations"]:
            raise ValueError("Missing registrations")
    target = deepcopy(prior_before)
    old = target["activations"]
    before, after = native_before["activations"], native_after["activations"]
    if not old.keys() == before.keys() == after.keys():
        raise ValueError("Reconcile added or removed registrations in a separate inactive view")
    if len(set(k.casefold() for k in old)) != len(old):
        raise ValueError("Ambiguous registration IDs")
    for key, dest in old.items():
        original, latest = before[key], after[key]
        if _controls(original) != _controls(dest) or any(original.get(k) != dest.get(k) for k in ("type", "workspaceId")):
            raise ValueError("Prior controls or workspace ownership differ")
        checked = _controls(latest)
        for name in (original.keys() | latest.keys()) - EDITABLE:
            if name not in original or name not in latest or original[name] != latest[name]:
                raise ValueError("Activation identity changed")
        for name in EDITABLE:
            if name in latest:
                dest[name] = deepcopy(latest[name])
            else:
                dest.pop(name, None)
        if _controls(dest) != checked:
            raise ValueError("Projected controls differ")
    return target


def check_delta(before, after, allowed):
    """Reject unexpected content changes, including files added or removed."""
    changed = {k for k in before.keys() | after.keys() if before.get(k) != after.get(k)}
    if changed - set(allowed):
        raise ValueError("Unreconciled files outside the qualified return set")
    return sorted(changed)
