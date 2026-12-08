module gen

import os

const book_src = '
// tutorial addressbook, with a block comment /* nested-ish */ elsewhere
syntax = "proto3";

package tutorial;

option java_package = "com.example.tutorial";

message Person {
	string name = 1;
	int32 id = 2;
	string email = 3;

	enum PhoneType {
		PHONE_TYPE_UNSPECIFIED = 0;
		PHONE_TYPE_MOBILE = 1;
		PHONE_TYPE_HOME = 2;
		PHONE_TYPE_WORK = 3;
	}

	message PhoneNumber {
		string number = 1;
		PhoneType type = 2;
	}

	repeated PhoneNumber phones = 4;
	reserved 90, 91;
	repeated int32 lucky_numbers = 5 [packed = false, deprecated = true];
}

message AddressBook {
	repeated Person people = 1;
}
'

fn test_parse_addressbook() ! {
	f := parse(book_src)!
	assert f.package == 'tutorial'
	assert f.messages.len == 2
	person := f.messages[0]
	assert person.name == 'Person'
	assert person.fields.len == 5
	assert person.fields[0].typ == 'string' && person.fields[0].name == 'name'
	assert person.fields[0].number == 1
	assert person.fields[3].label == .repeated
	assert person.fields[3].typ == 'PhoneNumber'
	assert person.fields[4].has_packed && person.fields[4].packed == false
	assert person.enums.len == 1
	assert person.enums[0].values.len == 4
	assert person.enums[0].values[1].name == 'PHONE_TYPE_MOBILE'
	assert person.enums[0].values[1].number == 1
	assert person.messages.len == 1
	assert person.messages[0].name == 'PhoneNumber'
	assert person.messages[0].fields[1].typ == 'PhoneType'
	assert f.messages[1].name == 'AddressBook'
}

fn test_parse_repo_protos() ! {
	root := os.dir(os.dir(@FILE))
	scalars := parse(os.read_file(os.join_path(root, 'interop', 'scalars.proto'))!)!
	assert scalars.messages.len == 2
	assert scalars.messages[1].name == 'Scalars'
	assert scalars.messages[1].fields.len == 31
	assert scalars.messages[1].oneofs[0].arms == ['ci', 'cs', 'cn']
	assert scalars.imports == ['google/protobuf/timestamp.proto', 'google/protobuf/any.proto']
	assert scalars.services[0].name == 'ScalarService'
	assert scalars.services[0].methods[1].server_streaming
	assert scalars.enums[0].name == 'Color'

	book :=
		parse(os.read_file(os.join_path(root, 'examples', 'addressbook', 'addressbook.proto'))!)!
	assert book.package == 'tutorial'
	assert book.messages[0].messages[0].name == 'PhoneNumber'
}

fn expect_parse_error(src string, want string) {
	parse(src) or {
		assert err.msg().contains(want), 'got: ${err.msg()}'
		return
	}
	assert false, 'expected error containing "${want}"'
}

fn test_rejections() {
	expect_parse_error('message M { int32 a = 1; }', 'syntax')
	expect_parse_error('syntax = "proto2"; message M {}', 'only proto3')
	expect_parse_error('syntax = "proto3"; import weak "other.proto";', 'weak')
	expect_parse_error('syntax = "proto3"; message M { oneof x { repeated int32 a = 1; } }',
		'cannot be repeated')
	expect_parse_error('syntax = "proto3"; message M { oneof x { map<string, int32> a = 1; } }',
		'cannot be maps')
	expect_parse_error('syntax = "proto3"; message M { oneof x { } }', 'has no fields')
	expect_parse_error('syntax = "proto3"; message M { repeated map<string, int32> m = 1; }',
		'cannot be repeated')
	expect_parse_error('syntax = "proto3"; message M { map<float, int32> m = 1; }',
		'invalid map key type')
	expect_parse_error('syntax = "proto3"; message M { map<bytes, int32> m = 1; }',
		'invalid map key type')
	expect_parse_error('syntax = "proto3"; message M { map<string, map<string, int32>> m = 1; }',
		'cannot be maps')
	expect_parse_error('syntax = "proto3"; message M { required int32 a = 1; }', 'proto2')
	expect_parse_error('syntax = "proto3"; message M { int32 a = 1; int64 b = 1; }',
		'duplicate field number')
	expect_parse_error('syntax = "proto3"; message M { int32 a = 0; }', 'out of range')
	expect_parse_error('syntax = "proto3"; enum E { A = 1; }', 'first value')
}

