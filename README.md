# bloodstack-crdt

Conflict-free replicated data types (CRDTs) for **Blood Lang**, written
in pure Blood with no dependencies: a G-Counter, a PN-Counter, an
LWW-Register, an MV-Register, an OR-Set, an RGA text sequence,
and a rich-text sequence with convergent attribute marks. Replicas edit
offline, exchange state (or deltas) as JSON, and merge in any order, any
number of times, converging on the same value without coordination. A
membership/lease layer collects the ack frontiers that delta sync and
tombstone GC rely on, and optional signed envelopes (shared-key
HMAC-SHA256 or per-replica Ed25519) authenticate state and acks in
transit.

## Install

No release tag exists yet for this package (local development version 0.1.0), so there is no pinned `blood pkg add github:…@vX.Y.Z` install to copy today. Clone the repository next to your project and vendor it as a path dependency in `package.blood`:

```blood
Dep { name: "bloodstack_crdt", source: .Path { path: "../bloodstack-crdt" }, caps: [] }
```

Path dependencies must be workspace members: put a `workspace.blood`
at the common ancestor of your project and the clone, declaring both
(a bare `../bloodstack-crdt` path dependency without it is refused by the
toolchain):

```blood
Workspace {
    members: ["app", "bloodstack-crdt"]
    toolchain: "0.0.28"
}
```

That is, `app/` (your project; replace `app` with its directory name)
sits next to `bloodstack-crdt/` under that ancestor, and the `Dep` above goes in
`app/package.blood`. If your layout differs, adjust the member names
and the `Dep` path together so both still resolve to workspace members.

## Quick start

```blood
namespace app

pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
    let phone = bloodstack_crdt.GCounter.new("phone")
    phone.increment(3)
    let laptop = bloodstack_crdt.GCounter.new("laptop")
    laptop.increment(4)

    // Ship state as JSON, decode on the other side, merge.
    let wire = laptop.to_json()
    let received = bloodstack_crdt.GCounter.from_json(wire)
    if received is .Ok(state) { phone.merge(state) }
    std.sys.Stdio.write_out("likes: ${phone.value()}\n")?   // likes: 7
}
```

Inside this package the `bloodstack_crdt.` prefix can be dropped, as
in `main.blood`, which runs the core types end to end.

## Concepts

**Replica ids.** Every writer owns a unique, stable replica id
(`"phone"`, `"laptop"`, a UUID, …), 1–128 bytes with no control
characters (`is_valid_replica_id`). Two live writers sharing one id
can mint colliding dots and lose updates, exactly as in every CRDT.
`with_replica(id)` forks a state into a fresh writer under a new id —
the usual move after decoding state that arrived from elsewhere; the
fork's sequence starts above every dot that id ever minted in the
state (adds, removes, and compacted GC ranges), so dots are never
reused. Mutations that can fail have `try_*` forms returning
`Result`; the legacy forms fail closed (no-op, `false`, or the root
dot) on an invalid replica, an oversized value, or an exhausted
sequence — identity is checked, never saturated into a collision.
`try_new` / `try_with_replica` / `try_to_json` report invalid ids
explicitly instead of producing state `from_json` would reject.
`try_to_json` (every type, plus `Frontier` and `Membership`) also
refuses state that merging grew past the ingress caps — more than
`max_entries()` in a list, or an encoded form past
`max_json_len()` — instead of emitting wire JSON the peer's
`from_json` would reject; `to_json` stays the unchecked form. The
size refusal is estimated before encoding, so refusing a huge
merged state does not allocate its oversized JSON first.

**State-based merge.** Each type ships its whole state and merges
whole states. Merge is commutative, associative, and idempotent for
every type here, and the test suite checks all three laws plus
convergence under every merge order of three replicas:

```blood
let ab = a.merged(b)   // a merged copy; neither input changes
let ba = b.merged(a)
assert ab.equals(ba)          // commutativity
assert ab.merged(ab).equals(ab)   // idempotence
a.merge(b)             // or merge in place
```

**Equality.** `equals` compares replicated state only, not the local
replica id or local sequence, so the two sides of a merge compare
equal even though each kept its own id. `canonical_json()` goes
further: local replica blanked and sequence reduced to the replicated
maximum, so converged replicas emit identical bytes (comparison
only — it is not decodable wire state). `duplicate()` makes an
independent copy.

