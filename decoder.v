module protobuf

import encoding.utf8.validate
import math

// Decoder walks a message buffer: read_tag, then a typed read per known
// field, skip() for unknown ones. read_bytes returns a copy, so decoded
// messages don't alias the input buffer. Nested messages, packed repeated
// fields, and map entries decode by looping a sub-Decoder over read_view
// output — borrowed, not copied, since leaf reads copy what they keep.
pub struct Decoder {
pub:
	buf []u8
pub mut:
	pos int
}

// max_decode_depth bounds message nesting in generated decode. Each level is
// a native stack frame, so input nesting must not be left to the stack: 100
// is the C++ and upb default, well inside V's default 8 MB stack.
pub const max_decode_depth = 100

pub fn (d &Decoder) more() bool {
	return d.pos < d.buf.len
}

// The hot-path reads carry @[direct_array_access]: every index below is already
// guarded by an explicit length check, so V's per-access bounds check is pure
// overhead — on ARM, where it isn't branch-predicted away for free, it was
// erasing our decode lead over Go. The manual guards are what keep this
// memory-safe; don't drop one without dropping the attribute. pos is public,
// so the guards compare unsigned: a negative pos fails them like an
// overrun instead of indexing before buf.
//
// read_varint stays tiny — single-byte case inline, multi-byte loop split into
// a cold callee — so @[inline] is honored and typed value reads fold it in
// instead of paying a call + by-value Optional return per field.
@[direct_array_access; inline]
pub fn (mut d Decoder) read_varint() !u64 {
	if u64(d.pos) < u64(d.buf.len) {
		b0 := d.buf[d.pos]
		if b0 & 0x80 == 0 {
			d.pos++
			return u64(b0)
		}
	}
	return d.read_varint_slow()
}

@[direct_array_access]
fn (mut d Decoder) read_varint_slow() !u64 {
	mut result := u64(0)
	mut shift := u32(0)
	for shift < 70 {
		if u64(d.pos) >= u64(d.buf.len) {
			return error('truncated varint')
		}
		b := d.buf[d.pos]
		d.pos++
		// the 10th byte holds bit 63 only: data above it would not fit in a
		// u64. refuse it rather than drop it, as Go's protowire does.
		if shift == 63 && b & 0x7e != 0 {
			return error('varint overflows 64 bits')
		}
		result |= u64(b & 0x7f) << shift
		if b & 0x80 == 0 {
			return result
		}
		shift += 7
	}
	return error('varint exceeds 10 bytes')
}

@[direct_array_access]
pub fn (mut d Decoder) read_tag() !(u32, WireType) {
	// single-byte tag fast path: b0 in [0x08, 0x7f] is a one-byte varint whose
	// field number is 1..15 (0x08 lower bound rejects field 0) — decoded inline
	// without the read_varint call or the overlong-length check
	if u64(d.pos) < u64(d.buf.len) {
		b0 := d.buf[d.pos]
		if b0 >= 0x08 && b0 < 0x80 {
			d.pos++
			wt := wire_type_from(u64(b0) & 7)!
			return u32(b0) >> 3, wt
		}
	}
	start := d.pos
	v := d.read_varint()!
	// a tag is a 32-bit varint: field numbers cap at 2^29, so a conformant
	// tag is at most 5 bytes. reject overlong encodings, as protoc does.
	if d.pos - start > 5 {
		return error('overlong tag varint')
	}
	field := v >> 3
	if field == 0 || field > 0x1FFFFFFF {
		return error('invalid field number ${field}')
	}
	wt := wire_type_from(v & 7)!
	return u32(field), wt
}

@[direct_array_access]
pub fn (mut d Decoder) read_fixed32() !u32 {
	start := d.pos
	d.advance(4)! // guarantees start+4 <= buf.len for the four reads below
	mut v := u32(d.buf[start])
	v |= u32(d.buf[start + 1]) << 8
	v |= u32(d.buf[start + 2]) << 16
	v |= u32(d.buf[start + 3]) << 24
	return v
}

pub fn (mut d Decoder) read_fixed64() !u64 {
	lo := d.read_fixed32()!
	hi := d.read_fixed32()!
	return u64(lo) | (u64(hi) << 32)
}

pub fn (mut d Decoder) read_bytes() ![]u8 {
	return d.read_view()!.clone()
}

// read_view is read_bytes without the copy: the slice aliases the decoder's
// buffer, so it must not outlive it. It exists for sub-decoding (nested
// messages, packed fields, map entries), where every retained value makes
// its own copy at the leaf anyway.
@[direct_array_access]
pub fn (mut d Decoder) read_view() ![]u8 {
	n := d.read_varint()!
	if n > u64(d.buf.len - d.pos) {
		return error('length ${n} exceeds remaining ${d.buf.len - d.pos} bytes')
	}
	start := d.pos
	d.advance(int(n))!
	return d.buf[start..d.pos]
}

