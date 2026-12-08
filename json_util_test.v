module protobuf

import json2
import math
import time

// pins the two json2 pathologies json_precheck guards against: ~10k
// nesting segfaults its recursive parser, and `{"a":[1,21` loops forever

fn test_depth_bomb_rejected() {
	s := '['.repeat(50000) + ']'.repeat(50000)
	if _ := json_parse(s) {
		assert false, 'depth bomb accepted'
	} else {
		assert err.msg().contains('nesting'), err.msg()
	}
	ok := '['.repeat(999) + '1' + ']'.repeat(999)
	if _ := json_parse(ok) {
	} else {
		assert false, 'depth 999 should parse: ${err.msg()}'
	}
}

fn test_truncated_documents_rejected() {
	for s in ['{"a":[1,21', '[1,', '{"a":1', '"abc', '[[]', '{"a":"x\\'] {
		if _ := json_parse(s) {
			assert false, 'accepted truncated `${s}`'
		} else {
			// precheck catches most; json2 may catch the rest — erroring
			// (rather than hanging) is the contract
		}
	}
}

fn test_unbalanced_rejected() {
	for s in [']', '}', '[1]]', '{"a":1}}'] {
		if _ := json_parse(s) {
			assert false, 'accepted unbalanced `${s}`'
		}
	}
}

fn test_bare_scalars_and_empty_never_crash_json2() {
	// these previously crashed json2 (a past-EOF substr in its checker_error)
	// or are otherwise not a JSON value; json_parse must ERROR, never panic
	for s in ['', ' ', '\t\n', 'x', '-', '1e', '1.', '1E+', '1e+', 'tru', 't', 'nul', 'n', 'fals',
		'01', '.5', '+1', '1 2', '--1'] {
		if _ := json_parse(s) {
			assert false, 'accepted invalid scalar `${s}`'
		}
	}
	// valid bare scalars and containers still parse
	for s in ['true', 'false', 'null', '0', '-1', '1.5', '2e10', '-3.14e-2', '"hi"', '{}', '[]',
		'{"a":1}', '  42  '] {
		json_parse(s) or { assert false, 'rejected valid `${s}`: ${err.msg()}' }
	}
}

fn test_brackets_inside_strings_are_fine() {
	v := json_parse('{"a":"}{][","b":"\\"[","c":1}') or {
		assert false, err.msg()
		return
	}
	o := json_object(v) or {
		assert false, err.msg()
		return
	}
	assert (o['a'] or { json2.Any('') }) as string == '}{]['
}

fn test_nonfinite_numbers_rejected_for_ints() {
	for bad in [math.inf(1), math.inf(-1), math.nan(), 1e300] {
		if _ := json_intv(json2.Any(bad)) {
			assert false, 'i64 accepted ${bad}'
		}
		if _ := json_uintv(json2.Any(bad)) {
			assert false, 'u64 accepted ${bad}'
		}
	}
	// integral in-range floats still convert
	assert json_intv(json2.Any(f64(-3))) or { -1 } == -3
	assert json_uintv(json2.Any(f64(7))) or { 0 } == 7
}

// a bytes field is base64 in either alphabet, padded or not (the protojson
// spec's "standard or URL-safe, with/without paddings")
fn test_bytes_accept_either_alphabet_padded_or_not() {
	cases := {
		'':         ''
		'QQ==':     'A'
		'QQ':       'A'
		'QUI=':     'AB'
		'QUI':      'AB'
		'QUJD':     'ABC'
		'QUJDRA==': 'ABCD'
		'QUJDRA':   'ABCD'
		'QUJDREU':  'ABCDE'
		'+/+/':     '\xfb\xff\xbf'
		'-_-_':     '\xfb\xff\xbf'
		'-_8=':     '\xfb\xff'
		'-_8':      '\xfb\xff'
		// one alphabet per string is what an encoder writes, but a mix has
		// always been read here (Go's protojson refuses it)
		'+_-/':     '\xfb\xff\xbf'
		// the bits padding stands in for are not checked, as in the references
		'QR==':     'A'
	}
	for src, want in cases {
		got := json_bytesv(json2.Any(src)) or {
			assert false, 'rejected `${src}`: ${err.msg()}'
			return
		}
		assert got == want.bytes(), '`${src}` decoded to ${got}'
	}
}

