# protobuf.v

> [!NOTE]
> **This library is no longer developed.** V 0.5.3 and later ship a proto3
> runtime and generator in the standard library (`encoding.protobuf` and
> `v pbgen`), and new work belongs there. What this library does that the
> standard one does not yet is being raised upstream, one issue at a time. The
> code and the releases stay available; the last release is 1.5.1.

[![CI](https://github.com/we-be/protobuf.v/actions/workflows/ci.yml/badge.svg)](https://github.com/we-be/protobuf.v/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/we-be/protobuf.v)](https://github.com/we-be/protobuf.v/releases)

Complete Protocol Buffers (proto3) for V: a `.proto` → V code generator, a
wire-format runtime, canonical JSON, and gRPC/Connect service stubs.
Byte-exact against protoc, JSON-conformant against Go's protojson, and
**about 2× faster than `google.golang.org/protobuf` on both encode and
decode** on a desktop core (see [Performance](#performance)).

- **The full proto3 language** — messages, enums, `optional`, `repeated`,
  `map`, `oneof`, nested types, `import` with embedded well-known types,
  unknown-field preservation, services
- **Deterministic encoding** — same message, same bytes, every time
- **Canonical JSON** (protojson) with the spec's WKT special forms
- **gRPC client + [Connect](https://connectrpc.com) server codegen** for
  [we-be/grpc.v](https://github.com/we-be/grpc.v)
- **Passes the official protobuf conformance suite** — 1486/1486 applicable
  proto3 cases, 0 unexpected failures, re-run weekly by CI (see
  [`conformance/`](conformance/))
- **Bounded on hostile input** — nesting past 100 levels, invalid UTF-8 in a
  string field and malformed JSON are errors, and decode time and memory are
  linear in the input
- **Recursive messages** (`descriptor.proto`-style self-references) and proto3
  message-merge semantics
- **Five independent oracles** — protoc, protobuf-go's protojson, the official
  conformance runner, and (in grpc.v's CI) live grpc-go and connect-go peers

## Stability

**1.0 — the public API is stable and follows [SemVer](https://semver.org).** The
contract covers the generated message surface (`encode`/`decode`/`merge_from`/
`json`/`from_json`/`to_any`/`as_time`…), the generated enums and oneof sum types, and
`protobuf.Encoder`/`Decoder`/`WireType`/`zigzag_*`. The `protobuf.json_*` helpers
are `pub` only so generated code can reach them across modules — they are
runtime-internal and may change. See [`CHANGELOG.md`](CHANGELOG.md).

## Requirements

protobuf.v builds on **V 0.5.3**: [`.v-version`](.v-version) holds that
release's commit, which is what CI builds via
[`.github/setup-v.sh`](.github/setup-v.sh). The V 0.5.2 release and earlier
predate the 64-bit `int` the wire layer accounts for and are not supported.

## Quickstart

```sh
v install --git https://github.com/we-be/protobuf.v
```

Write a schema:

```proto
// ping.proto
syntax = "proto3";

import "google/protobuf/timestamp.proto";

message Ping {
  string host = 1;
  google.protobuf.Timestamp at = 2;
  map<string, int64> latencies_ns = 3;
  oneof result {
    int32 code = 4;
    string error = 5;
  }
}
```

Generate (or grab a prebuilt `vpbgen` from
[releases](https://github.com/we-be/protobuf.v/releases)):

```sh
v run ~/.vmodules/protobuf/cmd/vpbgen -m main -json -o ping_pb.v ping.proto
```

Use it:

```v
import time

p := Ping{
	host:         'example.com'
	at:           GoogleProtobuf_Timestamp.from_time(time.now())
	latencies_ns: {
		'p50': i64(1_200_000)
	}
	result:       Ping_Code{
		value: 200
	}
}

bin := p.encode() // deterministic wire bytes
q := Ping.decode(bin)! // and back — q == p

j := p.json()! // {"host":"example.com","at":"2026-08-08T…Z","latenciesNs":{"p50":"1200000"},"code":200}
r := Ping.from_json(j)!

if res := q.result {
	match res {
		Ping_Code { println('code ${res.value}') }
		Ping_Error { println('error ${res.value}') }
	}
}
```

### vpbgen

```
vpbgen [-m module] [-I dir]... [-json] [-o out_pb.v] [-grpc out_grpc.v] schema.proto
```

| flag | effect |
|---|---|
| `-m module` | module name for the generated file (default `main`) |
| `-I dir` | import search path, repeatable, tried in order |
| `-o out.v` | write message code here (stdout if omitted) |
| `-json` | add canonical-JSON `json()` / `from_json()` methods |
| `-grpc out.v` | also emit gRPC client stubs + Connect server glue for the file's services |

Imports resolve against `-I` dirs, then the schema's own directory, then
embedded copies of seven `google/protobuf` well-known types (`timestamp`,
`duration`, `empty`, `any`, `field_mask`, `wrappers`, `struct`) — so
`import "google/protobuf/timestamp.proto"` needs no files on disk. `api`,
`type` and `source_context` are not embedded and need the file on an `-I`
path; `descriptor.proto` is proto2 and is not supported. An import path may
not be absolute or contain `..`. Output is self-contained (imported types
are generated in), so run vpbgen once per V module.

## Performance

Paired V and Go harnesses over the same schema — identical deterministic
data, identical timing methodology, byte-identical output verified — in
[bench/](bench). V/Go time, lower is faster than Go (Ryzen 7 5800X3D, one
pinned core, median of five runs; Go 1.27.4, protobuf-go v1.36.11, V 0.5.3
`-prod`, release 1.5.0):

| payload | encode | decode |
|---|---|---|
| 86 B | **0.47** | **0.49** |
| 15 KB | **0.40** | **0.50** |
| 1.6 MB | **0.47** | **0.53** |

The schema exercises maps, a oneof, and a Timestamp submessage — and the
gap *widened* when those were added: Go pays a heap pointer per submessage
and an interface box per oneof arm; V's inline structs and boxed sum types
don't. The design behind it: encoding sizes the tree once and writes into
one exactly-sized buffer (no length backpatching), `&` receivers on
generated methods, a decode path that merges nested messages in place from
borrowed sub-buffers (`read_view`) instead of cloning them, repeated fields
that reserve a whole run of elements in one allocation, and a
single-byte-varint fast path so the common tag/field read skips the loop.
CI attaches a fresh benchmark report to every release.

What is left of decode is mostly allocation: about half its time is in the
allocator and collector, and a third of that is V's `map`, which allocates
a header for every map field when a message is created and three more
blocks on its first insert.

Ratios are hardware- and toolchain-dependent, and we report both rather
than cherry-pick. Earlier releases measured 2–3× on a desktop core; on V
0.5.3 and Go 1.27 the same 1.3.1 code measures 0.46–0.58, so that lead
came from older toolchains, not from code since changed. On GitHub's
shared runners the three CI runs before 1.4.0 put encode between 0.44 and
0.91 and decode between 0.68 and 0.96: ahead of Go in every cell, with a
wide spread from run to run. CI runs the full benchmark on every push,
prints the runner's table to the log, and fails the build if encode passes
1.1× or decode 1.5× of Go's time.

## What generates to what

| proto3 | V |
|---|---|
| `message`, nested types | struct, flattened names (`Person.Phone` → `Person_Phone`) |
| scalars | native types; zero values elided on the wire |
| `optional`, message fields | `?T` — absent is distinguishable from zero |
| `repeated` | `[]T`, packed by default, `[packed = false]` honored |
| `map<K, V>` | `map[K]V`; entries encode sorted by key (deterministic) |
| `oneof` | sum type over per-arm wrapper structs, `match`-friendly; a set arm encodes even at its zero value |
| `enum` | V enum, open — unknown values survive roundtrips |
| `import` | cross-package references; foreign packages get a CamelCase prefix (`google.protobuf.Timestamp` → `GoogleProtobuf_Timestamp`) |
| `Timestamp`, `Duration` | `as_time()`/`from_time()` ↔ `time.Time`, `as_duration()`/`from_duration()` ↔ `time.Duration` (saturating, like protobuf-go) |
| unknown fields | preserved in `pb_unknown []u8`, re-emitted on encode — older schemas forward newer data losslessly; a known field sent with the wrong wire type is kept there too, as protobuf-go does |
| merging | `m.merge_from(buf)!` decodes into an existing value with protobuf's merge rules: scalars overwrite, repeated fields append, messages merge |
| `Any` | when `google/protobuf/any.proto` is imported, every message gets `m.to_any()` and `T.from_any(any)!`; JSON does canonical `@type` expansion (fields spread for normal messages, `value`-wrapped for WKTs) via a resolver generated over the fileset — no runtime type registry |
| `[deprecated = true]` | field carries V's `@[deprecated]` attribute — the compiler warns on cross-module use |
| `service`/`rpc` | with `-grpc`: a `<Service>Client` (unary and buffered-streaming methods over `grpc.Client`) plus a `<Service>Handler` interface and a dispatch struct for `grpc.ConnectServer` and `grpc.GrpcServer` |

Canonical JSON (with `-json`) follows the protojson spec: lowerCamel names
(or an explicit `[json_name = "..."]` override; the original proto name is
also accepted on parse), 64-bit ints as strings, bytes as base64, enums by
name, defaults omitted except presence fields, and the WKT special forms —
RFC 3339 timestamps, `"1.5s"` durations, unwrapped wrappers, `Struct` as
plain JSON, camelCase field masks.

Known edges, stated plainly: `map<bool, …>` is stored as `map[int]V` (V
maps cannot key on bool; the wire and JSON forms are still bool); an `Any`
whose `type_url` names a type outside the generated fileset has no JSON
form, so `json()` and `from_json()` return an error for it (binary encode
and decode are unaffected); unknown *JSON* keys are ignored on parse; V's
`==` includes `pb_unknown`; a back-edge through a singular message field
is boxed as `?&T`.

Limits, all returned as errors: binary decode stops at 100 levels of
nesting (`protobuf.max_decode_depth`, the C++ and upb default); JSON input
and output stop at 1000 levels (`protobuf.json_max_depth`) and `Any` inside
`Any` at 100; a string field must be valid UTF-8 on decode, as proto3
requires. JSON parsing is strict where protojson is: duplicate keys,
integers that do not fit the field, and malformed timestamps, durations
and field masks are rejected.

## How it's validated

- **protoc byte oracle** ([interop/run.sh](interop/run.sh)): generated
  code encodes fuzzed messages over every feature; protoc decodes and
  re-encodes them; the bytes must match exactly, both directions.
- **protojson oracle**: Go's protojson must accept every JSON document we
  emit (and decode it `proto.Equal` to the binary), and we must parse
  every document it emits back to byte-identical re-encodings.
- **Live service oracles** (in [grpc.v](https://github.com/we-be/grpc.v)'s
  CI): the generated client runs against a real grpc-go server over
  TLS/HTTP-2, and connect-go clients run against the generated Connect
  server in both codecs.
- **Official conformance suite** ([conformance/](conformance/)): a
  [weekly workflow](.github/workflows/conformance.yml) builds Google's
  runner and re-checks the result.
- **Adversarial inputs** in `v test .`: random and mutated buffers through
  the runtime `Decoder`; bit-flipped, truncated and spliced encodings
  through a generated decoder; and one case each for deep nesting,
  repeated merges, mistyped fields and invalid UTF-8 — decode errors or
  succeeds, never panics.

```sh
v test .                # unit + fuzz
interop/run.sh          # protoc + protojson oracles, 300 messages
interop/run.sh 2000 7   # more messages, different seed
```

## The wire layer

The runtime under the generated code is small and policy-free — field
helpers write tag + value unconditionally, zero-elision is the generated
code's decision. You can target it by hand; generated code has this shape,
plus a nesting limit:

```v
import protobuf

struct Person {
mut:
	name string
	id   int
}

fn (p Person) encode() []u8 {
	mut e := protobuf.Encoder{}
	if p.name != '' {
		e.write_string_field(1, p.name)
	}
	if p.id != 0 {
		e.write_int32_field(2, p.id)
	}
	return e.buf
}

fn Person.decode(buf []u8) !Person {
	mut p := Person{}
	mut d := protobuf.Decoder{
		buf: buf
	}
	for d.more() {
		field, wt := d.read_tag()!
		if field == 1 && wt == .len_delim {
			p.name = d.read_string()!
		} else if field == 2 && wt == .varint {
			p.id = d.read_int32()!
		} else {
			d.skip(wt)!
		}
	}
	return p
}
```

Decoding is defensive throughout: truncated or overlong varints, field
number 0, group wire types, length prefixes past the buffer end and
invalid UTF-8 in `read_string` are errors, never panics. The reader does
not check that a tag's wire type suits the read you call, so check `wt`
as above. Public `read_bytes` copies, so decoded messages never alias the
input; sub-decoding borrows views internally.

## Example app

[examples/addressbook](examples/addressbook) — the protobuf tutorial app
as a V CLI whose data file protoc reads natively:

```sh
cd examples/addressbook
v run . add "Ada Lovelace" --email ada@analytical.uk --mobile +44-555-0100
v run . list
protoc --decode=tutorial.AddressBook addressbook.proto < addressbook.bin
```

For a full service built on this stack — vlang/leveldb storage behind a
Connect API, everything between generated — see
[grpc.v's kvd example](https://github.com/we-be/grpc.v/tree/main/examples/kvd).

## License

MIT
