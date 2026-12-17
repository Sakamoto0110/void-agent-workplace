# Independent physical verification

Use a trusted host Python interpreter with isolated imports and bytecode writes disabled. Only Git for Windows from Program Files is executed. Nothing in the lab becomes a script, module or executable input to this program. The reader never invokes the coordinator, SDK, Editor, build or consumer. Run the physical scenario and its AppContainer probes first.

```powershell
python -I -S -B tests/Deployment/Lab/Verify/verify.py StandaloneProject solo03 --repeated
python -I -S -B tests/Deployment/Lab/Verify/verify.py PixieEngineWorkspace full01 --expected COMPLETED
python -I -S -B tests/Deployment/Lab/Verify/verify.py PixieEngineWorkspace mixed01 --repeated
```

For independent observations between the seven mixed01 restarts, start `observe_cuts.py` on the host after preparation and before the first interruption. Use `python -I -S -B -u` and capture its stdout into a fresh UTF-8 JSONL file under the host-only `Evidence/containment` directory. Name the file `mixed01-cuts-<32 lowercase hex digits>.jsonl`. Pass that filename to the final mixed01 verifier with `--cuts`. It checks each observation against the next journal entry, the release and branch expected at that boundary, all five consumer slots and the admission barrier. A late observation cannot serve as evidence for the stopped interval.

The only accepted laboratory root is the current user's `VAW-Deployment-Lab`. Provision a host-protected `Evidence/checkout-reference.json` before each campaign. It contains a record keyed by repository name with the original HEAD, references, registered worktrees, index digest and all pending file identities except the rehearsal state under `.governance`. A later comparison against that inventory cannot prove preservation of edits introduced after an earlier campaign. The report labels that distinction for the historical standalone run.

Accept output only after exit code zero and a JSON document with `result` equal to `passed`. Preserve stdout and the source revision outside the child write boundary. The verifier checks local Git objects and references, release and archive bytes, native approvals and activation history, deployment events and watermark, observed consumer inputs and simulator receipts. The Pixie path also validates the original release manifest, SDK and Editor identities, managed and native incompatibilities, same-version replacements, a still-running consumer and fresh process receipts. These are independent observations of a local test provider. A real hosted service and client would need their own authenticated evidence.

Timing uses wall-clock UTC observations. Time to the first new durable event after a process interruption includes any restart delay. The interval from the intent to close the consumer barrier until its confirmed opening bounds the unavailability observed in the journal. Size is the sum of logical file lengths retained within a scenario, including its archival copies and extracted probes. Shared compiler caches, other scenarios and machine-level allocation are excluded.
