# External workspace profiles

Consumer profiles and workplace definitions belong to a separately maintained
workspace configuration, not to the VAW source distribution. Generic adapter
implementations and synthetic examples remain here. Historical extraction
reports describe earlier layouts, not installation defaults.

Pass `-ProfilesPath <configuration>/profiles` to registration, resolution,
verification and installation. Pass `-WorkplacesPath <configuration>/workplaces`
to workplace registration, resolution and installation. Profile IDs, revisions,
remote identity admission and compatibility checks remain enforced. Installed
packages still bundle pinned profiles for self-contained execution; that is a
generated installation, not a consumer profile shipped in VAW's source.

Bindings, absolute machine paths and generated installations are local state.
Profile source, shared workspace rules and workplace definitions are durable
consumer-owned configuration and may be versioned independently. No automatic
remote creation or publication is implied.

Use `tests/fixtures/synthetic-profile/profiles` as an executable example. An
absent external profile must fail resolution; never silently substitute an
example or a profile with a different revision.

The [planning contract](../contracts/documentation/planning-and-closure.md)
defines the generic documentation hierarchy. `scripts/checkdocs.ps1` is the
shared structural checker. Consumers may vendor an exact copy for standalone
CI, record its SHA-256 and update it explicitly. They supply their own config;
the checker never creates work, closes gates or judges evidence sufficiency.

Implementation baseline: `dca6382fd5db53a2e29ed8df6af2dee34b1b15c3`. Consumer configuration
is transferred independently and remains outside this platform repository.