**JSON.** `to_json()` emits canonical JSON (entries sorted, one per
dot or replica), and `from_json(json)` returns `Result<T, str>`,
validating the `version` and `kind` fields, replica ids, and dot
shapes before canonicalizing. Malformed or foreign state is an
`Err`, never a panic. Ingress is size-bounded (`max_json_len()` =
16 MiB, `max_entries()` = 100 000 entries per list,
`max_value_len()` = 64 KiB per value). The wire form of each type is
shown below; `gc_ranges` appears only after tombstone GC, so
pre-GC v1 JSON still decodes.

**Tombstone GC.** OR-Set/MV-Register removes and RGA deletes can be
compacted once every active member has acked them. Build each
member's ack as a `Frontier` (`observe(replica, seq)`), then call
`gc_acknowledged([ack1, ack2, …])` — it compacts only below
`Frontier.minimum(acks)`, and with no acks it is a no-op. Compacted
dots are retained as coalesced `gc_ranges`, so a stale pre-GC state
merging back in cannot resurrect the deleted value or character.
The frontier is a caller/membership assertion: over-claiming acks
prunes data some member has not seen removed, as in every CRDT.
RGA GC compacts a deleted node only when its whole subtree is
compacting with it (children anchor on their parent), so a deleted
suffix chain — or a deleted parent cycle in crafted state —
collapses in one call, while deleted ancestors of a live character
are kept. RichText GC additionally compacts losing marks below the
frontier, and a winning unset only together with every known
competing mark, so a stale pre-GC set mark is pruned by the retained
range and cannot resurrect the attribute (see Rich text).

## G-Counter

Grow-only counter. Each replica owns one slot and only raises it;
merge takes the per-replica maximum, and the value is the sum of all
slots, so concurrent increments all count and re-merging an old
snapshot never double-counts.

| Call | Effect |
|---|---|
| `GCounter.new(replica)` | Empty counter for a writer |
| `c.increment(by)` / `c.inc()` | Raise this replica's slot (saturating) |
| `c.value()` | Sum of all slots |
| `c.count_for(replica)` | One replica's slot |
| `c.merge(other)` / `c.merged(other)` | Per-replica maximum |
| `c.to_json()` / `GCounter.from_json(json)` | State exchange |

```json
{"version":1,"kind":"g_counter","replica":"phone","counts":[{"replica":"laptop","value":4},{"replica":"phone","value":3}]}
```

## PN-Counter

A counter that goes up and down: two grow-only halves, one for
increments and one for decrements. Merge takes the per-replica
maximum of each half; `value()` is positive minus negative as an
`i64` (saturated) and may go below zero.

| Call | Effect |
|---|---|
| `PNCounter.new(replica)` | Empty counter for a writer |
| `c.increment(by)` / `c.inc()` | Raise the positive half |
| `c.decrement(by)` / `c.dec()` | Raise the negative half |
| `c.value()` | Positive minus negative |
| `c.positive_value()` / `c.negative_value()` | Each half's sum |
| `c.merge(other)` / `c.merged(other)` | Maximum of each half |
| `c.to_json()` / `PNCounter.from_json(json)` | State exchange |

```json
{"version":1,"kind":"pn_counter","replica":"phone","positive":[{"replica":"phone","value":10}],"negative":[{"replica":"laptop","value":5},{"replica":"phone","value":2}]}
```

## LWW-Register

Last-writer-wins register holding one string. Each write carries a
caller-supplied timestamp — feed it from a monotonic source, a logical
clock or wall time in a fixed unit. Merge keeps the write with the
larger `(timestamp, writer, value)` tuple, so ties resolve the same
way on every replica. `set` returns whether the write was applied; a
stale write changes nothing.

| Call | Effect |
|---|---|
| `LWWRegister.new(replica)` | Unset register |
| `LWWRegister.with_value(replica, value, timestamp)` | Register with a first write |
| `r.set(value, timestamp)` | Write locally; `true` when applied |
| `r.set_bounded(value, ts, now, max_drift)` | As `set`, rejecting far-future `ts` |
| `r.merge_bounded(other, now, max_drift)` | Merge untrusted state under a drift bound |
| `r.apply_delta_bounded(delta, now, max_drift)` | Apply an untrusted delta under a drift bound |
| `LWWRegister.from_json_bounded(json, now, max_drift)` | Decode under a drift bound |
| `r.value()` / `r.timestamp()` / `r.writer()` / `r.is_set()` | Current write |
| `r.merge(other)` / `r.merged(other)` | Keep the winning write |
| `r.to_json()` / `LWWRegister.from_json(json)` | State exchange |

```json
{"version":1,"kind":"lww_register","replica":"phone","value":"Final","timestamp":120,"writer":"laptop"}
```