// run_len counts the length-delimited fields numbered `field` that sit back
// to back from here, the one whose tag was just read included, without
// consuming input. Encoders write a repeated field as one run, so generated
// decode reserves the whole run before appending to it instead of regrowing
// the array as it goes. An element that does not fit ends the count; the
// decode that follows reports it.
@[direct_array_access]
pub fn (d &Decoder) run_len(field u32) int {
	tag := (u64(field) << 3) | 2
	mut p := d.pos
	mut n := 0
	for {
		mut len := u64(0)
		mut shift := u32(0)
		for {
			if u64(p) >= u64(d.buf.len) || shift > 63 {
				return n
			}
			b := d.buf[p]
			p++
			len |= u64(b & 0x7f) << shift
			if b & 0x80 == 0 {
				break
			}
			shift += 7
		}
		if len > u64(d.buf.len - p) {
			return n
		}
		p += int(len)
		n++
		mut t := u64(0)
		shift = 0
		for {
			if u64(p) >= u64(d.buf.len) || shift > 28 {
				return n
			}
			b := d.buf[p]
			p++
			t |= u64(b & 0x7f) << shift
			if b & 0x80 == 0 {
				break
			}
			shift += 7
		}
		if t != tag {
			return n
		}
	}
	return n
}

// varint_count is the number of varints in a packed payload: one per byte
// without the continuation bit.
@[direct_array_access]
pub fn varint_count(b []u8) int {
	mut n := 0
	for i in 0 .. b.len {
		n += int(b[i] >> 7 ^ 1)
	}
	return n
}

// proto3 strings must be UTF-8. protobuf-go and protoc refuse anything else,
// so passing it through would let two parsers disagree on the same bytes.
pub fn (mut d Decoder) read_string() !string {
	v := d.read_view()!
	if !valid_utf8(v) {
		return error('string field contains invalid UTF-8')
	}
	// bytestr copies, so the view never escapes
	return v.bytestr()
}

// read_string_view is read_string without the copy: the string aliases the
// decoder's buffer, so it must not outlive it. Generated code reads a map key
// this way, because the map makes its own copy of a key it stores.
pub fn (mut d Decoder) read_string_view() !string {
	v := d.read_view()!
	if !valid_utf8(v) {
		return error('string field contains invalid UTF-8')
	}
	return unsafe { tos(v.data, v.len) }
}

// strings are mostly ASCII: clear eight bytes per branch, and hand only what
// follows the first high byte (a rune start, or invalid) to vlib's DFA
@[direct_array_access]
fn valid_utf8(b []u8) bool {
	mut i := 0
	for i + 8 <= b.len {
		if (b[i] | b[i + 1] | b[i + 2] | b[i + 3] | b[i + 4] | b[i + 5] | b[i + 6] | b[i + 7]) & 0x80 != 0 {
			break
		}
		i += 8
	}
	for i < b.len && b[i] < 0x80 {
		i++
	}
	if i == b.len {
		return true
	}
	return validate.utf8_data(unsafe { &b[i] }, b.len - i)
}

// int32/int64 arrive sign-extended to 64 bits; truncation restores them. The
// i32 cast is what truncates: `int` is 64-bit on 64-bit targets since
// vlang/v#28293, so casting straight to it would keep the upper bits.
pub fn (mut d Decoder) read_int32() !int {
	return int(i32(d.read_varint()!))
}

pub fn (mut d Decoder) read_int64() !i64 {
	return i64(d.read_varint()!)
}

pub fn (mut d Decoder) read_uint32() !u32 {
	return u32(d.read_varint()!)
}

pub fn (mut d Decoder) read_uint64() !u64 {
	return d.read_varint()!
}

pub fn (mut d Decoder) read_sint32() !int {
	// sint32 truncates the wire varint to 32 bits BEFORE zigzag-decoding, per
	// protoc; bits above 32 must not survive into the result (else a value like
	// 0x1_FFFFFFFD would decode to 1 instead of -2147483647)
	return int(zigzag_decode(u64(u32(d.read_varint()!))))
}

pub fn (mut d Decoder) read_sint64() !i64 {
	return zigzag_decode(d.read_varint()!)
}

pub fn (mut d Decoder) read_sfixed32() !int {
	// via i32 so the sign bit survives the widening to a 64-bit `int`
	return int(i32(d.read_fixed32()!))
}

pub fn (mut d Decoder) read_sfixed64() !i64 {
	return i64(d.read_fixed64()!)
}

pub fn (mut d Decoder) read_bool() !bool {
	return d.read_varint()! != 0
}

pub fn (mut d Decoder) read_float() !f32 {
	return math.f32_from_bits(d.read_fixed32()!)
}

pub fn (mut d Decoder) read_double() !f64 {
	return math.f64_from_bits(d.read_fixed64()!)
}

pub fn (mut d Decoder) skip(wt WireType) ! {
	match wt {
		.varint {
			_ := d.read_varint()!
		}
		.fixed64 {
			d.advance(8)!
		}
		.len_delim {
			n := d.read_varint()!
			if n > u64(d.buf.len - d.pos) {
				return error('length ${n} exceeds remaining ${d.buf.len - d.pos} bytes')
			}
			d.advance(int(n))!
		}
		.fixed32 {
			d.advance(4)!
		}
	}
}

// advance is the length guard behind read_view/read_fixed*/skip; inlined so
// the check folds into each caller instead of paying a call per field.
@[inline]
fn (mut d Decoder) advance(n int) ! {
	if n < 0 || d.pos < 0 || n > d.buf.len - d.pos {
		return error('truncated: need ${n} bytes, have ${d.buf.len - d.pos}')
	}
	d.pos += n
}
