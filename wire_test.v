module protobuf

// Golden byte vectors come from the protobuf.dev encoding docs
// (Test1..Test4 examples) plus hand-computed boundary cases.

struct VarintVector {
	v    u64
	data []u8
}

fn test_varint_goldens() ! {
	vectors := [
		VarintVector{0, [u8(0x00)]},
		VarintVector{1, [u8(0x01)]},
		VarintVector{127, [u8(0x7f)]},
		VarintVector{128, [u8(0x80), 0x01]},
		VarintVector{150, [u8(0x96), 0x01]},
		VarintVector{300, [u8(0xac), 0x02]},
		VarintVector{18446744073709551615, [u8(0xff), 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
			0xff, 0x01]},
	]
	for vec in vectors {
		mut e := Encoder{}
		e.write_varint(vec.v)
		assert e.buf == vec.data, 'encode ${vec.v}'
		mut d := Decoder{
			buf: vec.data
		}
		assert d.read_varint()! == vec.v
		assert !d.more()
	}
}

fn test_varint_roundtrip_boundaries() ! {
	mut cases := []u64{}
	for k := u32(0); k <= 9; k++ {
		base := u64(1) << (7 * k)
		cases << base - 1
		cases << base
		cases << base + 1
	}
	cases << u64(0xFFFFFFFFFFFFFFFF)
	for v in cases {
		mut e := Encoder{}
		e.write_varint(v)
		mut d := Decoder{
			buf: e.buf
		}
		assert d.read_varint()! == v
		assert !d.more()
	}
}

fn test_zigzag() {
	assert zigzag_encode(0) == 0
	assert zigzag_encode(-1) == 1
	assert zigzag_encode(1) == 2
	assert zigzag_encode(-2) == 3
	assert zigzag_encode(2) == 4
	assert zigzag_encode(2147483647) == 4294967294
	assert zigzag_encode(-2147483648) == 4294967295
	assert zigzag_decode(zigzag_encode(-123456789)) == -123456789
	assert zigzag_encode(i64(-9223372036854775807) - 1) == 18446744073709551615
	assert zigzag_decode(18446744073709551615) == i64(-9223372036854775807) - 1
}

fn test_field_goldens() {
	// Test1 { int32 a = 1 } with a = 150 -> 08 96 01
	mut e1 := Encoder{}
	e1.write_int32_field(1, 150)
	assert e1.buf == [u8(0x08), 0x96, 0x01]

	// Test2 { string b = 2 } with b = "testing" -> 12 07 74 65 73 74 69 6e 67
	mut e2 := Encoder{}
	e2.write_string_field(2, 'testing')
	assert e2.buf == [u8(0x12), 0x07, 0x74, 0x65, 0x73, 0x74, 0x69, 0x6e, 0x67]

	// Test3 { Test1 c = 3 } embedding a = 150 -> 1a 03 08 96 01
	mut e3 := Encoder{}
	e3.write_message_field(3, e1.buf)
	assert e3.buf == [u8(0x1a), 0x03, 0x08, 0x96, 0x01]

	// Test4 { repeated int32 d = 4 [packed] } with [3, 270, 86942]
	// -> 22 06 03 8e 02 9e a7 05
	mut packed := Encoder{}
	for v in [u64(3), 270, 86942] {
		packed.write_varint(v)
	}
	mut e4 := Encoder{}
	e4.write_bytes_field(4, packed.buf)
	assert e4.buf == [u8(0x22), 0x06, 0x03, 0x8e, 0x02, 0x9e, 0xa7, 0x05]
}

fn test_packed_decode() ! {
	data := [u8(0x22), 0x06, 0x03, 0x8e, 0x02, 0x9e, 0xa7, 0x05]
	mut d := Decoder{
		buf: data
	}
	field, wt := d.read_tag()!
	assert field == 4 && wt == .len_delim
	mut vals := []int{}
	mut sub := Decoder{
		buf: d.read_bytes()!
	}
	for sub.more() {
		vals << sub.read_int32()!
	}
	assert vals == [3, 270, 86942]
}