A sentinel timestamp (`u64::MAX - 1` or `u64::MAX`), an invalid
writer, or an oversized value is always rejected, on the default
path as well as the bounded one. The legacy `set`/`merge`/`apply_delta` cannot
know "now", so for untrusted peers use the `*_bounded` forms
(including `apply_delta_bounded` — the delta path must not bypass
the bound) with a local clock reading and maximum drift
(HLC-style): a far-future write is rejected before it enters
state, so it cannot poison the register and a later legitimate
write still wins. Concurrent writes are still discarded
by design — use MV-Register when they must not be.

For a configured bound that travels with the replica, use
`LwwIngressGuard.try_new(max_skew)`: it latches the highest local
clock reading it has observed (a regression cannot shrink the
bound, a sentinel reading is refused) and gates ingress through
`guard.merge_register(mut r, other, now)`,
`guard.apply_delta(mut r, delta, now)`, and
`guard.decode_register(json, now)`. The `*_observed` forms use
only the latched clock and fail closed on a set write when no
clock reading was ever observed, so legacy state without clock
metadata is refused instead of trusted. The guard persists as
validated JSON (`to_json` / `from_json`). The pure `merge` join
itself stays total and order-independent — bounding the join by a
wall clock would break convergence — so the skew bound lives at
ingress, where untrusted state enters.

## MV-Register

Multi-value register: concurrent writes are all retained instead of
one silently discarding the other. A `set` tombstones exactly the
writes it observed, so a sequential set resolves to one value while
concurrent sets both survive until a later set that saw both
resolves them.

| Call | Effect |
|---|---|
| `MVRegister.new(replica)` | Unset register |
| `r.set(value)` / `r.try_set(value)` | Write; returns minted `Dot` / `Result<Dot, str>` |
| `r.values()` / `r.is_set()` | Present values, sorted; >1 means concurrent writes |
| `r.merge(other)` / `r.merged(other)` | Union of writes and tombstones |
| `r.gc(frontier)` / `r.gc_acknowledged(acks)` | Frontier-gated tombstone compaction |
| `r.to_json()` / `MVRegister.from_json(json)` | State exchange |

## OR-Set

Observed-remove set of strings with add-wins semantics. Each `add`
mints a fresh dot `(replica, seq)`; `remove` tombstones exactly the
dots observed for that value. A concurrent add of the same value —
one the remover never saw — survives the merge, and re-adding a
removed value mints a new dot so the value returns.

```blood
let a = ORSet.new("phone")
a.add("apple")
let b = a.with_replica("laptop")
a.remove("apple")   // retires the dot a observed
b.add("apple")      // concurrent re-add, fresh dot
a.merge(b)
assert a.contains("apple")   // add wins
```

| Call | Effect |
|---|---|
| `ORSet.new(replica)` | Empty set for a writer |
| `s.add(value)` | Add and return the minted `Dot` |
| `s.remove(value)` | Tombstone observed dots; `true` when present |
| `s.contains(value)` / `s.values()` / `s.len()` / `s.is_empty()` | Present values, sorted |
| `s.tombstone_count()` / `s.gc_range_count()` | Retired dots / compacted GC ranges |
| `s.gc(frontier)` / `s.gc_acknowledged(acks)` | Frontier-gated tombstone compaction |
| `s.frontier()` | Contiguous frontier of this state (stops at the first missing dot) |
| `s.merge(other)` / `s.merged(other)` | Union of adds and tombstones |
| `s.to_json()` / `ORSet.from_json(json)` | State exchange |

```json
{"version":1,"kind":"or_set","replica":"phone","seq":2,"adds":[{"value":"apple","replica":"laptop","seq":1},{"value":"plum","replica":"laptop","seq":2},{"value":"apple","replica":"phone","seq":1},{"value":"pear","replica":"phone","seq":2}],"removes":[{"replica":"phone","seq":1}]}
```

## RGA text sequence

A replicated growable array for plain text. Each character (Unicode
scalar value) is a node anchored after its predecessor; the head
anchors on the root dot `("", 0)`. Deletes are tombstones, so inserts
anchored on a deleted character keep their place. Node ids carry a
Lamport clock: an insert made after seeing other text lands directly
after its anchor, ahead of older siblings. Concurrent inserts after
the same anchor order by descending `(seq, replica)`, the same on
every replica — two writers inserting `Y` and `X` after the `c` of
`cat` converge on one text in either merge order.

