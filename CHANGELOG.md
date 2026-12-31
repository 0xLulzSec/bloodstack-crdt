# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## [Unreleased]

### Fixed

- Audit 2026-12-31 sentinel hardening (BLOODSTACK-CRDT-01..06,
  incl. cross-check CRDT01/CRDT02): the top two `u64` values
  (`MAX-1`/`MAX`) are now exhaustion sentinels for every
  sequence-like quantity — OR-Set/MV-Register dots and stored
  seq, RGA node/parent seq and Lamport clock, GC range `hi`,
  G/PN counter slots, frontier/ack values, LWW timestamps, and
  membership epoch/ack-round/last-now/lease expiry. One crafted
  sentinel state previously healed a victim replica's seq to
  `MAX` on merge, bricking that identity and spreading through
  `to_json`; sentinels are now rejected at `from_json`, dropped
  (never adopted) by `merge`/`apply_delta`, refused by
  `try_to_json`, and never minted by a local write (`MAX-2` is
  the last admissible value, recovery is replica/view rotation).
  `Frontier.observe` refuses sentinel seqs and invalid/unbounded
  replica ids, and `gc`/`gc_acknowledged`/`ack`/`delta_since`
  require a canonical frontier, so the in-memory paths enforce
  what the JSON paths already did; `Frontier.minimum` counts
  duplicate entries inside one frontier once. Signed counters
  bind the payload replica to the envelope sender even with
  `expected_sender == ""`, envelope context must be non-empty
  (the replay boundary), and sentinel ack epoch/round cannot be
  signed. Existing tests that pinned sentinel acceptance were
  reversed with justification in place (97 tests).

- External audit (2026-12-31) regression pins: crafted bare
  `seq: u64::MAX` RgaText state and `1..=MAX` GC ranges are
  rejected on decode (no viral write-brick; a genuine MAX-seq
  node exhausts only until replica rotation), and
  `gc_acknowledged` keeps a deleted parent anchoring a live or
  concurrently inserted child, so order is preserved (90 tests).

### Added

- Optional signed-state envelopes (audit r5/r6), the opt-in
  authenticated transport for the otherwise unauthenticated
  merge/ack paths. Shared-key HMAC-SHA256 (`sign_envelope` /
  `verify_envelope` / `signed_envelope_sender`,
  `min_signing_key_len()`, per-type `to_signed_json` /
  `from_signed_json`, `sign_ack_envelope` /
  `Membership.ack_signed`) binds kind, sender, and a
  caller-chosen context (document/session, or epoch+round for
  acks) under a domain-separated, length-prefixed MAC compared
  in constant time; decoded replica/LWW writer must match the
  envelope sender. Honest limit: HMAC is group authentication,
  any key holder can sign as any sender. Per-replica Ed25519
  forms (`sign_envelope_ed25519` / `verify_envelope_ed25519` /
  `ed25519_envelope_sender` / `ed25519_public_key_hex`, per-type
  `to_signed_json_ed25519` / `from_signed_json_ed25519`,
  `sign_ack_envelope_ed25519` /
  `Membership.ack_signed_ed25519`) close that limit when
  verifiers pin each replica's public key in a trusted registry
  (no registry/enrolment/rotation/revocation in this package,
  and envelopes carry no public key): no accept-any-sender form,
  `alg` pinned under a separate signing domain so HMAC and
  Ed25519 envelopes cannot splice into each other's path, and
  small-order/non-canonical keys and signature points and
  `S >= L` refused. Pinned by negative tests (tamper, wrong
  key/sender/context, kind and cross-protocol splice, writer
  spoof, ack impersonation and cross-round replay, alg
  confusion, non-canonical signature).
- `LWWRegister.apply_delta_bounded`, so the delta path cannot
  bypass the drift bound `merge_bounded` / `from_json_bounded`
  enforce on untrusted peers.

### Fixed

- Audit r5 residual hardening: crafted `gc_ranges` with
  `hi == u64::MAX` (which would prune every present and future
  dot of a replica) are rejected by OR-Set/MV-Register/RGA
  `from_json`, and ack frontiers claiming `u64::MAX` are
  rejected signed or unsigned; below-MAX crafted ranges remain
  well-formed unsigned state, which is exactly what the signed
  envelopes above authenticate against.
- Differential audit r4 (rejected-call clock freeze, Lamport
  exhaustion, serialization amplification, replay cost): the
  r3 no-latch rule for rejected calls now also covers
  unknown-replica `can_write` / `is_active` / `fence` checks, a
  stale fence token in `validate_fence`, and a `prune_expired`
  that removes nobody (or cannot bump an exhausted epoch) -- a
  far-future `now` on any of them froze the view and expired
  every live lease. A membership view latched at `u64::MAX` is
  rejected by `from_json` / `adopt` instead of bricking the
  adopting view. RGA `from_json` rejects a `seq` of `u64::MAX`
  (crafted Lamport exhaustion poisoned every merging replica's
  inserts, with no recovery even after rotating replica id);
  `try_to_json` refuses to emit it, merge ignores a bare MAX
  peer clock, and `with_replica` to a fresh incarnation recovers
  from a genuine MAX-seq node -- **breaking** only for crafted
  or exhausted RGA state and bricked membership views.
  `try_to_json` on every type estimates the encoded size and
  refuses before duplicating/pruning/encoding oversized merged
  state, instead of allocating the oversized JSON to reject it.
  Replay/DoS fast paths: dominated (replayed or empty) merges,
  absent or already-tombstoned OR-Set removes, and
  empty/no-candidate frontier GC skip cloning the whole state;
  `Frontier.observe`, counter bumps, and membership lookup/join
  are binary-search updates instead of copy-and-sort or linear
  scans per operation; `equals` / `entry_count` /
  `gc_range_count` are linear over the canonical state instead
  of re-sorting it. Pinned by negative tests.


