module gen

import os

const demo_src = '
syntax = "proto3";

package demo;

enum PersonKind {
	PERSON_KIND_UNSPECIFIED = 0;
	PERSON_KIND_USER = 1;
	PERSON_KIND_ADMIN = 2;
}

message Person {
	string name = 1;
	int32 id = 2;
	repeated int32 scores = 3;
	repeated string tags = 4;
	bytes data = 5;
	double ratio = 6;
	PersonKind kind = 7;
	optional int32 opt_rank = 8;
	Address home = 9;
	repeated Address addrs = 10;
	repeated int32 unpacked = 11 [packed = false];
	sint64 delta = 12;
	fixed32 checksum = 13;
	map<string, int32> attrs = 14;
	map<int32, Address> places = 15;
	map<uint64, PersonKind> kinds = 16;
	map<string, bool> flags = 17;

	oneof contact {
		string handle = 18;
		Address extra = 19;
		int32 ext = 20;
	}

	message Address {
		string street = 1;
		int32 zip = 2;
	}
}
'

const harness_src = "
fn main() {
	p := Person{
		name:     'Ada 🚀'
		id:       -42
		scores:   [1, -1, 2147483647]
		tags:     ['a', '']
		data:     [u8(0), 255]
		ratio:    1.5
		kind:     .person_kind_admin
		opt_rank: 0
		home:     Person_Address{
			street: 'x'
		}
		addrs:    [Person_Address{
			street: 'y'
		}, Person_Address{}]
		unpacked: [7, 8]
		delta:    -123456789
		checksum: 42
		attrs:    {
			'x': 1
			'':  0
		}
		places:   {
			3:  Person_Address{
				street: 'p'
			}
			-2: Person_Address{}
		}
		kinds:    {
			u64(5): PersonKind.person_kind_user
			u64(9): PersonKind.person_kind_unspecified
		}
		flags:    {
			't': true
			'f': false
		}
		// zero-valued arm: oneof presence must survive the roundtrip
		contact:  Person_Handle{}
	}
	enc := p.encode()
	q := Person.decode(enc) or { panic(err) }
	assert q == p
	// re-encode must be byte-identical
	assert q.encode() == enc
	// insertion order must not leak into the encoding: same entries,
	// reversed insertion, identical bytes
	mut p2 := p
	p2.attrs = {
		'':  0
		'x': 1
	}
	assert p2.encode() == enc
	// empty message: absent optional stays none, absent submessage stays none
	r := Person.decode(Person{}.encode()) or { panic(err) }
	assert r == Person{}
	assert r.opt_rank == none
	assert r.home == none
	assert r.attrs.len == 0
	assert r.contact == none
	// concatenated messages merge, so the last oneof arm on the wire wins
	mut p3 := Person{
		contact: Person_Extra{
			value: Person_Address{
				street: 's'
			}
		}
	}
	mut wire := p3.encode()
	wire << Person{
		contact: Person_Ext{
			value: 7
		}
	}.encode()
	q3 := Person.decode(wire) or { panic(err) }
	if c := q3.contact {
		assert c is Person_Ext
	} else {
		panic('oneof arm lost in merge')
	}
	println('ROUNDTRIP OK')
}
"

fn test_generate_structure() ! {
	f := parse(demo_src)!
	code := generate(f, GenOpts{ module_name: 'demopb' })!
	assert code.contains('module demopb')
	assert code.contains('pub enum PersonKind {')
	assert code.contains('person_kind_admin = 2')
	assert code.contains('pub struct Person {')
	assert code.contains('pub struct Person_Address {')
	assert code.contains('pub fn (m &Person) encode() []u8 {')
	assert code.contains('pub fn Person.decode(buf []u8) !Person {')
	assert code.contains('opt_rank ?int')
	assert code.contains('home ?Person_Address')
	assert code.contains('addrs []Person_Address')
	assert code.contains('delta i64')
	assert code.contains('checksum u32')
	assert code.contains('attrs map[string]int')
	assert code.contains('places map[int]Person_Address')
	assert code.contains('kinds map[u64]PersonKind')
	assert code.contains('flags map[string]bool')
	assert code.contains('pub struct Person_Handle {')
	assert code.contains('pub type Person_Contact = Person_Handle | Person_Extra | Person_Ext')
	assert code.contains('contact ?Person_Contact')
}