```blood
let a = RgaText.new("phone")
a.append("cat")
let b = a.with_replica("laptop")
a.insert(1, "Y")
b.insert(1, "X")
a.merge(b)
assert a.text() == "cYXat"
assert b.merged(a).text() == "cYXat"
```

| Call | Effect |
|---|---|
| `RgaText.new(replica)` | Empty sequence for a writer |
| `t.insert(index, text)` | Insert at a visible index; `false` past the end |
| `t.append(text)` / `t.prepend(text)` | Insert at either end |
| `t.delete(index)` / `t.delete_range(index, count)` | Tombstone visible characters |
| `t.text()` / `t.len()` / `t.is_empty()` | Visible text and character count |
| `t.node_count()` / `t.tombstone_count()` / `t.gc_range_count()` | State size, tombstones, GC ranges |
| `t.gc(frontier)` / `t.gc_acknowledged(acks)` | Compact deleted subtrees below the frontier |
| `t.try_insert(index, text)` | Checked insert; `Err` leaves state unchanged |
| `t.merge(other)` / `t.merged(other)` | Union of nodes, deletes OR-ed |
| `t.to_json()` / `RgaText.from_json(json)` | State exchange |

A node whose parent state has not arrived yet reads at the head and
settles under its parent once that state merges in. Indexes count
visible characters, not bytes, so `len()` and `insert` agree on
multi-byte text. Sentinel seq values (`u64::MAX - 1` / `u64::MAX`)
are the Lamport exhaustion poison: `from_json` rejects them in the
stored clock, nodes, parents, and GC ranges (a crafted sentinel
would brick every insert on any merging replica and spread),
`merge`/`apply_delta` drop them instead of adopting them, and
`try_to_json` refuses to emit them. The same sentinel policy
covers every sequence-like quantity in this package — OR-Set /
MV-Register dots, counter slots, frontier/ack values, LWW
timestamps, membership epoch/ack-round/clock/lease — with
`u64::MAX - 2` as the last admissible value; local writes never
mint into the sentinel band. If a genuine top-of-range node merges
in and exhausts the current replica, `with_replica` to a fresh
incarnation recovers — dots stay unique and convergence stays
deterministic, only insert positioning against top-of-range
siblings degrades.

```json
{"version":1,"kind":"rga_text","replica":"phone","seq":4,"nodes":[{"replica":"laptop","seq":4,"parent_replica":"phone","parent_seq":1,"value":"X","deleted":false},{"replica":"phone","seq":1,"parent_replica":"","parent_seq":0,"value":"c","deleted":false},{"replica":"phone","seq":2,"parent_replica":"phone","parent_seq":1,"value":"a","deleted":false},{"replica":"phone","seq":3,"parent_replica":"phone","parent_seq":2,"value":"t","deleted":false},{"replica":"phone","seq":4,"parent_replica":"phone","parent_seq":1,"value":"Y","deleted":false}]}
```

## Rich text

`RichText` is the RGA character sequence plus convergent
per-character attribute marks (bold, italic, link, color, …),
eliminating the plain-RGA "no rich-text attributes" limit without
changing `RgaText`'s wire form. Characters interleave exactly as in
RGA — concurrent inserts after one anchor order by descending
`(seq, replica)` — and each mark mints its own dot from the same
Lamport clock, targeting one character dot and one attribute key.
For each `(character, key)` the winner is the mark with the greatest
`(seq, replica)`: a mark minted after seeing a competitor wins
causally, concurrent marks break the tie by replica id on every
replica. Unsetting mints a tombstone mark, so concurrent set/unset
converge instead of resurrecting by arrival order. Marks target
character dots, never ranges, so a concurrent insert inside a bold
span interleaves deterministically as unmarked text unless the
inserter marks it with `try_insert_with_marks`. `spans()` derives
maximal runs of equal winning attributes; concatenating span texts
yields `text()`.

```blood
let doc = RichText.new("phone")
doc.append("hello world")
doc.set_mark(0, 5, "bold", "true")
doc.set_mark(6, 5, "link", "https://example.com")
assert doc.spans()[0].text == "hello"
assert doc.mark_at(6, "link") is .Some(_)
doc.unset_mark(0, 5, "bold")
```