fn test_service_parsing() ! {
	f := parse('syntax = "proto3";
service KV {
	option deprecated = true;
	rpc Get (GetRequest) returns (GetResponse);
	rpc Watch (WatchRequest) returns (stream WatchResponse) {
		option idempotency_level = NO_SIDE_EFFECTS;
	}
	rpc Push (stream PushRequest) returns (PushResponse);
}
message GetRequest { int32 x = 1; }')!
	assert f.messages.len == 1
	assert f.services.len == 1
	svc := f.services[0]
	assert svc.name == 'KV'
	assert svc.methods.len == 3
	assert svc.methods[0].name == 'Get'
	assert svc.methods[0].input == 'GetRequest'
	assert svc.methods[0].output == 'GetResponse'
	assert !svc.methods[0].client_streaming && !svc.methods[0].server_streaming
	assert svc.methods[1].server_streaming && !svc.methods[1].client_streaming
	assert svc.methods[2].client_streaming && !svc.methods[2].server_streaming
}

fn test_field_options() ! {
	f := parse('syntax = "proto3"; message M {
	string a = 1 [json_name = "customA"];
	int32 b = 2 [deprecated = true];
	repeated int32 c = 3 [packed = false, json_name = "cee"];
	string d = 4;
}')!
	m := f.messages[0]
	assert m.fields[0].json_name == 'customA'
	assert m.fields[1].deprecated
	assert m.fields[2].json_name == 'cee' && m.fields[2].has_packed && !m.fields[2].packed
	assert m.fields[3].json_name == '' // absent = derive
}

fn test_custom_options_and_qualified_types() ! {
	// custom/extension options (bare, aggregate, negative) alongside a
	// standard option; leading-dot and whitespace-split qualified types
	f := parse('syntax = "proto3";
package demo;
message Inner { int32 v = 1; }
message Outer {
	option (google.api.resource) = { type: "x" pattern: "p/{id}" };
	.demo.Inner a = 1 [(google.api.field_behavior) = REQUIRED, deprecated = true];
	demo.Inner b = 2 [(x.y) = { a: 1 b { c: 2 } }, (n) = -5];
}')!
	outer := f.messages[1]
	assert outer.fields.len == 2
	assert outer.fields[0].typ == '.demo.Inner'
	assert outer.fields[0].deprecated // standard option still captured past the custom one
	assert outer.fields[1].typ == 'demo.Inner'
}

fn test_leading_dot_and_split_types() ! {
	// type split across a line boundary (dot starts the continuation),
	// and a leading-dot rpc type
	f := parse('syntax = "proto3";
message Req {}
message Resp {}
message M {
	some.pkg.Outer
		.Inner field = 1;
}
service S {
	rpc Do (.Req) returns (stream .Resp);
}')!
	assert f.messages[2].fields[0].typ == 'some.pkg.Outer.Inner'
	assert f.services[0].methods[0].input == '.Req'
	assert f.services[0].methods[0].output == '.Resp'
	assert f.services[0].methods[0].server_streaming
}

fn test_editions_rejected_clearly() {
	expect_parse_error('edition = "2023";
message M { int32 x = 1; }', 'editions are not supported')
}

fn test_extend_still_rejected() {
	expect_parse_error('syntax = "proto3"; extend google.protobuf.MethodOptions { string x = 1; }',
		'extend')
}

fn test_json_name_must_be_string() {
	expect_parse_error('syntax = "proto3"; message M { int32 a = 1 [json_name = 5]; }',
		'json_name must be a string')
}

fn test_oneof_fields() ! {
	f := parse('syntax = "proto3"; message M {
	int32 pre = 1;
	oneof kind {
		option deprecated = true;
		string s = 2;
		int32 n = 3;
	}
	int32 post = 4;
}')!
	m := f.messages[0]
	assert m.fields.len == 4
	assert m.oneofs.len == 1
	assert m.oneofs[0].name == 'kind'
	assert m.oneofs[0].arms == ['s', 'n']
	assert m.fields[1].oneof == 'kind'
	assert m.fields[2].oneof == 'kind'
	assert m.fields[2].number == 3
	assert m.fields[3].oneof == ''
}

fn test_map_fields() ! {
	f := parse('syntax = "proto3"; message M {
	map<string, int32> tags = 1;
	map<sint64, Nested> refs = 2;
	map<bool, int32> flags = 3;
	message Nested { int32 x = 1; }
}')!
	m := f.messages[0]
	assert m.fields.len == 3
	assert m.fields[0].is_map
	assert m.fields[0].key_typ == 'string'
	assert m.fields[0].typ == 'int32'
	assert m.fields[0].label == .plain
	assert m.fields[1].key_typ == 'sint64'
	assert m.fields[1].typ == 'Nested'
	assert m.fields[1].number == 2
	// bool keys are accepted (codegen lowers them to map[int]V)
	assert m.fields[2].is_map && m.fields[2].key_typ == 'bool'
}

fn test_enum_negative_and_options() ! {
	f := parse('syntax = "proto3"; enum E { ZERO = 0; NEG = -2; DEP = 3 [deprecated = true]; }')!
	assert f.enums[0].values[1].number == -2
	assert f.enums[0].values[2].name == 'DEP'
	assert f.enums[0].values[2].number == 3
}

fn assert_schema_rejected(src string) {
	f := parse(src) or { return }
	generate(f, GenOpts{}) or { return }
	assert false, 'schema was accepted: ${src}'
}

fn test_integer_field_bases() ! {
	for literal, expected in {
		'010':  8
		'0x10': 16
		'0X10': 16
		'10':   10
	} {
		f := parse('syntax = "proto3"; message M { int32 a = ${literal}; }')!
		assert f.messages[0].fields[0].number == expected
	}
}

fn test_invalid_field_integer_literals() {
	for literal in ['1.5', '1e5', '08', '0x', '536870912', '18446744073709551616'] {
		assert_schema_rejected('syntax = "proto3"; message M { int32 a = ${literal}; }')
	}
}

fn test_enum_integer_literals() ! {
	f := parse('syntax = "proto3"; enum E { Z = 0; OCT = 010; HEX = 0X10; LOW = -2147483648; HIGH = 2147483647; }')!
	assert f.enums[0].values.map(it.number) == [0, 8, 16, -2147483648, 2147483647]
}

fn test_invalid_enum_integer_literals() {
	for literal in ['3000000000', '-2147483649', '1.5', '1e5', '08'] {
		assert_schema_rejected('syntax = "proto3"; enum E { Z = 0; A = ${literal}; }')
	}
}

fn test_enum_alias_option_value() ! {
	for value in ['false', '1', '"true"'] {
		assert_schema_rejected('syntax = "proto3"; enum E { option allow_alias = ${value}; A = 0; B = 0; }')
	}
	f := parse('syntax = "proto3"; enum E { option allow_alias = true; A = 0; B = 0; }')!
	assert f.enums[0].allow_alias
	generate(f, GenOpts{})!
}

fn test_message_reserved_numbers() {
	for body in ['reserved 5; int32 a = 5;', 'int32 a = 7; reserved 5 to 9;',
		'reserved 536870910 to max; int32 a = 536870911;'] {
		assert_schema_rejected('syntax = "proto3"; message M { ${body} }')
	}
}

fn test_message_reserved_names() {
	assert_schema_rejected('syntax = "proto3"; message M { int32 a = 1; reserved "a", "b"; }')
}

fn test_implementation_reserved_field_numbers() {
	for number in [19000, 19500, 19999] {
		assert_schema_rejected('syntax = "proto3"; message M { int32 a = ${number}; }')
	}
}

fn test_duplicate_schema_names() {
	assert_schema_rejected('syntax = "proto3"; message M { int32 a = 1; int32 a = 2; }')
}

fn test_duplicate_enum_names() {
	assert_schema_rejected('syntax = "proto3"; enum E { option allow_alias = true; A = 0; A = 0; }')
}

fn test_enum_reserved_values() {
	for body in ['reserved -3 to -1; Z = 0; A = -2;', 'Z = 0; A = 9; reserved 8 to max;'] {
		assert_schema_rejected('syntax = "proto3"; enum E { ${body} }')
	}
}

fn test_enum_reserved_names() {
	assert_schema_rejected('syntax = "proto3"; enum E { reserved "A"; Z = 0; A = 1; }')
}

fn test_unused_reservations() ! {
	parse('syntax = "proto3"; message M { reserved 5, 7 to 9, 536870910 to max; reserved "old", "gone"; int32 a = 6; int32 b = 18999; int32 c = 20000; }')!
	parse('syntax = "proto3"; enum E { reserved -3 to -1, 7 to max; reserved "OLD"; Z = 0; A = 6; }')!
}

fn test_float_option_exponent() ! {
	parse('syntax = "proto3"; message M { double a = 1 [(x) = 1e-9]; }')!
}

fn test_float_option_leading_dot() ! {
	parse('syntax = "proto3"; message M { double a = 1 [(x) = .5]; }')!
}

fn test_adjacent_option_strings() ! {
	f := parse('syntax = "proto3"; message M { string a = 1 [json_name = "a" /* join */ "b"]; int32 b = 2 [(x) = "a" "b", deprecated = true]; }')!
	assert f.messages[0].fields[0].json_name == 'ab'
	assert f.messages[0].fields[1].deprecated
}

fn test_nested_enum_option_lists() ! {
	parse('syntax = "proto3"; enum E { A = 0 [(o) = {s: "]" l: [1, 2]}]; }')!
}

fn test_escaped_reserved_names() {
	assert_schema_rejected('syntax = "proto3"; message M { reserved "\\141"; int32 a = 1; }')
}

fn test_proto_string_escape_values() ! {
	f := parse('syntax = "proto3"; message M { int32 a = 1 [json_name = "\\x61\\142\\u0063\\U0001f600"]; }')!
	assert f.messages[0].fields[0].json_name == 'abc😀'
}

fn test_invalid_unicode_escape() {
	assert_schema_rejected('syntax = "proto3"; message M { int32 a = 1 [json_name = "\\Uffffffff"]; }')
}
