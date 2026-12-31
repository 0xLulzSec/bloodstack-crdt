# bloodstack-crdt

Conflict-free replicated data types (CRDTs) for **Blood Lang**, written
in pure Blood with no dependencies: a G-Counter, a PN-Counter, an
LWW-Register, an OR-Set, and an RGA text sequence. Replicas edit
offline, exchange state as JSON, and merge in any order, any number of
times, converging on the same value without coordination.

## Install

```bash
blood pkg add github:0xLulzSec/bloodstack-crdt@v0.1.0 --name bloodstack_crdt
```

Or vendor the package and add it as a path dependency in `package.blood`.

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
in `main.blood`, which runs all five types end to end.

## Concepts

**Replica ids.** Every writer owns a unique, stable replica id
(`"phone"`, `"laptop"`, a UUID, …). Two live writers sharing one id
can mint colliding dots and lose updates, exactly as in every CRDT.
`with_replica(id)` forks a state into a fresh writer under a new id —
the usual move after decoding state that arrived from elsewhere.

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
replica id, so the two sides of a merge compare equal even though
each kept its own id. `duplicate()` makes an independent copy.

**JSON.** `to_json()` emits canonical JSON (entries sorted, one per
dot or replica), and `from_json(json)` returns `Result<T, str>`,
validating the `version` and `kind` fields, replica ids, and dot
shapes before canonicalizing. Malformed or foreign state is an
`Err`, never a panic. The wire form of each type is shown below.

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
| `r.value()` / `r.timestamp()` / `r.writer()` / `r.is_set()` | Current write |
| `r.merge(other)` / `r.merged(other)` | Keep the winning write |
| `r.to_json()` / `LWWRegister.from_json(json)` | State exchange |

```json
{"version":1,"kind":"lww_register","replica":"phone","value":"Final","timestamp":120,"writer":"laptop"}
```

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
| `s.tombstone_count()` | Retired dots still carried in state |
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
| `t.node_count()` / `t.tombstone_count()` | State size, tombstones included |
| `t.merge(other)` / `t.merged(other)` | Union of nodes, deletes OR-ed |
| `t.to_json()` / `RgaText.from_json(json)` | State exchange |

A node whose parent state has not arrived yet reads at the head and
settles under its parent once that state merges in. Indexes count
visible characters, not bytes, so `len()` and `insert` agree on
multi-byte text.

```json
{"version":1,"kind":"rga_text","replica":"phone","seq":4,"nodes":[{"replica":"laptop","seq":4,"parent_replica":"phone","parent_seq":1,"value":"X","deleted":false},{"replica":"phone","seq":1,"parent_replica":"","parent_seq":0,"value":"c","deleted":false},{"replica":"phone","seq":2,"parent_replica":"phone","parent_seq":1,"value":"a","deleted":false},{"replica":"phone","seq":3,"parent_replica":"phone","parent_seq":2,"value":"t","deleted":false},{"replica":"phone","seq":4,"parent_replica":"phone","parent_seq":1,"value":"Y","deleted":false}]}
```

## Scope and limits

State-based sync ships whole states, which suits small values,
documents, and periodic reconciliation; it is not a delta protocol.
Tombstones (OR-Set removes, RGA deletes) stay in state so late merges
stay correct, so long-lived sets and texts grow with edit history.
Values are strings and counters — compose richer documents from
several CRDTs, one per field, merging each on its own. The RGA is a
basic character sequence: no rich-text attributes, no undo.

## Development

```bash
blood test    # merge laws, convergence, JSON round trips
cd examples && blood run     # the example in main.blood, all five types
blood check
```

## License

MIT. See [LICENSE](LICENSE).
