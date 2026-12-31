# Example

`main.blood` in the package root is the runnable example. Two replicas
(`phone` and `laptop`) edit offline and merge: a G-Counter sums
concurrent increments, a PN-Counter nets increments against
decrements, an LWW-Register keeps the later write, an OR-Set keeps a
concurrently re-added value, and an RGA text converges after
concurrent inserts, with its state exchanged as JSON.

Run it from the package root:

```bash
cd examples && blood run
```

Expected output:

```text
likes: 7
stock: 3
title: Final (by laptop)
cart: apple, pear, plum
note: cYXat
note json: {"version":1,"kind":"rga_text","replica":"phone","seq":4,"nodes":[{"replica":"laptop","seq":4,"parent_replica":"phone","parent_seq":1,"value":"X","deleted":false},{"replica":"phone","seq":1,"parent_replica":"","parent_seq":0,"value":"c","deleted":false},{"replica":"phone","seq":2,"parent_replica":"phone","parent_seq":1,"value":"a","deleted":false},{"replica":"phone","seq":3,"parent_replica":"phone","parent_seq":2,"value":"t","deleted":false},{"replica":"phone","seq":4,"parent_replica":"phone","parent_seq":1,"value":"Y","deleted":false}]}
```
