"""Read durable effects after a local test interruption. No writes or child processes."""
import datetime
import json
from pathlib import Path
import runpy
import sys
import time

reader = runpy.run_path(str(Path(__file__).resolve().with_name("verify.py")))
safe, read, sha, wire = (reader[key] for key in ("safe", "read", "sha", "wire"))
lab = reader["LAB"]
session = "mixed01"
root = safe(lab / "PixieEngineWorkspace/.governance/state/rehearsal" / session)
products = ("engine", "lib", "inspector", "editor")
names = {p: "Pixie" + p.capitalize() for p in products}


def capture(path):
    cut = read(path)
    if wire(cut["label"]) != path.stem:
        raise ValueError("Unrecognized cut marker")
    folder = safe(root / "workspace/.governance/state/deployments/mixed01-1/events")
    event = max(folder.glob("*.json"))
    record = read(event)
    if reader["timestamp"](record["at"]) > reader["timestamp"](cut["at"]):
        return dict(marker=cut, observed=False, reason="Journal already advanced")
    tip = {}
    releases = {}
    for item, name in names.items():
        ref = lab / ("GitRemotes/" + name + ".git/refs/heads/base/" + session)
        tip[item] = safe(ref).read_text(encoding="ascii").strip()
        releases[item] = read(root / "registry" / item / "current.json")
    clients = {}
    for key in (*products, "sdk"):
        slot = read(root / "native/clients" / key / "output/effective.json")
        for entry in slot["artifacts"]:
            package = reader["local_path"](entry["root"]) / entry["name"]
            if sha(package) != entry["sha256"]:
                raise ValueError("Client package mismatch")
        clients[key] = dict(generation=slot["generation"], identity=slot["identity"])
    barrier = read(root / "baseline/blocked.json")
    anchor = read(root / "native/store/current.json")["payload"]
    if event != max(folder.glob("*.json")):
        raise ValueError("Journal advanced during observation")
    return dict(marker=cut, observed=True, at=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                tip=tip, releases=releases, clients=clients, barrierClosed=barrier,
                generation=anchor["generation"], snapshot=anchor["snapshotId"],
                event=event.stem, intent=record["data"]["intent"], digest=sha(event))


def main():
    seen = set()
    limit = time.monotonic() + 1800
    while time.monotonic() < limit:
        cuts = root / "interruptions"
        if cuts.is_dir():
            for item in sorted(safe(cuts).glob("*.json")):
                if item.name in seen:
                    continue
                try:
                    observation = capture(item)
                except (OSError, json.JSONDecodeError):
                    continue
                seen.add(item.name)
                print(json.dumps(observation), flush=True)
        if len(seen) >= 7:
            return
        time.sleep(0.5)
    sys.exit("Observation window closed.")


if __name__ == "__main__":
    main()