| Call | Effect |
|---|---|
| `RichText.new(replica)` / `try_new` | Empty rich text for a writer |
| `t.insert` / `append` / `prepend` / `try_insert` | Unmarked character insert, as RGA |
| `t.try_insert_with_marks(index, text, attrs)` | Atomic insert carrying attributes |
| `t.set_mark(index, count, key, value)` / `try_set_mark` | Set an attribute on a visible range |
| `t.unset_mark(index, count, key)` / `try_unset_mark` | Tombstone an attribute on a range |
| `t.attributes_at(index)` / `t.mark_at(index, key)` | Winning attributes / one value |
| `t.spans()` | Maximal equal-attribute runs, attrs sorted by key |
| `t.delete` / `delete_range` / `text` / `len` | As RGA |
| `t.mark_count()` / `t.tombstone_count()` / `t.gc_range_count()` | State size |
| `t.gc(frontier)` / `t.gc_acknowledged(acks)` | Frontier-gated character + mark GC |
| `t.frontier()` | Honest ack; empty while a parent/mark target is missing |
| `t.delta_since` / `delta_since_state` / `apply_delta` | Delta sync (winning unsets always ride) |
| `t.merge(other)` / `t.merged(other)` / `equals` | Union of characters and marks |
| `t.to_json()` / `RichText.from_json(json)` | State exchange |
| `RichText.from_rga_text(t)` / `t.to_rga_text()` | Adopt / drop to plain RGA, dots kept |

Bounds are fail-closed with no eviction: characters plus marks
together are capped at `max_entries()` for minting and ingress, a
key is 1–64 chars of `[a-z0-9_-]` starting alphanumeric
(`is_valid_mark_key`), a value is 1–1024 bytes with no control
characters, and one character carries at most 32 distinct keys ever
(`max_marks_per_char()`). `from_json` rejects malformed keys/values,
sentinel seqs, duplicate mark dots, and mark dots colliding with
character dots; `merge` drops invalid marks instead of adopting
them. Every `try_*` form validates range, key/value, caps, and seq
headroom before minting, so a failure changes nothing.

GC is frontier-gated like every type here. Deleted characters
compact under the RGA subtree rule; a losing mark dominated by the
frontier compacts into `gc_ranges`; a winning unset compacts only
when every known competing mark for that `(character, key)` is also
dominated, and they compact together, so a stale pre-GC state
reintroducing the old set mark is pruned by the retained range and
cannot resurrect the attribute; a winning set compacts only once
its character is deleted or GC-covered. Marks whose target
character has not arrived yet are never compacted, and such a state
acks an empty frontier. Compacted dots stay in coalesced ranges —
the anti-resurrection record — bounded by the same entry cap at
ingress and egress; nothing is ever evicted. Over-claiming acks
remains a caller bug, as with all GC here. Signed (HMAC/Ed25519),
authenticated, and sealed merge forms exist for `RichText` exactly
as for the other types, under kind `rich_text`.

## Delta sync

Every type can cut a delta instead of shipping whole state. A delta is
a sparse state of the same type — ship it with `to_json()` /
`from_json()`, apply it with `apply_delta()` (which is merge, so
applying twice changes nothing):

```blood
let delta = cart_a.delta_since(peer_ack_frontier)  // or delta_since_state(peer)
cart_b.apply_delta(delta)   // same result as cart_b.merge(cart_a)
```

- `delta_since(frontier)` trusts the peer's ack frontier: everything
  at or below it is asserted applied. The delta carries adds, nodes,
  and counter slots above the frontier, plus **all** live tombstones
  and GC ranges — a remove/delete mints no dot, so a frontier cannot
  prove the peer saw it, and dropping it would leave deleted data
  showing. Frontier-gated GC shrinks that part into coalesced ranges.
  An over-claiming frontier under-delivers and replicas diverge until
  a full merge or exact delta repairs them (the tests pin this down).
- `delta_since_state(peer)` is the exact set difference against the
  peer's actual state: no ack assertion, and tombstones/ranges the
  peer already holds (or has GC-compacted into covering ranges) are
  omitted. It is the smallest correct delta, at the cost of the
  sender holding the peer state to diff against. An exact delta is
  cut for that one peer — relaying it to a third replica that lacks
  the omitted tombstones can resurrect deleted data there, so cut a
  fresh delta per peer.

For counters the frontier entry is the slot value acked — for
PN-Counter that is the *positive* slot only, and the negative half
rides in full, since one frontier entry cannot encode both halves
and gating decrements on the positive ack would drop unseen ones.
For LWW-Register a write at exactly the acked timestamp still ships,
to settle a same-timestamp tie. Every type's `frontier()` builds its
honest ack: OR-Set/MV-Register frontiers are contiguous (they stop
at the first missing dot, so a partial state cannot ack dots it
never saw) and an RGA state with a missing parent acks nothing
until the parent arrives. A frontier is a per-document, per-type
assertion — never reuse one document's or type's frontier for
another. `ORSet.add_many(values)` /
`try_add_many` is the atomic bulk-import path (one dot per value,
all validated before any dot is minted).

