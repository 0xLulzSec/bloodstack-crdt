# Changelog

All notable changes to this package are documented in this file.
The format follows Keep a Changelog, and versions follow semantic versioning.

## [Unreleased]

### Added

- Rich-text CRDT with safe tombstone GC, eliminating the
  "basic character sequence: no rich-text attributes" limit.
  `RichText` keeps RGA character interleaving and adds per-character
  attribute marks minted from the same Lamport clock: winner per
  (character, key) is the greatest (seq, replica), unset is a
  tombstone mark, concurrent inserts inside a marked span interleave
  deterministically unmarked unless inserted with
  `try_insert_with_marks`, and `spans()` derives maximal
  equal-attribute runs. Fail-closed bounds: characters+marks capped
  at `max_entries()`, keys `[a-z0-9_-]` ≤64, values ≤1024 bytes
  without control characters, ≤32 distinct keys per character;
  crafted JSON (bad key/value, sentinel, duplicate or
  character-colliding mark dot) is rejected and invalid marks are
  dropped on merge. Frontier-gated GC compacts deleted characters
  (RGA subtree rule), losing marks, and winning unsets only together
  with every known competing mark into retained `gc_ranges`, so a
  stale pre-GC set mark cannot resurrect an attribute; orphan-target
  marks are never compacted and ack an empty frontier. Delta sync,
  HMAC/Ed25519 signed, authenticated, and sealed merge forms cover
  `RichText` under kind `rich_text`. Nine adversarial tests
  (concurrent marks/interleaving, set-vs-unset, crafted JSON, atomic
  caps, GC anti-resurrection, orphan marks, delta, signed/sealed)
  pin the behaviour (118 tests).

### Added

- Authenticated + sealed merge, eliminating the no-registry and
  no-encryption limits. `PeerAllowlist` enrols per-peer Ed25519
  signing + X25519 encryption keys fail-closed (empty admits
  nobody, unknown/revoked peers rejected before decode, one key
  per peer, rotation requires a greater epoch, revocation
  tombstones, validated persistence). `MergeSender` mints
  per-(context, sender) sequence numbers exactly once and
  remembers sealed (ephemeral, nonce) fingerprints, refusing
  reuse or eviction. Every type gains
  `to_authenticated_merge_json` / `merge_authenticated`
  (allowlist-verified Ed25519 v2) and `to_sealed_merge_json` /
  `merge_sealed` (encrypt-then-sign X25519 + HKDF-SHA256 +
  ChaCha20-Poly1305 AEAD + Ed25519 over header+ciphertext),
  merging atomically only after allowlist, signature, skew,
  AEAD, decode, and sender-binding checks, with the replay seq
  recorded last so forged/tampered/far-future envelopes burn
  nothing. All-zero or mismatched key material fails closed.
  Six adversarial tests (forged/revoked peer, tampered
  ciphertext, replay, nonce reuse, crafted registry/sender)
  pin the behaviour (109 tests). Workspace repinned to Blood
  0.0.29 / main `cb34df5` (v0.1.2, pinned CI checkout kept).

### Added

- Clock-skew ingress guard and signed-envelope v2, eliminating
  the far-future LWW legacy-merge and same-context envelope
  replay limits. `LwwIngressGuard` carries a configured
  `max_skew` and a latched clock reading; far-future writes are
  rejected at ingress (merge/delta/decode) without poisoning
  state, the exact `now + max_skew` boundary is admitted, and a
  guard that never observed a clock fails closed on legacy set
  writes. Envelope v2 (HMAC and Ed25519, generic + typed LWW +
  ack) binds `seq` and `issued_at` into the authentication;
  verify enforces the skew bound and records `seq` in a
  persisted, memory-capped `ReplayWindow` (replays and
  out-of-window sequence numbers rejected, forged/far-future
  envelopes do not burn sequence numbers, legacy v1 envelopes
  rejected on the v2 path). Six adversarial tests pin the
  boundaries (103 tests).

## [0.1.2] - 2027-01-01

### Changed

- Workspace toolchain pin moved from Blood 0.0.28 to Blood 0.0.29; package patch version bumped for the 0.0.29 retest. SHA256SUMS regenerated (workflow file excluded; it is landed separately).

## [0.1.1] - 2027-01-01

### Added

- NOTICE file with copyright and license attribution, added after the v0.1.0 tag; patch release so the tagged tree carries it.


## [0.1.0] - 2027-01-01

### Fixed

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

### Added

- G-Counter and PN-Counter with per-replica slots and saturating sums.
- LWW-Register with (timestamp, writer, value) tie-breaking.
- OR-Set with observed-remove, add-wins semantics over string values.
- RGA text sequence with Lamport-clocked character nodes and tombstone deletes.
- Canonical JSON encode/decode for every type, with version and kind checks.
- Merge commutativity, idempotence, and associativity tests for every type.

### Honest limits

- The unsigned merge/ack paths have no authentication and no
  path encrypts state: a peer that can write valid state can
  write wrong state, and merge trusts whatever state it is
  handed. Signed envelopes authenticate only as far as their
  key model goes (shared-key HMAC is group authentication; the
  Ed25519 form needs a trusted per-replica key registry this
  package does not provide). Values are strings and counters,
  RGA has no rich-text attributes or undo, and without
  frontier-gated GC a remove-heavy delta stays tombstone-sized.
  Nothing here is audited or certified.

Tested with Blood toolchain 0.0.28.
