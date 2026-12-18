using Campaign;
using Vaw.Deployment;

namespace HostedTests;

internal static class WatermarkTests
{
    public static void Run()
    {
        foreach (string? project in new string?[] { null, "Standalone" })
        {
            var checkout = new Store(Assert.Scratch("watermark-checkout"));
            var registry = new Store(Assert.Scratch("watermark-authority"));
            var files = new Store(checkout.Root, registry, project);
            var governance = project == null ? ".governance" : project + "/.governance";
            var policy = new Policy("deployment/1", "sample", project == null ? "workspace" : "project",
                1, [Fixture.Member("sample")], [new("sample", ["sample"])], [], 0, 1,
                Admission.RequiredEffects, ["sample"]);
            var prior = new Selection(1, new("sample", Wire.Hash(policy), []));
            var request = new Request("6-sample-test", 1, Wire.Hash(policy), 1, prior.Snapshot.Identity, []);
            State StateOf(string status) => new()
            {
                Policy = policy, Request = request, Prior = prior, PreviousReleases = [], Status = status
            };
            var address = $"{governance}/state/deployments/{request.Key}";
            var tag = Wire.Hash(address) + ".json";
            var marker = "Recovery/deployment/watermarks/" + tag;
            var pending = "Recovery/deployment/pending-watermarks/" + tag;
            var firstFile = address + "/events/00000001.json";
            var secondFile = address + "/events/00000002.json";
            Journal Read() => new(files, governance, request.Key);
            void Reject() => Assert.Reject<InvalidDataException>(() => Read());
            Assert.That(Read().Sequence == 0, "Empty journal.");
            var first = new Transition(1, "", DateTimeOffset.UtcNow, "created", StateOf("CREATED"));
            var firstProof = new PendingWatermark(1, "", Wire.Hash(first));
            files.Put(firstFile, first);
            Reject();
            checkout.Put(pending, firstProof);
            checkout.Put(marker, new Watermark(1, firstProof.Hash));
            Reject();
            registry.Put(pending, firstProof);
            var afterFirst = Read();
            Assert.That(afterFirst.Sequence == 1 && afterFirst.Previous == firstProof.Hash && !registry.Exists(marker),
                "Read-only recovery must not manufacture an anchor.");
            using var writer = new Writer(files);
            afterFirst.Reserve(writer, afterFirst.Latest!);
            var firstAnchor = new Watermark(1, firstProof.Hash);
            Assert.That(registry.Read<Watermark>(marker) == firstAnchor, "Writer did not commit the first proof.");
            var second = new Transition(2, firstProof.Hash, DateTimeOffset.UtcNow, "finished", StateOf("COMPLETED"));
            var secondProof = new PendingWatermark(2, firstProof.Hash, Wire.Hash(second));
            files.Put(secondFile, second);
            Reject();
            foreach (var wrong in new[] { secondProof with { Hash = Wire.Hash("wrong") },
                secondProof with { Sequence = 1 }, secondProof with { Previous = "" } })
            {
                registry.Put(pending, wrong, true);
                Reject();
            }
            registry.Put(pending, secondProof, true);
            var interrupted = Read();
            Assert.Reject<InvalidDataException>(() => afterFirst.Append(writer, StateOf("ABORTED"), "stale"));
            Assert.That(registry.Read<PendingWatermark>(pending) == secondProof,
                "A stale writer must never overwrite the only proof of an interrupted transition.");
            Assert.That(interrupted.Previous == secondProof.Hash && registry.Read<Watermark>(marker) == firstAnchor,
                "One-ahead proof did not survive a read-only inspection.");
            files.Put(secondFile, second with { Data = StateOf("ABORTED") }, true);
            Reject();
            Assert.Reject<InvalidDataException>(() => interrupted.Release(writer));
            Assert.That(registry.Read<Watermark>(marker) == firstAnchor, "A replaced tail became authoritative.");
            files.PutBytes(secondFile, [.. Wire.Bytes(second), (byte)' '], true);
            Reject();
            files.Put(secondFile, second, true);
            Read().Release(writer);
            Assert.That(registry.Read<Watermark>(marker) == new Watermark(2, secondProof.Hash),
                "Terminal lease reconciliation must commit an interrupted final event.");
            var book = Read();
            registry.Put(pending, new PendingWatermark(3, book.Previous, Wire.Hash("never written")), true);
            Assert.That(Read().Sequence == 2, "Staging a proof must not advance a journal.");
            book.Append(writer, StateOf("ROLLED_BACK"), "rollback");
            Assert.That(registry.Read<PendingWatermark>(pending) == new PendingWatermark(3, secondProof.Hash, book.Previous)
                && registry.Read<Watermark>(marker) == new Watermark(3, book.Previous)
                && Read().Latest?.Status == "ROLLED_BACK", "Committed event must match the private proof exactly.");
            Assert.Reject<InvalidDataException>(() => interrupted.Release(writer));
            Assert.That(checkout.Read<Watermark>(marker) == firstAnchor,
                "The host must not use a checkout-local watermark.");
        }
    }
}
