#!/usr/bin/env bash
# CI smoke for bloodstack-crdt: README example output verbatim, and
# a clean consumer package running the README quick-start snippet
# verbatim through a path dependency. No CLI ships in examples/
# (it is a runnable example program, not a CLI), so there are no
# CLI exit codes to pin beyond the example's own exit 0.
#
# Note: examples/README.md lists only the first six output lines;
# the example also prints MV-Register, GC, delta-sync and membership
# lines. The full output is pinned here so any drift is red, but
# examples/README.md should be extended to match.
set -u
export PATH="$HOME/.blood/bin:$PATH"
BLOOD_BIN="${BLOOD_BIN:-blood}"
cd "$(dirname "$0")" || exit 1
TMP="$(mktemp -d /tmp/bloodstack-crdt-smoke.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
fails=0
expect_rc() { # wanted label command...
  local want="$1" label="$2"; shift 2
  "$@" > "$TMP/out.txt" 2> "$TMP/err.txt"
  local rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "SMOKE FAIL: $label: exit $rc, want $want"
    cat "$TMP/out.txt" "$TMP/err.txt"
    fails=$((fails+1))
  else
    echo "ok: $label (exit $rc)"
  fi
}

# README example, verbatim output (examples/README.md "Expected
# output" for the first six lines, plus the lines it omits).
run_example() { (cd examples && timeout 300 "$BLOOD_BIN" run); }
expect_rc 0 "example blood run" run_example
cat > "$TMP/expected-example.txt" <<'EOF'
likes: 7
stock: 3
title: Final (by laptop)
cart: apple, pear, plum
note: cYXat
note json: {"version":1,"kind":"rga_text","replica":"phone","seq":4,"nodes":[{"replica":"laptop","seq":4,"parent_replica":"phone","parent_seq":1,"value":"X","deleted":false},{"replica":"phone","seq":1,"parent_replica":"","parent_seq":0,"value":"c","deleted":false},{"replica":"phone","seq":2,"parent_replica":"phone","parent_seq":1,"value":"a","deleted":false},{"replica":"phone","seq":3,"parent_replica":"phone","parent_seq":2,"value":"t","deleted":false},{"replica":"phone","seq":4,"parent_replica":"phone","parent_seq":1,"value":"Y","deleted":false}]}
mv title candidates: Final A, Final B
cart gc compacted: 1, cart: apple, pear, plum
shelf via delta (1 adds, 1 tombstones): apple, fig, plum
gc before laptop acks: 0
gc after both ack: 1, shelf: apple, fig, plum
EOF
diff -u "$TMP/expected-example.txt" "$TMP/out.txt" \
  || { echo "SMOKE FAIL: example output drifted from README"; fails=$((fails+1)); }

# Clean consumer: fresh package, path dependency on this library,
# README quick-start snippet verbatim as its main.
mkdir -p "$TMP/ws/consumer"
cp -r "$PWD" "$TMP/ws/bloodstack-crdt"
cat > "$TMP/ws/workspace.blood" <<'EOF'
Workspace {
    members: ["consumer", "bloodstack-crdt"]
    toolchain: "0.0.29"
}
EOF
cat > "$TMP/ws/consumer/package.blood" <<'EOF'
Package {
    name: "crdt_consumer"
    version: "0.1.0"
    entry: "app.main"
    caps: [.Stdio]
    deps: [
        Dep { name: "bloodstack_crdt", source: .Path { path: "../bloodstack-crdt" }, caps: [] }
    ]
}
EOF
cat > "$TMP/ws/consumer/main.blood" <<'EOF'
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
EOF
run_consumer() { (cd "$TMP/ws/consumer" && timeout 300 "$BLOOD_BIN" run); }
expect_rc 0 "clean consumer blood run" run_consumer
grep -qx 'likes: 7' "$TMP/out.txt" \
  || { echo "SMOKE FAIL: consumer quick-start output"; cat "$TMP/out.txt"; fails=$((fails+1)); }

echo "crdt smoke: $fails failure(s)"
[ "$fails" -eq 0 ]
