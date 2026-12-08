module gen

import os

fn test_protojson_e2e() ! {
	dir := os.join_path(os.temp_dir(), 'vpbgen_json_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, 'j.proto'), 'syntax = "proto3";
import "google/protobuf/timestamp.proto";
import "google/protobuf/duration.proto";
import "google/protobuf/wrappers.proto";
import "google/protobuf/struct.proto";
import "google/protobuf/field_mask.proto";

enum Mood {
	MOOD_UNSPECIFIED = 0;
	MOOD_HAPPY = 1;
	MOOD_GRUMPY = 2;
}

message Pet {
	string name = 1;
	int64 big = 2;
	uint64 ubig = 3;
	bytes blob = 4;
	double ratio = 5;
	float small_ratio = 6;
	Mood mood = 7;
	optional int32 opt_zero = 8;
	repeated string tags = 9;
	map<int32, string> named = 10;
	map<string, Pet> friends = 11;
	oneof pick {
		string s_arm = 12;
		int32 n_arm = 13;
	}
	google.protobuf.Timestamp born = 14;
	google.protobuf.Duration nap = 15;
	google.protobuf.Int64Value maybe_big = 16;
	google.protobuf.Struct meta = 17;
	google.protobuf.FieldMask mask = 18;
}')!
	fs := load(os.join_path(dir, 'j.proto'), LoadOpts{})!
	code := generate_set(fs, GenOpts{ json: true })!
	edir := os.join_path(dir, 'e2e')
	os.mkdir_all(edir)!
	os.write_file(os.join_path(edir, 'j_pb.v'), code)!
	os.write_file(os.join_path(edir, 'main.v'), 'import math

fn main() {
	p := Pet{
		name:        \'Rex\'
		big:         9007199254740993
		ubig:        18446744073709551615
		blob:        [u8(1), 2, 254]
		ratio:       -0.5
		small_ratio: 1.25
		mood:        .mood_grumpy
		opt_zero:    0
		tags:        [\'a\', \'b\']
		named:       {
			2: \'two\'
			1: \'one\'
		}
		friends:     {
			\'pal\': Pet{
				name: \'Fido\'
			}
		}
		pick:        Pet_SArm{
			value: \'\'
		}
		born:        GoogleProtobuf_Timestamp{
			seconds: 1700000000
			nanos:   21000000
		}
		nap:         GoogleProtobuf_Duration{
			seconds: -1
			nanos:   -500000000
		}
		maybe_big:   GoogleProtobuf_Int64Value{
			value: 42
		}
		meta:        GoogleProtobuf_Struct{
			fields: {
				\'k\': GoogleProtobuf_Value{
					kind: GoogleProtobuf_Value_ListValue{
						value: GoogleProtobuf_ListValue{
							values: [
								GoogleProtobuf_Value{
									kind: GoogleProtobuf_Value_NumberValue{
										value: 1.5
									}
								},
								GoogleProtobuf_Value{
									kind: GoogleProtobuf_Value_NullValue{}
								},
							]
						}
					}
				}
			}
		}
		mask:        GoogleProtobuf_FieldMask{
			paths: [\'user_name\', \'meta.sub_field\']
		}
	}
	j := p.json() or { panic(err) }
	// canonical spellings
	assert j.contains(\'"big":"9007199254740993"\'), j
	assert j.contains(\'"ubig":"18446744073709551615"\'), j
	assert j.contains(\'"mood":"MOOD_GRUMPY"\'), j
	assert j.contains(\'"optZero":0\'), j
	assert j.contains(\'"sArm":""\'), j
	assert j.contains(\'"born":"2023-11-14T22:13:20.021Z"\'), j
	assert j.contains(\'"nap":"-1.500s"\'), j
	assert j.contains(\'"maybeBig":"42"\'), j
	assert j.contains(\'"k":[1.5,null]\'), j
	assert j.contains(\'"mask":"userName,meta.subField"\'), j
	assert j.contains(\'"smallRatio":1.25\'), j
	// roundtrip equality
	q := Pet.from_json(j) or { panic(err) }
	// compare via canonical encoding: it is deterministic (maps key-sorted) and
	// byte-exact, and sidesteps V map == order-sensitivity on some targets
	assert q.encode() == p.encode(), \'roundtrip mismatch:\\n\${p}\\n\${q}\'
	// original names and numeric enums accepted
	r := Pet.from_json(\'{"opt_zero": 3, "mood": 1, "big": 12}\') or { panic(err) }
	assert r.opt_zero or { panic(\'absent\') } == 3
	assert r.mood == .mood_happy
	assert r.big == 12
	// null means absent, unknown keys ignored
	n := Pet.from_json(\'{"name": null, "nosuch": 1}\') or { panic(err) }
	assert n == Pet{}
	// non-finite floats
	inf := Pet{
		ratio: math.inf(1)
	}
	ij := inf.json() or { panic(err) }
	assert ij.contains(\'"ratio":"Infinity"\'), ij
	q2 := Pet.from_json(ij) or { panic(err) }
	assert math.is_inf(q2.ratio, 1)
	// defaults omitted: empty message is {}
	assert (Pet{}.json() or { panic(err) }) == \'{}\'
	println(\'JSON OK\')
}')!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', edir])
	assert res.exit_code == 0, res.output
	assert res.output.contains('JSON OK'), res.output
}

fn json_program(schema string, program string) ! {
	dir := os.join_path(os.temp_dir(), 'vpbgen_json_check_${os.getpid()}')
	defer { os.rmdir_all(dir) or {} }
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, 'j.proto'), 'syntax = "proto3";\n' + schema)!
	fs := load(os.join_path(dir, 'j.proto'), LoadOpts{})!
	os.write_file(os.join_path(dir, 'j_pb.v'), generate_set(fs, GenOpts{ json: true })!)!
	os.write_file(os.join_path(dir, 'main.v'), program)!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	// -nocache: on macOS, V's module cache (0.5.2 and 0.5.3) leaves a result
	// typedef out of one of these programs when it is built after the others
	res := os.exec([vexe, '-nocache', 'run', dir])
	assert res.exit_code == 0, res.output
}

fn test_json_map_key_ranges() ! {
	json_program('message M { map<int32,int32> si = 1; map<uint32,int32> ui = 2; }', 'fn main() {
	for s in [\'{"si":{"2147483648":1}}\', \'{"si":{"-2147483649":1}}\', \'{"ui":{"4294967296":1}}\'] {
		if _ := M.from_json(s) { assert false, s }
	}
}')!
}

fn test_json_bool_map_keys() ! {
	json_program('message M { map<bool,int32> flags = 1; }', 'fn main() {
	if _ := M.from_json(\'{"flags":{"other":1}}\') { assert false }
	m := M.from_json(\'{"flags":{"true":1,"false":2}}\') or { panic(err) }
	assert m.flags[1] == 1 && m.flags[0] == 2
}')!
}

fn test_json_enum_number_range() ! {
	json_program('enum Mood { ZERO = 0; } message M { Mood e = 1; }', 'fn main() {
	for s in [\'{"e":2147483648}\', \'{"e":-2147483649}\'] {
		if _ := M.from_json(s) { assert false, s }
	}
}')!
}

fn test_json_integer_map_spellings() ! {
	json_program('message M { map<int64,int32> keys = 1; int64 n = 2; }', 'fn main() {
	for s in [\'{"keys":{"1e2":1}}\', \'{"keys":{"1.0":1}}\', \'{"keys":{"1":1,"01":2}}\'] {
		if _ := M.from_json(s) { assert false, s }
	}
	m := M.from_json(\'{"keys":{"+1":1,"02":2},"n":"-0"}\') or { panic(err) }
	assert m.keys[1] == 1 && m.keys[2] == 2 && m.n == 0
}')!
}

fn test_json_value_requires_kind() ! {
	json_program('import "google/protobuf/struct.proto"; message M { google.protobuf.Value v = 1; }', 'fn main() {
	if _ := (M{v: GoogleProtobuf_Value{}}).json() { assert false }
}')!
}

fn test_json_duration_grammar() ! {
	json_program('import "google/protobuf/duration.proto"; message M { google.protobuf.Duration d = 1; }', 'fn main() {
	for s in [\'--1s\', \'1e5s\', \'1.5e0s\', \'1.-5s\', \'315576000001s\', \'1.1234567890s\'] {
		if _ := GoogleProtobuf_Duration.from_json(\'"\${s}"\') { assert false, s }
	}
}')!
}

fn test_json_duration_zero_fraction_roundtrip() ! {
	json_program('import "google/protobuf/duration.proto"; message M { google.protobuf.Duration d = 1; }', 'fn main() {
	for n in [1, 1000, 1000000, 50000000, -1, -1000000] {
		d := GoogleProtobuf_Duration{nanos: n}
		j := d.json() or { panic(err) }
		q := GoogleProtobuf_Duration.from_json(j) or { panic(err) }
		assert q == d
	}
}')!
}

fn test_json_nullvalue_emission() ! {
	json_program('import "google/protobuf/struct.proto"; message M { oneof choice { google.protobuf.NullValue nv = 1; int32 other = 2; } repeated google.protobuf.NullValue values = 3; }', 'fn main() {
	m := M{choice: M_Nv{}, values: [.null_value]}
	j := m.json() or { panic(err) }
	assert j == \'{"nv":null,"values":[null]}\'
}')!
}

fn test_json_nullvalue_input() ! {
	json_program('import "google/protobuf/struct.proto"; message M { oneof choice { google.protobuf.NullValue nv = 1; int32 other = 2; } repeated google.protobuf.NullValue values = 3; }', 'fn main() {
	m := M.from_json(\'{"nv":null,"values":[null,"NULL_VALUE",0]}\') or { panic(err) }
	assert m.choice != none && m.values.len == 3
}')!
}

fn test_json_any_corrupt_payload() ! {
	json_program('import "google/protobuf/any.proto"; message M { int32 n = 1; }', "fn main() {
	for name in ['M', 'Unknown'] {
		a := GoogleProtobuf_Any{type_url: 'type.googleapis.com/' + name, value: [u8(0x80)]}
		if _ := a.json() { assert false, name }
	}
}")!
}

fn test_json_any_output_depth_limit() ! {
	json_program('import "google/protobuf/any.proto"; message M {}', "fn main() {
	mut a := GoogleProtobuf_Any{}
	for _ in 0 .. 101 {
		a = GoogleProtobuf_Any{type_url: 'type.googleapis.com/google.protobuf.Any', value: a.encode()}
	}
	if _ := a.json() { assert false }
}")!
}

fn test_json_any_deep_binary_output_is_bounded() ! {
	json_program('import "google/protobuf/any.proto"; message M {}', "fn main() {
	mut a := GoogleProtobuf_Any{}
	for _ in 0 .. 5000 {
		a = GoogleProtobuf_Any{type_url: 'type.googleapis.com/google.protobuf.Any', value: a.encode()}
	}
	decoded := GoogleProtobuf_Any.decode(a.encode()) or { panic(err) }
	if _ := decoded.json() { assert false }
}")!
}

fn test_json_value_output_depth_limit() ! {
	json_program('import "google/protobuf/struct.proto"; message M {}', 'fn main() {
	mut v := GoogleProtobuf_Value{kind: GoogleProtobuf_Value_NullValue{}}
	for _ in 0 .. 1001 {
		v = GoogleProtobuf_Value{kind: GoogleProtobuf_Value_ListValue{value: GoogleProtobuf_ListValue{values: [v]}}}
	}
	if _ := v.json() { assert false }
}')!
}

fn test_json_invalid_utf8_output() ! {
	json_program('import "google/protobuf/struct.proto"; message M { string s = 1; map<string,int32> names = 2; google.protobuf.Struct meta = 3; google.protobuf.Value v = 4; }', "fn main() {
	bad := '\\xff'
	for m in [M{s: bad}, M{names: {bad: 1}},
		M{meta: GoogleProtobuf_Struct{fields: {bad: GoogleProtobuf_Value{kind: GoogleProtobuf_Value_NullValue{}}}}},
		M{v: GoogleProtobuf_Value{kind: GoogleProtobuf_Value_StringValue{value: bad}}}] {
		if _ := m.json() { assert false }
	}
}")!
}

fn test_json_fieldmask_paths() ! {
	json_program('import "google/protobuf/field_mask.proto"; message M {}', 'fn main() {
	for s in [\'foo_bar\', \'a,,b\', \'a,\', \'a..b\', \'1a\'] {
		if _ := GoogleProtobuf_FieldMask.from_json(\'"\${s}"\') { assert false, s }
	}
	for p in [\'\', \'barBar\', \'foo__bar\', \'foo_\', \'foo_2\'] {
		if _ := (GoogleProtobuf_FieldMask{paths: [p]}).json() { assert false, p }
	}
	m := GoogleProtobuf_FieldMask.from_json(\'"fooBar,baz.quxQuux"\') or { panic(err) }
	assert m.paths == [\'foo_bar\', \'baz.qux_quux\']
}')!
}

fn test_json_duplicate_field_names() ! {
	json_program('message M { string user_name = 1; }', 'fn main() {
	for s in [\'{"userName":"a","user_name":"b"}\', \'{"user_name":"a","userName":"b"}\', \'{"userName":"a","userName":"b"}\'] {
		if _ := M.from_json(s) { assert false, s }
	}
}')!
}

fn test_json_name_interpolation_literal() ! {
	json_program('message M { int32 n = 1 [json_name = "\${1 + 1}"]; }', "import protobuf\nfn main() {\n m := M{n: 7}\n j := m.json() or { panic(err) }\n obj := protobuf.json_object(protobuf.json_parse(j) or { panic(err) }) or { panic(err) }\n assert obj.keys() == ['\\\${1 + 1}']\n q := M.from_json(j) or { panic(err) }\n assert q.n == 7\n}")!
}

fn test_json_name_quote_literal() ! {
	json_program('message M { int32 n = 1 [json_name = "it\'s"]; }', "import protobuf\nfn main() {\n m := M{n: 7}\n j := m.json() or { panic(err) }\n obj := protobuf.json_object(protobuf.json_parse(j) or { panic(err) }) or { panic(err) }\n assert obj.keys() == ['it\\'s']\n q := M.from_json(j) or { panic(err) }\n assert q.n == 7\n}")!
}

fn test_json_name_proto_escapes_decoded() ! {
	f := parse('syntax = "proto3"; message M { int32 n = 1 [json_name = "a\\\\b\\?c\\n\\x24\\u0027"]; }')!
	assert f.messages[0].fields[0].json_name == "a\\b?c\n\$'"
}

fn test_json_enum_only_compiles() ! {
	json_program('enum Color { ZERO = 0; ONE = 1; }', 'fn main() {
	assert int(Color.one) == 1
}')!
}