fn test_reserved_type_names_mangled() ! {
	// a message whose V name would collide with a builtin type (Error) is
	// renamed with a trailing underscore so the code compiles; the wire
	// type_url still uses the proto name.
	f := parse('syntax = "proto3";
message Error { int32 code = 1; }
message Wrap { Error err = 1; }')!
	code := generate(f, GenOpts{})!
	assert code.contains('pub struct Error_ {')
	assert code.contains('pub fn Error_.decode(buf []u8) !Error_ {')
	assert code.contains('err ?Error_')
	assert !code.contains('pub struct Error {')
}

fn test_generated_roundtrip() ! {
	f := parse(demo_src)!
	code := generate(f, GenOpts{})!
	dir := os.join_path(os.temp_dir(), 'vpbgen_e2e_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'demo_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), harness_src)!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('ROUNDTRIP OK'), res.output
}

fn expect_gen_error(src string, want string) {
	f := parse(src) or {
		assert false, 'parse failed: ${err.msg()}'
		return
	}
	generate(f, GenOpts{}) or {
		assert err.msg().contains(want), 'got: ${err.msg()}'
		return
	}
	assert false, 'expected generate error containing "${want}"'
}

fn test_unknown_field_preservation_e2e() ! {
	f := parse('syntax = "proto3";
message Narrow {
	int32 keep = 1;
}
message Wide {
	int32 keep = 1;
	string extra_s = 2;
	repeated int32 extra_rp = 3;
	Narrow extra_m = 4;
	fixed64 extra_f = 5;
}
message Hollow {}')!
	code := generate(f, GenOpts{})!
	dir := os.join_path(os.temp_dir(), 'vpbgen_unknown_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'u_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), "fn main() {
	w := Wide{
		keep:     7
		extra_s:  'kept'
		extra_rp: [1, 2, 3]
		extra_m:  Narrow{
			keep: 9
		}
		extra_f:  u64(0xDEADBEEF)
	}
	enc := w.encode()
	// narrow decode keeps what it knows and preserves the rest
	n := Narrow.decode(enc) or { panic(err) }
	assert n.keep == 7
	assert n.pb_unknown.len > 0
	w2 := Wide.decode(n.encode()) or { panic(err) }
	assert w2 == w
	// a zero-field message must carry the whole payload byte-exactly
	h := Hollow.decode(enc) or { panic(err) }
	assert h.encode() == enc
	w3 := Wide.decode(h.encode()) or { panic(err) }
	assert w3 == w
	// no unknowns in a same-schema roundtrip
	assert Wide.decode(enc) or { panic(err) }.pb_unknown.len == 0
	println('UNKNOWN OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('UNKNOWN OK'), res.output
}

fn test_qualified_and_custom_option_codegen_e2e() ! {
	// leading-dot + qualified types with custom options must not just
	// parse — they must resolve and generate working code
	f := parse('syntax = "proto3";
package demo;
message Inner { int32 v = 1; }
message Outer {
	.demo.Inner a = 1 [(google.api.field_behavior) = REQUIRED];
	demo.Inner b = 2;
}')!
	code := generate(f, GenOpts{})!
	assert code.contains('a ?Inner')
	assert code.contains('b ?Inner')
	dir := os.join_path(os.temp_dir(), 'vpbgen_qual_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'q_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), "fn main() {
	o := Outer{
		a: Inner{ v: 7 }
		b: Inner{ v: 9 }
	}
	q := Outer.decode(o.encode()) or { panic(err) }
	assert q == o
	println('QUAL OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('QUAL OK'), res.output
}

fn test_map_bool_key_e2e() ! {
	// map<bool,V> has no V map-key type, so it is stored as map[int]V
	// (0=false, 1=true) yet stays true to bool on the wire and in JSON.
	f := parse('syntax = "proto3";
message Nested { int32 v = 1; }
message Rec {
	map<bool, int32> flags = 1;
	map<bool, string> names = 2;
	map<bool, Nested> nodes = 3;
}')!
	code := generate(f, GenOpts{ json: true })!
	assert code.contains('flags map[int]int')
	assert code.contains('names map[int]string')
	assert code.contains('nodes map[int]Nested')
	dir := os.join_path(os.temp_dir(), 'vpbgen_boolmap_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'b_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), 'fn main() {
	m := Rec{
		flags: {
			0: 10
			1: 20
		}
		names: {
			1: \'yes\'
		}
		nodes: {
			0: Nested{
				v: 5
			}
		}
	}
	// wire roundtrip, deterministic (false entry precedes true)
	enc := m.encode()
	m2 := Rec.decode(enc) or { panic(err) }
	assert m2 == m
	assert m2.encode() == enc
	// JSON roundtrip with canonical bool keys
	js := m.json() or { panic(err) }
	assert js.contains(\'"false"\') && js.contains(\'"true"\'), js
	m3 := Rec.from_json(js) or { panic(err) }
	assert m3 == m
	println(\'BOOLMAP OK\')
}')!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('BOOLMAP OK'), res.output
}

fn test_deprecated_field_annotation() ! {
	f := parse('syntax = "proto3"; message M {
	int32 keep = 1;
	int32 old = 2 [deprecated = true];
	repeated string old_list = 3 [deprecated = true];
}')!
	code := generate(f, GenOpts{})!
	assert code.contains('old int @[deprecated]')
	assert code.contains('old_list []string @[deprecated]')
	// non-deprecated fields stay clean
	assert code.contains('keep int\n') || code.contains('\tkeep int\n')
	assert !code.contains('keep int @[deprecated]')
}

fn test_allow_alias_enum() ! {
	f := parse('syntax = "proto3";
enum Kind {
	option allow_alias = true;
	KIND_UNKNOWN = 0;
	KIND_A = 1;
	KIND_ALPHA = 1;
	KIND_B = 2;
}
message Holder { Kind k = 1; }')!
	code := generate(f, GenOpts{ json: true })!
	// only the first name per number becomes a V enum member (distinct values)
	assert code.contains('kind_a = 1')
	assert !code.contains('kind_alpha = 1')
	// but every alias name still parses back from JSON
	assert code.contains("'KIND_ALPHA'")
}

fn test_field_name_mangling_e2e() ! {
	// uppercase and leading-underscore proto names must become valid V
	// identifiers, used consistently across encode/decode/json
	f := parse('syntax = "proto3";
message Rec {
	int32 fieldName7 = 1;
	int32 FieldName8 = 2;
	int32 _leading = 3;
	int32 __two = 4;
}')!
	code := generate(f, GenOpts{ json: true })!
	assert code.contains('fieldname7 int')
	assert code.contains('fieldname8 int')
	assert code.contains('leading int')
	assert code.contains('two int')
	dir := os.join_path(os.temp_dir(), 'vpbgen_mangle_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'm_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), "fn main() {
	r := Rec{
		fieldname7: 7
		fieldname8: 8
		leading:    3
		two:        4
	}
	r2 := Rec.decode(r.encode()) or { panic(err) }
	assert r2 == r
	// JSON emit and parse must agree (they derive keys from the proto name)
	back := Rec.from_json(r.json() or { panic(err) }) or { panic(err) }
	assert back == r
	println('MANGLE OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('MANGLE OK'), res.output
}

fn test_optional_bindings_e2e() ! {
	// an optional field is read through `if x := m.x {`: a bool or fixed-width
	// size never reads x (an unused variable is an error under -prod), and a
	// field named like a local of the generated function redefined it
	f := parse('syntax = "proto3";
message Sub {
	int32 v = 1;
}
enum Kind {
	KIND_UNSPECIFIED = 0;
	KIND_A = 1;
}
message Opt {
	optional bool on = 1;
	optional fixed32 f32 = 2;
	optional sfixed64 s64 = 3;
	optional double d = 4;
	optional float fl = 5;
	optional int32 n = 6;
	optional string e = 7;
	optional Sub m = 8;
	optional Kind o = 9;
	optional int64 depth = 10;
	optional uint32 pb_sz = 11;
	optional bytes protobuf = 12;
}')!
	code := generate(f, GenOpts{ json: true })!
	assert code.contains('if _ := m.on {')
	assert code.contains('if n_opt := m.n {')
	dir := os.join_path(os.temp_dir(), 'vpbgen_optbind_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'm_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), "fn main() {
	r := Opt{
		on:       true
		f32:      7
		s64:      -8
		d:        1.5
		fl:       2.5
		n:        6
		e:        'e'
		m:        Sub{
			v: 8
		}
		o:        Kind.kind_a
		depth:    10
		pb_sz:    11
		protobuf: [u8(12)]
	}
	b := r.encode()
	assert b.len == r.encoded_size()
	r2 := Opt.decode(b) or { panic(err) }
	assert r2 == r
	back := Opt.from_json(r.json() or { panic(err) }) or { panic(err) }
	assert back == r
	println('OPTBIND OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('OPTBIND OK'), res.output
	assert !res.output.contains('unused variable'), res.output
	prod := os.exec([vexe, '-prod', '-check', dir])
	assert prod.exit_code == 0, prod.output
}

fn test_gen_errors() {
	expect_gen_error('syntax = "proto3"; message M { Unknown u = 1; }', 'unknown type')
	expect_gen_error('syntax = "proto3"; enum E { A = 0; B = 0; }', 'allow_alias')
	expect_gen_error('syntax = "proto3"; service S { rpc M (A) returns (B); } message A { int32 x = 1; }',
		'unknown type')
	expect_gen_error('syntax = "proto3"; service S { rpc M (A) returns (E); } message A { int32 x = 1; } enum E { Z = 0; }',
		'must be a message')
	expect_gen_error('syntax = "proto3"; message M { int32 pb_unknown = 1; }', 'reserved')
}

fn test_repeated_self_reference_is_fine() ! {
	f := parse('syntax = "proto3"; message Node { int32 val = 1; repeated Node children = 2; }')!
	code := generate(f, GenOpts{})!
	assert code.contains('children []Node')
}

fn test_map_self_reference_is_fine() ! {
	f := parse('syntax = "proto3"; message Node { int32 val = 1; map<string, Node> kids = 2; }')!
	code := generate(f, GenOpts{})!
	assert code.contains('kids map[string]Node')
}

fn test_recursive_message_e2e() ! {
	// direct self-recursion (Node.next) and a mutual cycle (Branch<->Leaf).
	// the back-edge singular field is boxed as ?&T and a value == is generated.
	f := parse('syntax = "proto3";
message Node {
	int32 val = 1;
	Node next = 2;
}
message Branch {
	Leaf leaf = 1;
}
message Leaf {
	int32 v = 1;
	Branch back = 2;
}')!
	code := generate(f, GenOpts{ json: true })!
	assert code.contains('next ?&Node') // self-cycle back-edge boxed
	assert code.contains('leaf ?Leaf') // inline, not the back-edge
	assert code.contains('back ?&Branch') // mutual-cycle back-edge boxed
	assert code.contains('fn (a Node) == (b Node) bool')
	assert code.contains('fn (a Leaf) == (b Leaf) bool')
	dir := os.join_path(os.temp_dir(), 'vpbgen_rec_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'r_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), "fn main() {
	list := Node{
		val:  1
		next: &Node{
			val:  2
			next: &Node{
				val: 3
			}
		}
	}
	enc := list.encode()
	got := Node.decode(enc) or { panic(err) }
	// value equality across independent heap allocations, not pointer identity
	assert got == list
	assert got.encode() == enc
	assert got.next != none
	// JSON roundtrip through the recursion
	js := list.json() or { panic(err) }
	back := Node.from_json(js) or { panic(err) }
	assert back == list
	// differing deep content compares unequal
	other := Node{
		val:  1
		next: &Node{
			val: 99
		}
	}
	assert other != list
	println('REC OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('REC OK'), res.output
}

// V lays sum types out inline, so a recursive oneof arm holds its value
// as &T; prove the boxed arm round-trips end-to-end
fn test_oneof_self_reference_e2e() ! {
	f :=
		parse('syntax = "proto3"; message Node { int32 val = 1; oneof next { Node child = 2; bool stop = 3; } }')!
	code := generate(f, GenOpts{})!
	dir := os.join_path(os.temp_dir(), 'vpbgen_oneof_rec_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'node_pb.v'), code)!
	// `module main` matters: V drops a custom == across files that disagree on
	// declaring their module, and the boxed arm needs Node's value ==
	os.write_file(os.join_path(dir, 'main.v'), "module main

fn main() {
	n := Node{
		val:  1
		next: Node_Child{
			value: &Node{
				val:  2
				next: Node_Stop{
					value: false
				}
			}
		}
	}
	q := Node.decode(n.encode()) or { panic(err) }
	assert q == n
	println('REC OK')
}")!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('REC OK'), res.output
}

fn assert_type_collision_rejected(src string) {
	f := parse(src) or { panic(err) }
	if _ := generate(f, GenOpts{}) {
		assert false, 'colliding generated type names were accepted'
	}
}

fn test_flattened_type_collision() {
	assert_type_collision_rejected('syntax = "proto3"; message A { message B {} } message A_B {}')
}

fn test_oneof_wrapper_type_collision() {
	assert_type_collision_rejected('syntax = "proto3"; message M { enum Status { S0 = 0; } oneof r { Status status = 1; int32 n = 2; } }')
}

fn test_oneof_sum_type_collision() {
	assert_type_collision_rejected('syntax = "proto3"; message M { message R {} oneof r { int32 n = 1; string s = 2; } }')
}

fn run_schema(name string, src string, main_src string, flags []string) !os.Result {
	f := parse(src)!
	code := generate(f, GenOpts{ json: true })!
	dir := os.join_path(os.temp_dir(), 'vpbgen_names_${name}_${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'schema_pb.v'), code)!
	os.write_file(os.join_path(dir, 'main.v'), main_src)!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	mut args := [vexe]
	args << flags
	args << ['run', dir]
	return os.exec(args)
}

fn test_lowercase_message_type() ! {
	res := run_schema('lower', 'syntax = "proto3"; message foo { int32 a = 1; }', 'fn main() { m := Foo{a: 7}; assert Foo.decode(m.encode()) or {panic(err)} == m }', [])!
	assert res.exit_code == 0, res.output
}

fn test_c_message_type() ! {
	res := run_schema('c', 'syntax = "proto3"; message C { int32 a = 1; }', 'fn main() { m := C_{a: 7}; assert C_.decode(m.encode()) or {panic(err)} == m; assert C_.from_json(m.json() or {panic(err)}) or {panic(err)} == m }', [])!
	assert res.exit_code == 0, res.output
}

fn test_capitalized_type_collision() {
	assert_type_collision_rejected('syntax = "proto3"; message foo {} message Foo {}')
}

// generated wire code against hostile and edge-case input: one harness
// binary, built on first use, runs one check per failure mode
const wire_src = 'syntax = "proto3";
message Node {
	Node next = 1;
}
message Inner {
	string name = 1;
	int32 num = 2;
}
message Wire {
	int32 a = 1;
	string role = 2;
	Inner sub = 3;
	map<int32, int32> mi = 4;
	map<string, Inner> mn = 5;
	repeated int32 rp = 6;
	float f = 7;
	double d = 8;
	sint32 s = 9;
	sfixed32 x = 10;
	oneof pick {
		Inner arm = 11;
		int32 alt = 12;
	}
	repeated Inner items = 13;
	repeated string names = 14;
}'

const wire_main = "module main

import math
import os
import time
import protobuf

// n nested Node.next wrappers around inner
fn chain(n int, inner []u8) []u8 {
	mut lens := []int{len: n + 1}
	lens[0] = inner.len
	for i in 0 .. n {
		lens[i + 1] = 1 + protobuf.varint_len(u64(lens[i])) + lens[i]
	}
	mut e := protobuf.Encoder{}
	for i := n - 1; i >= 0; i-- {
		e.write_tag(1, .len_delim)
		e.write_varint(u64(lens[i]))
	}
	e.write_raw(inner)
	return e.buf
}

fn times(b []u8, n int) []u8 {
	mut out := []u8{cap: b.len * n}
	for _ in 0 .. n {
		out << b
	}
	return out
}

fn main() {
	match os.args[1] {
		'depth' {
			Node.decode(chain(100, []u8{})) or { panic(err) }
			if _ := Node.decode(chain(100000, []u8{})) {
				panic('unbounded nesting decoded')
			}
		}
		'copies' {
			mut leaf := protobuf.Encoder{}
			leaf.write_bytes_field(3, []u8{len: 1 << 20})
			b := chain(100, leaf.buf)
			before := u64(gc_heap_usage().total_bytes)
			Node.decode(b) or { panic(err) }
			assert u64(gc_heap_usage().total_bytes) - before < 8 << 20
		}
		'merge' {
			// every occurrence carries an unknown field, so the merged value grows
			sw := time.new_stopwatch()
			w := Wire.decode(times([u8(0x1a), 0x02, 0x18, 0x01], 16000)) or { panic(err) }
			o := Wire.decode(times([u8(0x5a), 0x02, 0x18, 0x01], 16000)) or { panic(err) }
			assert sw.elapsed().milliseconds() < 500
			sub := w.sub or { panic('sub lost') }
			assert sub.pb_unknown.len == 32000
			arm := o.pick or { panic('arm lost') }
			assert arm is Wire_Arm && arm.value.pb_unknown.len == 32000
		}
		'wiretype' {
			// a known number with the wrong wire type is an unknown field, as in
			// protobuf-go and protoc: int32 as LEN, message as VARINT, packable
			// repeated as FIXED32
			for b in [[u8(0x0a), 0x04, 0x12, 0x02, 0x41, 0x42], [u8(0x18), 0x00],
				[u8(0x35), 0x01, 0x00, 0x00, 0x00]] {
				w := Wire.decode(b) or { panic(err) }
				assert w.pb_unknown == b && w.encode() == b
			}
			// in a map entry the mistyped key is skipped, leaving key 0
			m := Wire.decode([u8(0x22), 0x06, 0x0a, 0x02, 0x08, 0x05, 0x10, 0x07]) or {
				panic(err)
			}
			assert m.mi.len == 1 && m.mi[0] == 7
		}
		'negzero' {
			w := Wire{
				f: math.f32_from_bits(0x80000000)
				d: math.f64_from_bits(u64(1) << 63)
			}
			want := [u8(0x3d), 0x00, 0x00, 0x00, 0x80, 0x41, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
				0x00, 0x80]
			assert w.encode() == want
			assert (Wire.decode(want) or { panic(err) }).encode() == want
		}
		'mapmerge' {
			// one entry: key '', then value {name: 'a'}, then value {num: 5}
			w := Wire.decode([u8(0x2a), 0x0b, 0x0a, 0x00, 0x12, 0x03, 0x0a, 0x01, 0x61, 0x12,
				0x02, 0x10, 0x05]) or { panic(err) }
			assert w.mn[''] == Inner{
				name: 'a'
				num:  5
			}
		}
		'encode' {
			mut n := &Node{}
			for _ in 0 .. 16000 {
				n = &Node{
					next: n
				}
			}
			sw := time.new_stopwatch()
			out := n.encode()
			assert sw.elapsed().milliseconds() < 500
			assert out == chain(16000, []u8{})
		}
		'int32range' {
			// the writers keep the low 32 bits, so presence must look at those
			big := int(i64(1) << 32)
			for w in [Wire{
				a: big
			}, Wire{
				s: big
			}, Wire{
				x: big
			}] {
				assert w.encode().len == 0 && w.encoded_size() == 0
			}
		}
		'runs' {
			// a run of elements is reserved in one go; a later run still appends
			item := [u8(0x6a), 0x02, 0x10, 0x05]
			mut b := times(item, 1000)
			b << times([u8(0x72), 0x01, 0x61], 3)
			b << times(item, 2)
			w := Wire.decode(b) or { panic(err) }
			assert w.items.len == 1002 && w.items[1001].num == 5 && w.items.cap <= 2000
			assert w.names == ['a', 'a', 'a']
			// the count stops at an element that does not fit, and decode reports it
			mut bad := times(item, 3)
			bad << [u8(0x6a), 0x7f]
			if _ := Wire.decode(bad) {
				panic('truncated element decoded')
			}
		}
		'mapkey' {
			// a string map key is read as a view of the input, so the map must
			// hold its own copy
			mut b := [u8(0x2a), 0x07, 0x0a, 0x03, 0x6b, 0x65, 0x79, 0x12, 0x00]
			w := Wire.decode(b) or { panic(err) }
			for i in 0 .. b.len {
				b[i] = 0xff
			}
			assert w.mn.keys() == ['key']
		}
		'mutants' {
			// a bit-flipped, truncated or spliced encoding is an error or a value
			// whose encoding decodes back to itself: never a panic
			base := Wire{
				a:    7
				role: 'admin'
				sub:  Inner{
					name: 'in'
					num:  3
				}
				mi:   {
					1: 2
					3: 4
				}
				mn:   {
					'k': Inner{
						name: 'v'
					}
				}
				rp:   [1, 2, 300]
				f:    1.5
				d:    2.5
				s:    -4
				x:    9
				pick: Wire_Arm{
					value: Inner{
						name: 'arm'
					}
				}
				items: [Inner{
					name: 'i'
				}, Inner{
					num: 2
				}]
				names: ['x', 'y']
			}.encode()
			mut seed := u64(0x9E3779B97F4A7C15)
			mut decoded := 0
			for _ in 0 .. 30000 {
				seed ^= seed << 13
				seed ^= seed >> 7
				seed ^= seed << 17
				at := int((seed >> 8) % u64(base.len))
				mut b := base[..at].clone()
				match seed % 3 {
					0 {
						b << base[at..]
						b[at] ^= u8(1) << ((seed >> 40) % 8)
					}
					1 {}
					else {
						b << base[int((seed >> 24) % u64(base.len))..]
					}
				}
				w := Wire.decode(b) or { continue }
				once := w.encode()
				again := Wire.decode(once) or { panic(err) }
				assert again.encode() == once
				decoded++
			}
			assert decoded > 1000
		}
		else {
			panic('unknown check')
		}
	}
	println('OK')
}
"

const wire_dir = os.join_path(os.temp_dir(), 'vpbgen_wire_${os.getpid()}')

fn wire_check(name string) {
	bin := os.join_path(wire_dir, 'wire')
	if !os.exists(bin) {
		os.mkdir_all(wire_dir) or { panic(err) }
		code := generate(parse(wire_src) or { panic(err) }, GenOpts{}) or { panic(err) }
		os.write_file(os.join_path(wire_dir, 'w_pb.v'), code) or { panic(err) }
		os.write_file(os.join_path(wire_dir, 'main.v'), wire_main) or { panic(err) }
		vexe := os.getenv_opt('VEXE') or { 'v' }
		res := os.exec([vexe, '-o', bin, wire_dir])
		assert res.exit_code == 0, res.output
	}
	res := os.exec([bin, name])
	assert res.exit_code == 0 && res.output.contains('OK'), '${name}: ${res.output}'
}

fn testsuite_end() {
	os.rmdir_all(wire_dir) or {}
}

fn test_deep_nesting_is_an_error_not_a_stack_overflow() {
	wire_check('depth')
}

fn test_nested_payload_is_not_copied_per_level() {
	wire_check('copies')
}

fn test_repeated_message_occurrences_merge_in_linear_time() {
	wire_check('merge')
}

fn test_mistyped_known_field_is_kept_unknown() {
	wire_check('wiretype')
}

fn test_negative_zero_float_is_encoded() {
	wire_check('negzero')
}

fn test_map_entry_message_value_merges() {
	wire_check('mapmerge')
}

fn test_deep_chain_encodes_in_linear_time() {
	wire_check('encode')
}

fn test_int32_with_zero_low_bits_is_the_default() {
	wire_check('int32range')
}

fn test_repeated_run_is_reserved_once() {
	wire_check('runs')
}

fn test_map_key_does_not_alias_the_input() {
	wire_check('mapkey')
}

fn test_mutated_encodings_error_or_reencode_stably() {
	wire_check('mutants')
}

fn test_constant_size_map_keys_prod() ! {
	f := parse('syntax = "proto3";
message Child { int32 n = 1; }
message Maps {
	map<bool, int32> flags = 1;
	map<fixed32, string> names = 2;
	map<sfixed32, int32> signed32 = 3;
	map<fixed64, int32> unsigned64 = 4;
	map<sfixed64, bool> signed64 = 5;
	map<bool, Child> children = 6;
}')!
	mut failures := []string{}
	for json in [false, true] {
		dir := os.join_path(os.temp_dir(), 'vpbgen_map_keys_${json}_${os.getpid()}')
		os.mkdir_all(dir)!
		defer { os.rmdir_all(dir) or {} }
		os.write_file(os.join_path(dir, 'maps_pb.v'), generate(f, GenOpts{ json: json })!)!
		json_check := if json {
			'assert (Maps.from_json(m.json() or { panic(err) }) or { panic(err) }).encode() == b'
		} else {
			''
		}
		os.write_file(os.join_path(dir, 'main.v'), 'fn main() {
	m := Maps{
		flags: {1: 7}
		names: {u32(5): "x"}
		signed32: {-3: 8}
		unsigned64: {u64(9): 4}
		signed64: {i64(-5): true}
		children: {0: Child{n: 2}}
	}
	b := m.encode()
	assert m.encoded_size() == b.len
	assert (Maps.decode(b) or { panic(err) }).encode() == b
	${json_check}
}')!
		vexe := os.getenv_opt('VEXE') or { 'v' }
		res := os.exec([vexe, '-prod', 'run', dir])
		if res.exit_code != 0 {
			failures << 'json=${json}: ${res.output}'
		}
	}
	assert failures.len == 0, failures.join('\n')
}

fn check_single_arm_oneof(name string, schema string, body string, json_body string) ! {
	f := parse('syntax = "proto3"; ${schema}')!
	mut failures := []string{}
	for json in [false, true] {
		dir := os.join_path(os.temp_dir(), 'vpbgen_one_arm_${name}_${json}_${os.getpid()}')
		os.mkdir_all(dir)!
		defer { os.rmdir_all(dir) or {} }
		os.write_file(os.join_path(dir, 'oneof_pb.v'), generate(f, GenOpts{ json: json })!)!
		json_check := if json { json_body } else { '' }
		os.write_file(os.join_path(dir, 'main.v'), 'fn main() {\n${body}\n${json_check}\n}')!
		vexe := os.getenv_opt('VEXE') or { 'v' }
		res := os.exec([vexe, 'run', dir])
		if res.exit_code != 0 {
			failures << 'json=${json}: ${res.output}'
		}
	}
	assert failures.len == 0, failures.join('\n')
}

fn test_single_scalar_arm_roundtrip() ! {
	check_single_arm_oneof('scalar', 'message Scalar { oneof r { int32 a = 1; } }', '
	m := Scalar{r: Scalar_A{value: 7}}
	z := Scalar{r: Scalar_A{value: 0}}
	assert (Scalar.decode(m.encode()) or { panic(err) }) == m
	assert (Scalar.decode(z.encode()) or { panic(err) }).r != none
	assert m.encoded_size() == m.encode().len
	assert Scalar{}.encode().len == 0
	', '
	assert (Scalar.from_json(m.json() or { panic(err) }) or { panic(err) }) == m
	assert (Scalar.from_json_value(z.json_value() or { panic(err) }) or { panic(err) }).r != none
	assert (Scalar.from_json("{}") or { panic(err) }).r == none
	')!
}

fn test_single_string_arm_roundtrip() ! {
	check_single_arm_oneof('string', 'message Text { oneof r { string s = 1; } }', '
	m := Text{r: Text_S{value: "hi"}}
	z := Text{r: Text_S{value: ""}}
	assert (Text.decode(m.encode()) or { panic(err) }) == m
	assert (Text.decode(z.encode()) or { panic(err) }).r != none
	assert m.encoded_size() == m.encode().len
	', '
	assert (Text.from_json(m.json() or { panic(err) }) or { panic(err) }) == m
	assert (Text.from_json_value(z.json_value() or { panic(err) }) or { panic(err) }).r != none
	')!
}

fn test_single_message_arm_roundtrip_and_merge() ! {
	check_single_arm_oneof('message', 'message Payload { int32 a = 1; string b = 2; }
message Envelope { oneof r { Payload inner = 1; } }', '
	m := Envelope{r: Envelope_Inner{value: Payload{a: 5}}}
	n := Envelope{r: Envelope_Inner{value: Payload{b: "hi"}}}
	want := Envelope{r: Envelope_Inner{value: Payload{a: 5, b: "hi"}}}
	assert (Envelope.decode(m.encode()) or { panic(err) }) == m
	assert m.encoded_size() == m.encode().len
	mut merged := Envelope{}
	merged.merge_from(m.encode()) or { panic(err) }
	merged.merge_from(n.encode()) or { panic(err) }
	assert merged == want
	mut both := m.encode()
	both << n.encode()
	assert (Envelope.decode(both) or { panic(err) }) == want
	', '
	assert (Envelope.from_json(m.json() or { panic(err) }) or { panic(err) }) == m
	assert (Envelope.from_json_value(want.json_value() or { panic(err) }) or { panic(err) }) == want
	')!
}