fn test_negative_int32_sign_extends() ! {
	mut e := Encoder{}
	e.write_int32_field(1, -1)
	assert e.buf == [u8(0x08), 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]
	mut d := Decoder{
		buf: e.buf
	}
	f, wt := d.read_tag()!
	assert f == 1 && wt == .varint
	assert d.read_int32()! == -1
}

// `int` is 64-bit on 64-bit targets since vlang/v#28293, so the 32-bit reads
// have to truncate explicitly — the width of `int` no longer does it for them.
fn test_32_bit_reads_truncate() ! {
	// sfixed32 -1 is four 0xff bytes; the sign bit must survive the widening
	mut e := Encoder{}
	e.write_sfixed32_field(1, -1)
	assert e.buf == [u8(0x0d), 0xff, 0xff, 0xff, 0xff]
	mut d := Decoder{
		buf: e.buf
	}
	_, wt := d.read_tag()!
	assert wt == .fixed32
	assert d.read_sfixed32()! == -1

	// an int32 varint that is NOT sign-extended to 64 bits (five bytes, as
	// some encoders emit) still has to read back as -1
	mut d2 := Decoder{
		buf: [u8(0xff), 0xff, 0xff, 0xff, 0x0f]
	}
	assert d2.read_int32()! == -1

	// bits above 32 are not part of an int32 and must not survive
	mut d3 := Decoder{
		buf: [u8(0xfd), 0xff, 0xff, 0xff, 0x1f]
	}
	assert d3.read_int32()! == -3
}

// the mirror of test_32_bit_reads_truncate: a 64-bit `int` can now hold a
// value an int32 field cannot, and the writes must put the int32 on the wire —
// otherwise protoc reads back something V never round-trips.
fn test_32_bit_writes_truncate() ! {
	out_of_range := int(i64(1) << 32 | 7)

	mut wide := Encoder{}
	wide.write_int32_field(1, out_of_range)
	mut narrow := Encoder{}
	narrow.write_int32_field(1, 7)
	assert wide.buf == narrow.buf

	mut d := Decoder{
		buf: wide.buf
	}
	_, _ := d.read_tag()!
	assert d.read_int32()! == 7

	mut zwide := Encoder{}
	zwide.write_sint32_field(1, out_of_range)
	mut znarrow := Encoder{}
	znarrow.write_sint32_field(1, 7)
	assert zwide.buf == znarrow.buf
}

fn test_sint_fields() ! {
	mut e := Encoder{}
	e.write_sint32_field(1, -1)
	assert e.buf == [u8(0x08), 0x01]
	mut d := Decoder{
		buf: e.buf
	}
	_, _ := d.read_tag()!
	assert d.read_sint32()! == -1

	mut e2 := Encoder{}
	// explicit i64: an untyped literal here miscompiles on macos-arm64
	// (V 0.5.2 release) — the assert's RHS truncates to 32 bits
	e2.write_sint64_field(1, i64(-123456789012345))
	mut d2 := Decoder{
		buf: e2.buf
	}
	_, _ := d2.read_tag()!
	assert d2.read_sint64()! == i64(-123456789012345)
}

fn test_float_double() ! {
	// double a = 1 with 1.0: tag 09, bits 3FF0000000000000 little-endian
	mut e := Encoder{}
	e.write_double_field(1, 1.0)
	assert e.buf == [u8(0x09), 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf0, 0x3f]
	mut d := Decoder{
		buf: e.buf
	}
	_, wt := d.read_tag()!
	assert wt == .fixed64
	assert d.read_double()! == 1.0

	// float b = 2 with 1.5: tag 15, bits 3FC00000 little-endian
	mut e2 := Encoder{}
	e2.write_float_field(2, 1.5)
	assert e2.buf == [u8(0x15), 0x00, 0x00, 0xc0, 0x3f]
	mut d2 := Decoder{
		buf: e2.buf
	}
	_, _ := d2.read_tag()!
	assert d2.read_float()! == 1.5
}