## Membership, leases, and ack frontiers

`Membership` is the layer that supplies honest frontiers. One
coordinator (or external consensus/config replicating the value)
holds the view; times are caller-supplied in one fixed unit, so lease
expiry is only as trustworthy as the caller's `now`. The view latches
the highest `now` it has observed (`last_now`, persisted in JSON;
pre-latch JSON still decodes) and evaluates leases at
`max(now, last_now)`, so a clock regression cannot resurrect an
expired member's write fence, ack, or stable frontier. Every
`now`-taking method therefore takes the view mutably. Rejected
calls do not latch: a join/renew/ack that fails validation
(unknown or expired member, full or epoch-exhausted view, ack
frontier past `max_entries()`), a write/fence check for an unknown
replica, a stale fence token, and a prune that removes nobody all
leave `last_now` untouched, so a far-future `now` on a rejected
call cannot freeze the view and expire every live lease with it.
Observing a known member's expiry, a successful prune, and the
coordinator queries (`stable_frontier`, `active_members`) do
latch. A sentinel clock reading (`u64::MAX - 1` / `u64::MAX`) is
ignored by `observe_time` instead of latched, and a view whose
stored clock, epoch, ack round, or lease expiry is a sentinel is
bricked by construction, so `from_json`, `adopt`, and `try_new`
reject it.

```blood
let view = Membership.new()
view.join("phone", now, 300)          // lease, epoch bump
view.join("laptop", now, 300)
view.begin_ack_round()                // after broadcasting state
view.ack("phone", phone_frontier, now)
view.ack("laptop", laptop_frontier, now)
let stable = view.stable_frontier(now)  // minimum ack, this round only
cart.gc(stable)                       // safe tombstone compaction
```

Fail-closed rules: only a live lease may write (`can_write` /
`fence`), renew, or ack — an expired member's ack is rejected and it
must rejoin (ack reset, epoch bump) and resync before writing.
`stable_frontier(now)` counts only acks from the current ack round,
so an ack made before a remove existed cannot authorize its GC; a
live member that has not acked this round blocks the frontier, while
an expired member stops blocking it (`prune_expired` removes it).
`epoch` bumps on every join/leave/prune and fences stale writers via
`fence` / `validate_fence`. `adopt(other)` takes a strictly newer
epoch wholesale and rejects stale views, a sentinel epoch or ack
round (adopting one would brick the view), and structurally invalid
views; the clock latch never regresses across adoption. That is
view transfer, not consensus: two coordinators minting the same
epoch is a split brain this type does not solve. Membership state round-trips as validated
JSON (`to_json` / `try_to_json` / `from_json`, duplicates and
crafted acks rejected; stored ack frontiers are capped at
`max_entries()` replicas, same-round merges included). The
coordinator must authenticate a replica's identity before calling
`join`/`renew`/`leave`/`ack` on its behalf and must
`validate_fence` before applying a writer's state or delta: this
layer checks lease and epoch, it does not prove who is calling,
and `merge`/`apply_delta` on the data types do not consult it.
The signed ack forms (`ack_signed` / `ack_signed_ed25519`, see
"Signed state" below) authenticate the acking member when the
coordinator cannot.

## Signed state (authenticated transport)

The plain `to_json` / `from_json` / `merge` / `ack` paths are
unauthenticated: bounded validation (size caps, drift bound,
sentinel rejection) limits the blast radius of crafted state —
a GC range pruning another replica's dots, a pre-tombstoned
future dot, a spoofed LWW writer, a lying ack frontier — but it
cannot tell honest state from well-formed forged state. Two
opt-in signed envelopes close that gap; verify before merging,
and drop the payload untouched when verification fails. Both bind
the state kind, the sender, and a caller-chosen context (a
document/session id, or epoch+round for acks) into the
authentication, so an envelope cannot be spliced across types or
replayed into another document, epoch, or ack round. Context must
be non-empty — it is the replay boundary, and an empty one is
refused on both sign and verify. The v1 forms below remain for
compatibility with already-deployed peers; same-context replay
of a v1 envelope is possible there. The v2 forms (next section)
bind a sequence number and issue time into the authentication
and reject replays outright — sign v2 for new deployments. Acks
bind epoch+round, so a captured ack cannot gate a later round's
GC. Relayed
contents are authenticated as the sender's assertion, not as
each contained dot's origin.

