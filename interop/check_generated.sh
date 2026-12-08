#!/usr/bin/env bash
# Format both sides identically so literal/comment changes remain visible.
set -euo pipefail
cd "$(dirname "$0")/.."
VEXE="${VEXE:-v}"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
check() {
  local proto=$1 file=$2
  shift 2
  "$VEXE" run cmd/vpbgen -m main "$@" -o "$tmp/fresh.v" "$proto" >/dev/null
  cp "$file" "$tmp/committed.v"
  "$VEXE" fmt -w "$tmp/fresh.v" "$tmp/committed.v" >/dev/null
  diff -u "$tmp/committed.v" "$tmp/fresh.v"
}
check interop/scalars.proto interop/scalars_pb.v -json
check bench/bench.proto bench/v/bench_pb.v
check examples/addressbook/addressbook.proto examples/addressbook/addressbook_pb.v