- `Frontier.try_to_json` / `Membership.try_to_json`, completing the
  checked-serialization form on every type.
- Delta sync for every type: `delta_since(frontier)` (adds/nodes/slots
  above the peer's ack frontier, plus all live tombstones and GC
  ranges, since a remove mints no dot a frontier could prove seen),
  `delta_since_state(peer)` (exact set difference, no ack assertion),
  and idempotent `apply_delta`. Applying a delta reaches the same
  canonical state as a full merge; an over-claiming frontier
  under-delivers by design and is pinned by a negative test.
- `Membership` lease/ack-frontier protocol: join/renew/leave with
  caller-supplied time, ack rounds (only current-round acks count,
  fresh ack replaces stale), `stable_frontier` as the GC/delta gate,
  epoch fencing for stale writers, `prune_expired`, `adopt` of
  strictly newer epochs, and validated JSON. Expired/unknown/stale
  acks are rejected; no live members or no round means an empty
  frontier (fail closed).
- `ORSet.add_many` / `try_add_many` atomic bulk import, `add_count` /
  `entry_count` state-size accessors, `Frontier.covers`, and
  `bench.blood` benchmarks (merge, delta cut, delta apply, RGA text,
  membership stable frontier at 10k/100k entries).

### Changed

- Merge, remove, insert, and prune paths are linear over the canonical
  sorted state instead of copy-and-sort per operation; single adds
  append in place when the writer's dot sorts last. `Frontier.minimum`
  is a single map pass. Scale tests cover OR-Set and RGA delta sync
  and merge at 10k and 100k entries and a 1000-member stable frontier.

- `Frontier` causal-stability type with `minimum` over member acks, and
  frontier-gated tombstone GC (`gc` / `gc_acknowledged`) for OR-Set,
  MV-Register, and RGA (deleted leaves), compacting into retained
  `gc_ranges` so stale pre-GC state cannot resurrect deleted data.
  `gc_ranges` is omitted when empty; pre-GC v1 JSON still decodes.
- MV-Register retaining concurrent writes (observed-remove semantics).
- LWW drift bounds: `set_bounded`, `merge_bounded`,
  `from_json_bounded`; `u64::MAX` timestamps always rejected.
- `try_new` / `try_with_replica` / `try_to_json` / `try_add` /
  `try_set` / `try_insert` / `try_increment` / `try_decrement`
  checked forms, `canonical_json()` on every type, and ingress size
  limits (`max_json_len`, `max_entries`, `max_value_len`,
  `max_replica_len`, `is_valid_replica_id`).

### Fixed

- Differential audit r3 (rejected-call clock freeze, serialization
  round-trip): a rejected `Membership.join` / `renew` (unknown or
  expired member, full view, exhausted epoch) latched the
  caller-supplied `now` before deciding the rejection, so one
  far-future rejected call froze the view clock and expired every
  live lease; all rejections are now decided before latching, and
  the same holds for a malformed ack. `try_to_json` on every type
  only checked the replica id, so state that merging grew past
  the ingress caps (entry counts, encoded bytes) emitted JSON
  `from_json` rejects; it now refuses such state. A membership
  ack frontier past `max_entries()` — including same-round acks
  merging past it — is rejected instead of stored, since it made
  the whole view's JSON undecodable. Pinned by negative tests,
  plus tombstone-gap frontier, GC-range adjacency coalescing,
  LWW same-writer tie, fence replay after prune/rejoin, and
  200k-deep JSON nesting (decoder Err, shallow unknown fields
  still kept).
- Differential audit r2 (delta/membership): PN-Counter `delta_since`
  ships the negative half in full — one frontier entry encodes only
  the positive slot ack, and gating decrements on it dropped unseen
  negative slots. `GCounter.frontier()` / `PNCounter.frontier()` /
  `LWWRegister.frontier()` build honest acks. OR-Set/MV-Register
  `frontier()` is contiguous (stops at the first missing dot) instead
  of observed-max, so a partial state cannot ack dots it never saw;
  RGA `frontier()` is empty while a parent is missing (orphan), and
  both are linear instead of observe-per-entry re-sorting.
  `delta_since_state` ships same-dot entries that win the value
  tie-break (OR-Set/MV-Register previously omitted them and never
  converged) and omits entries/tombstones/ranges/nodes the peer
  already GC-compacted into covering ranges. RGA GC is a one-pass
  fixed point (deleted chains and parent cycles collapse; was
  O(n^2) leaf rescans and cycle tombstones leaked). Membership
  latches a persisted `last_now` high-water mark so clock regression
  cannot resurrect expired members — **breaking**: every `now`-taking
  Membership method now takes the view mutably, and `equals` includes
  `last_now` (JSON stays compatible both ways). `adopt` rejects an
  exhausted u64::MAX epoch and structurally invalid views. GC-range
  and slot lookups are binary searches over the canonical state.

- OR-Set/MV-Register fork, merge, and decode now derive the next
  sequence from adds + removes + GC ranges (a remove-only state no
  longer re-mints tombstoned dots); RGA sequence floor counts parent
  dots of orphans.
- Empty/invalid replica ids fail closed instead of minting dot
  `("", 1)` that `from_json` rejected; sequence/counter overflow is
  an explicit failure with state unchanged, never saturation into a
  colliding dot or partial insert; `delete_range` count overflow.
- OR-Set/RGA lookups and traversal are indexed (set/map) instead of
  quadratic rescans.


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