**Shared-key (HMAC-SHA256).** For peers that share a secret
(`key`, at least `min_signing_key_len()` = 16 bytes, caller-managed
and never shipped in state):

```blood
let wire = cart.to_signed_json(key, "cart-1")            // Result<str, str>
let received = ORSet.from_signed_json(key, "phone", "cart-1", wire_json)
```

Every type has `to_signed_json(key, context)` /
`from_signed_json(key, expected_sender, context, envelope)`
(G-Counter, PN-Counter, LWW-Register, MV-Register, OR-Set, RGA;
an unset LWW register has no writer and refuses to sign, and the
decoded replica/writer must match the envelope sender — counters
included, even when `expected_sender` is `""` for group
authentication). The
generic forms are `sign_envelope` / `verify_envelope`, with
`signed_envelope_sender` as an unverified peek for selecting a
per-replica key. Acks: `sign_ack_envelope(key, replica, epoch,
round, frontier)` and `view.ack_signed(key, envelope, now)`.
Honest limit: HMAC is *group* authentication — every holder of
the shared key can sign as any sender, so this stops outsiders
and cross-talk, not a malicious key holder spoofing a writer or
acking for another member. Per-member HMAC keys (peek the sender,
pick that member's key, then verify) or the Ed25519 form below
give per-replica authenticity.

**Per-replica (Ed25519).** Each replica holds its own seed
(`[u8; 32]`, caller-managed secret, CSPRNG-generated); verifiers
pin the replica's public key —
`ed25519_public_key_hex(seed)`, 64 lowercase hex chars — against
the replica id, either in their own registry or in this package's
`PeerAllowlist` (next section). Envelopes carry no public key to
trust on first use:

```blood
let wire = cart.to_signed_json_ed25519(phone_seed, "cart-1")
let received = ORSet.from_signed_json_ed25519(
    pinned_phone_key_hex, "phone", "cart-1", wire_json)
```

The `_ed25519` forms mirror the HMAC ones on every type, plus
`sign_envelope_ed25519` / `verify_envelope_ed25519` /
`ed25519_envelope_sender`, and `sign_ack_envelope_ed25519` /
`view.ack_signed_ed25519(pinned_key_hex, expected_sender,
envelope, now)`. Differences that matter: there is no
accept-any-sender form (`expected_sender` is required and must
match exactly), the envelope pins `alg: "ed25519"` under a
domain-separated signing input so HMAC and Ed25519 envelopes
cannot be spliced into each other's path, and verification
refuses small-order/non-canonical public keys and signature
points and `S >= L`. Rotate by pinning the new public key and
re-signing; old envelopes then fail closed. Signed transport
authenticates origin, it does not encrypt state — the sealed
form below does both.

**Envelope v2 (replay window + clock-skew bound).** The v2 forms
add a per-(context, sender) sequence number and an issue time,
both covered by the MAC/signature:
`sign_envelope_v2(key, kind, sender, context, seq, issued_at,
payload)` / `verify_envelope_v2(key, kind, sender, context,
envelope, mut window, now, max_skew)`, the Ed25519 mirrors
`sign_envelope_ed25519_v2` / `verify_envelope_ed25519_v2`, typed
LWW forms (`to_signed_json_v2` / `from_signed_json_v2` and the
`_ed25519_v2` pair, which also bound the payload timestamp), and
ack forms (`sign_ack_envelope_v2` / `view.ack_signed_v2`, plus
Ed25519 mirrors). Verification is fail-closed and ordered: MAC
or signature first, then `issued_at` at most `max_skew` ahead of
`now` (boundary inclusive), and only then is `seq` recorded in
the `ReplayWindow` — a forged or far-future envelope never burns
a sequence number the honest envelope still needs. The window is
a sliding bitmap per (context, sender) (default 1024 sequence
numbers, 256 peers; `ReplayWindow.try_with_limits` configures
both, hard-capped): replays and sequence numbers older than the
window are rejected, out-of-order delivery inside the window is
accepted exactly once, and a full window refuses new peers
rather than evicting one (eviction would reopen replay). Persist
the window (`to_json` / `from_json`, validated on restore) after
every successful verify — an unpersisted window cannot reject
replays from before a restart. Legacy v1 envelopes carry no
seq/issued_at metadata and are rejected by every v2 verify path.

**Authenticated + sealed merge (allowlist, AEAD).** The merge
entry points that enforce *who may merge at all*:
`PeerAllowlist` enrols each peer's Ed25519 signing key and
X25519 encryption key (`ed25519_public_key_hex(seed)` /
`x25519_public_key_hex(secret)`), fail-closed — an empty
allowlist admits nobody, unknown or revoked peers are rejected
before any payload is decoded, one key may be enrolled to
exactly one peer, rotation (`rotate`) requires a strictly
greater epoch, and `revoke` leaves a tombstone so the keys
cannot be re-enrolled under another id. Persist the allowlist
(`to_json` / `from_json`, validated on restore) with the same
integrity protection as the keys it pins: whoever can rewrite
it can enrol themselves, and first-trust enrolment stays out of
band with the caller.

Sending state is minted through a persisted `MergeSender`
(one per context+sender): it claims each sequence number
exactly once and remembers every sealed (ephemeral key, nonce)
pair, refusing reuse and refusing to evict when full. Persist
it after every send, like the `ReplayWindow` after every
receive.

```blood
let allowlist = PeerAllowlist.new()
allowlist.add("alice", ed25519_public_key_hex(alice_seed),
    x25519_public_key_hex(alice_secret), 1)
allowlist.add("bob", ed25519_public_key_hex(bob_seed),
    x25519_public_key_hex(bob_secret), 1)
let sender = MergeSender.try_new("alice", "cart-1", 1)  // persist me
let wire = cart.to_sealed_merge_json(allowlist, mut sender,
    alice_seed, "bob", ephemeral_seed, nonce, now)
let merged = bob_cart.merge_sealed(allowlist, "bob", bob_secret,
    "cart-1", wire_json, mut window, now, max_skew)     // bool, atomic
```

Every type has `to_authenticated_merge_json` /
`merge_authenticated` (Ed25519 v2 envelope verified against the
allowlist; plaintext payload) and `to_sealed_merge_json` /
`merge_sealed` (encrypt-then-sign: X25519 ephemeral-static
agreement, HKDF-SHA256 bound to kind/sender/recipient/context/
seq, ChaCha20-Poly1305 with the canonical header as AAD, then
an Ed25519 signature over header+ciphertext). Receivers check
the allowlist, then the signature, then the `issued_at` skew
bound, then (sealed) open the AEAD, then decode and bind the
state replica/writer to the sender — LWW payload timestamps
are drift-bounded too — and only then record the replay seq
and merge. Any rejection (forged or revoked peer, tampered
ciphertext, wrong recipient secret, far-future write, replay,
cross-context or cross-type splice) returns `false` with local
state untouched and no sequence number burned. Key management
fails closed: all-zero seeds/secrets/nonces are refused, the
ephemeral seed must differ from the signing seed and be fresh
CSPRNG output per envelope (this package generates no key
material and holds no Random cap), a sender seed must derive
exactly its enrolled signing key, and a recipient secret must
derive exactly its enrolled encryption key. Generic forms:
`sign_authenticated_envelope` / `verify_authenticated_envelope`
and `seal_envelope` / `open_sealed_envelope`; the typed merge
forms are preferred because they decode, bind, and merge
atomically. Relayed contents remain the sender's assertion,
not each contained dot's origin.

## Scope and limits

Delta sync ships what changed since an ack, but a frontier delta
still carries every live tombstone (see above); without GC, a
remove-heavy set's delta stays tombstone-sized. Tombstones stay in
state until frontier-gated GC compacts them into ranges.
Values are strings and counters — compose richer documents from
several CRDTs, one per field, merging each on its own. `RichText`
adds convergent attribute marks over the RGA sequence; there is
still no undo, and marks are per-character attributes, not embedded
objects or block structure. The
unsigned paths have no authentication and do not encrypt
state: a peer that can write valid state can still write *wrong*
state (the drift bound and size limits bound the damage, they do
not authenticate the writer) — crafted GC ranges,
pre-tombstoned future dots, spoofed LWW writers, and lying ack
frontiers are all accepted as valid unsigned state. Use the
signed envelopes above (shared-key HMAC, per-replica Ed25519,
or the allowlisted authenticated/sealed merge forms, which
also encrypt) when the transport cannot already authenticate
the sender; plain `merge` itself still trusts whatever state
it is handed. Replayed or empty merges, absent removes,
and empty-frontier GC are no-ops that skip cloning the state, so
replay cost does not scale with document size.

## Development

```bash
blood test --release    # merge laws, convergence, delta, membership, 10k/100k scale
blood bench -k crdt --samples 3   # merge / delta cut / delta apply at 10k and 100k
cd examples && blood run     # the example in main.blood, all types + delta + membership
blood check
```

## License

MIT. See [LICENSE](LICENSE).
