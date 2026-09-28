# Skill discovery and composition contract

Contract ID: `void.skill-discovery/1`

Global capabilities are identified by stable IDs and exact versions. A project
profile selects capabilities; an agent manifest maps those capabilities to the
native skills that the agent must read.

Discovery never infers support from filenames. A selected capability must exist
at the requested version, and every capability that requires an agent skill
must be covered by exactly one installed native skill. One native skill may
cover several related capabilities.

Profiles may add project-specific native skills. Those skills can specialize a
workflow, but cannot redefine platform contracts, state semantics, or output
record fields.