fn test_fixed_goldens() ! {
	mut e := Encoder{}
	e.write_fixed32_field(1, u32(0xDEADBEEF))
	assert e.buf == [u8(0x0d), 0xef, 0xbe, 0xad, 0xde]
	mut d := Decoder{
		buf: e.buf
	}
	_, wt := d.read_tag()!
	assert wt == .fixed32
	assert d.read_fixed32()! == u32(0xDEADBEEF)

	mut e2 := Encoder{}
	e2.write_fixed64_field(2, u64(0x0123456789ABCDEF))
	mut d2 := Decoder{
		buf: e2.buf
	}
	_, wt2 := d2.read_tag()!
	assert wt2 == .fixed64
	assert d2.read_fixed64()! == u64(0x0123456789ABCDEF)
}

fn test_multibyte_tag() ! {
	// field 16 is the first tag needing two bytes: 16<<3 = 128
	mut e := Encoder{}
	e.write_tag(16, .varint)
	assert e.buf == [u8(0x80), 0x01]

	// max field number 2^29 - 1
	mut e2 := Encoder{}
	e2.write_tag(536870911, .varint)
	mut d := Decoder{
		buf: e2.buf
	}
	f, _ := d.read_tag()!
	assert f == 536870911
}

// TestPerson mirrors the shape codegen will emit for a proto3 message.
struct TestPerson {
mut:
	name   string
	id     int
	email  string
	phones []string
}

fn (p TestPerson) encode() []u8 {
	mut e := Encoder{}
	if p.name != '' {
		e.write_string_field(1, p.name)
	}
	if p.id != 0 {
		e.write_int32_field(2, p.id)
	}
	if p.email != '' {
		e.write_string_field(3, p.email)
	}
	for ph in p.phones {
		e.write_string_field(4, ph)
	}
	return e.buf
}

fn TestPerson.decode(buf []u8) !TestPerson {
	mut p := TestPerson{}
	mut d := Decoder{
		buf: buf
	}
	for d.more() {
		field, wt := d.read_tag()!
		match field {
			1 { p.name = d.read_string()! }
			2 { p.id = d.read_int32()! }
			3 { p.email = d.read_string()! }
			4 { p.phones << d.read_string()! }
			else { d.skip(wt)! }
		}
	}
	return p
}

fn test_message_roundtrip() ! {
	p := TestPerson{
		name:   'Hunter'
		id:     42
		email:  'hunterjsb@gmail.com'
		phones: ['+1-555-0100', '+1-555-0199']
	}
	got := TestPerson.decode(p.encode())!
	assert got == p
}

fn test_unknown_fields_skipped() ! {
	mut e := Encoder{}
	e.write_string_field(1, 'Hunter')
	e.write_uint64_field(99, 12345)
	e.write_bytes_field(100, [u8(1), 2, 3])
	e.write_fixed32_field(101, 7)
	e.write_double_field(102, 3.14)
	e.write_int32_field(2, 7)
	p := TestPerson.decode(e.buf)!
	assert p.name == 'Hunter'
	assert p.id == 7
}

fn expect_varint_error(data []u8) bool {
	mut d := Decoder{
		buf: data
	}
	_ := d.read_varint() or { return true }
	return false
}

fn expect_tag_error(data []u8) bool {
	mut d := Decoder{
		buf: data
	}
	_, _ := d.read_tag() or { return true }
	return false
}

fn test_malformed_varints() {
	assert expect_varint_error([]u8{})
	assert expect_varint_error([u8(0x80)])
	assert expect_varint_error([u8(0x80), 0x80])
	// 11-byte varint
	assert expect_varint_error([u8(0xff), 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0x01])
}

// a 10th byte above 1 carries bits past 63: refused, not truncated. 0x01 is
// u64 max, and 0x81 keeps going to the 11-byte error.
fn test_varint_overflowing_64_bits() ! {
	nine := []u8{len: 9, init: 0xff}
	for last in [u8(0x02), 0x03, 0x7f] {
		mut buf := nine.clone()
		buf << last
		assert expect_varint_error(buf)
	}
	mut low := []u8{len: 9, init: 0x81}
	low << u8(0x02)
	assert expect_varint_error(low)
	mut max := nine.clone()
	max << u8(0x01)
	mut d := Decoder{
		buf: max
	}
	assert d.read_varint()! == max_u64
	assert !d.more()
	// skip reads the same varint
	mut s := Decoder{
		buf: [u8(0xff), 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x02]
	}
	s.skip(.varint) or { return }
	assert false, 'skip took an overflowing varint'
}