// vlib's decoder checks nothing: a byte outside the alphabet counts as zero
// bits, and one past `z` indexes beyond its lookup table. Each of these used to
// come back as bytes nobody sent.
fn test_bytes_reject_what_is_not_base64() {
	for src in [
		'Q', // six bits is not a byte
		'QUJDR',
		'=',
		'====',
		'Q===',
		'QQ=', // padding that does not complete the quantum
		'QUI==',
		'QUJD=',
		'QQ==QQ==', // padding anywhere but the end
		'QQ=Q',
		'QU JD', // whitespace
		'QUJD\n\n\n\n', // Go's protojson skips CR and LF; RFC 4648 refuses them
		'QU,D', // near misses the table maps to 62 and 63
		'QU.D',
		'!!!!',
		'{{{{', // past `z`: beyond the table
		'~~~~',
		'QUé=',
		'\x80\x80\x80\x80',
		'\xff\xff\xff\xff',
	] {
		if got := json_bytesv(json2.Any(src)) {
			assert false, 'accepted `${src.bytes().hex()}` as ${got}'
		}
	}
}

fn test_json_type_key_is_data() ! {
	o := json_object(json_parse('{"_type":"Null","x":1}')!)!
	assert o.len == 2
	assert json_stringv((o['_type'] or { panic('missing key') }))! == 'Null'
}

fn test_json_integer_literals_are_exact() ! {
	for src in ['9007199254740993', '9007199254740993.0', '9007199254740993e0', '9223372036854775807'] {
		assert json_intv(json_parse(src)!)! == json_key_i64(src)!
	}
	assert json_intv(json_parse('9007199254740993')!)! == i64(9007199254740993)
	assert json_intv(json2.Any('9007199254740993.0'))! == i64(9007199254740993)
	assert json_uintv(json_parse('18446744073709551615')!)! == u64(18446744073709551615)
}

fn test_json_integer_upper_bounds_are_exclusive() {
	for src in ['18446744073709551616', '18446744073709551616.0'] {
		if _ := json_uintv(json2.Any(src)) {
			assert false, src
		}
		if a := json_parse(src) {
			if _ := json_uintv(a) {
				assert false, src
			}
		}
	}
	if _ := json_intv(json2.Any(f64(9223372036854775808.0))) {
		assert false
	}
}

fn test_json_strings_validate_unicode() ! {
	for src in ['"\xff"', '"\\ud800"', '"\\udc00"', '"\\ud800\\u0041"'] {
		if _ := json_parse(src) {
			assert false, src.bytes().hex()
		}
	}
	assert json_stringv(json_parse('"\\ud83d\\ude00"')!)! == '😀'
}

fn test_json_timestamp_grammar() ! {
	for s in ['2024-01-01T00:00:00+05:00Z', '2024-01-01T00:00:00-junk-01:00',
		'2024-01-01T00:00:00+0a:00', '2024-01-01T00:00:00.1234567891Z', '2023-02-29T00:00:00Z',
		'2024-01-01T24:00:00Z'] {
		if _, _ := parse_timestamp_rfc3339(s) {
			assert false, s
		}
	}
	secs, nanos := parse_timestamp_rfc3339('2024-01-01T00:00:00.123+05:00')!
	assert secs == 1704049200 && nanos == 123000000
}

fn test_json_path_conversion_is_linear() {
	camel := 'aB'.repeat(100000)
	sw := time.new_stopwatch()
	snake := json_snake_path(camel)
	assert json_camel_path(snake) == camel
	assert sw.elapsed().milliseconds() < 500
}

fn test_json_quoted_negative_zero() ! {
	assert json_intv(json2.Any('-0'))! == 0
}

fn test_json_numeric_negative_zero_keeps_float_sign() ! {
	for s in ['-0', '-0.0', '-0e0'] {
		assert math.f64_bits(json_f64v(json_parse(s)!)!) == u64(0x8000000000000000)
	}
}

fn test_json_numbers_never_round_into_integers() ! {
	for s in ['-9223372036854775809', '9007199254740993.1', '1.00000000000000000001', '1e-1000'] {
		a := json_parse_exact(s)!
		if _ := json_intv(a) {
			assert false, s
		}
		json_f64v(a)!
		if _ := json_object(a) {
			assert false, s
		}
		// code generated before 1.4 matches on the json2 type itself
		assert json_parse(s)! is f64, s
	}
}
