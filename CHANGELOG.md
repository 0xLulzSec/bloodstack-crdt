# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## [Unreleased]

- Library shape for registry listing (bloodbank): removed `entry` from the
  library manifest, declared `caps: []` (smallest true set; see manifest),
  moved the example program to the `examples/` workspace member, and pinned
  the toolchain in `workspace.blood`.

## [0.1.0] - 2026-12-31

### Added

- G-Counter and PN-Counter with per-replica slots and saturating sums.
- LWW-Register with (timestamp, writer, value) tie-breaking.
- OR-Set with observed-remove, add-wins semantics over string values.
- RGA text sequence with Lamport-clocked character nodes and tombstone deletes.
- Canonical JSON encode/decode for every type, with version and kind checks.
- Merge commutativity, idempotence, and associativity tests for every type.

Tested with Blood toolchain 0.0.28.