fn test_bad_tags() {
	assert expect_tag_error([u8(0x00)]) // field 0
	assert expect_tag_error([u8(0x0b)]) // group start, wire type 3
	assert expect_tag_error([u8(0x0c)]) // group end, wire type 4
	assert expect_tag_error([u8(0x0e)]) // wire type 6
	assert expect_tag_error([u8(0x0f)]) // wire type 7
}

fn test_truncated_len_payload() ! {
	// string field claims 5 bytes, only 1 present
	mut d := Decoder{
		buf: [u8(0x12), 0x05, 0x61]
	}
	_, _ := d.read_tag()!
	if s := d.read_string() {
		assert false, 'expected error, got "${s}"'
	}
	// skip must hit the same wall
	mut d2 := Decoder{
		buf: [u8(0x12), 0x05, 0x61]
	}
	_, wt := d2.read_tag()!
	if _ := d2.skip(wt) {
		assert false, 'expected skip error'
	}
}

// proto3 strings must be UTF-8; a decoder that passes bad bytes through hands
// the app a `string` that protobuf-go and protoc refuse to parse
fn test_read_string_refuses_invalid_utf8() ! {
	ascii := []u8{len: 20, init: `a`}
	mut good := [u8(22)]
	good << ascii
	good << [u8(0xc3), 0xa9]
	mut ok := Decoder{
		buf: good
	}
	assert ok.read_string()! == 'aaaaaaaaaaaaaaaaaaaaé'
	// a broken pair, a surrogate, and a stray continuation after an ASCII run
	mut tail := [u8(21)]
	tail << ascii
	tail << u8(0x80)
	for bad in [[u8(0x02), 0xc3, 0x28], [u8(0x03), 0xed, 0xa0, 0x80], tail] {
		mut d := Decoder{
			buf: bad
		}
		if _ := d.read_string() {
			assert false, bad.hex()
		}
	}
}

// pos is public, so a caller can start it below zero; the guards must refuse
// that instead of indexing before buf
fn test_negative_pos_is_refused() {
	parent := [u8(0x7f), 0x05, 0x01, 0x02, 0x03, 0x04]
	mut v := Decoder{
		buf: parent[1..]
		pos: -1
	}
	if _ := v.read_varint() {
		assert false, 'read_varint'
	}
	mut t := Decoder{
		buf: parent[1..]
		pos: -1
	}
	if _, _ := t.read_tag() {
		assert false, 'read_tag'
	}
	mut f := Decoder{
		buf: parent[1..]
		pos: -1
	}
	if _ := f.read_fixed32() {
		assert false, 'read_fixed32'
	}
}

fn test_run_len_counts_the_adjacent_elements() {
	// field 4 three times, then field 5; the first tag is already consumed
	buf := [u8(0x01), 0x09, 0x22, 0x00, 0x22, 0x02, 0x08, 0x01, 0x2a, 0x00]
	assert Decoder{
		buf: buf
	}.run_len(4) == 3
	// an element that overruns the buffer ends the count
	assert Decoder{
		buf: [u8(0x00), 0x22, 0x05, 0x01]
	}.run_len(4) == 1
	// field 16 has a two-byte tag
	assert Decoder{
		buf: [u8(0x00), 0x82, 0x01, 0x00]
	}.run_len(16) == 2
	assert Decoder{
		buf: [u8(0x00)]
		pos: -1
	}.run_len(4) == 0
	assert Decoder{}.run_len(4) == 0
}

fn test_varint_count() {
	assert varint_count([u8(0x01), 0x80, 0x01, 0xff, 0xff, 0x03]) == 3
	assert varint_count([]u8{}) == 0
}
