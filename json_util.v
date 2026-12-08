module protobuf

import json2
import encoding.base64
import encoding.utf8
import math
import strconv
import time

// Runtime support for the generated canonical-JSON (protojson) methods.
// Parsers are tolerant the way the spec demands: 64-bit ints arrive as
// numbers or strings, floats as numbers or "NaN"/"Infinity" strings,
// bytes as standard or URL-safe base64.

// Bound recursive JSON processing on untrusted input.
pub const json_max_depth = 1000

// Any resolution retains a decoded copy of each enclosing payload.
pub const json_max_any_depth = 100

// json_parse yields plain json2 values, as code generated before 1.4 expects.
pub fn json_parse(src string) !json2.Any {
	return json_parse_as(src, false)
}

// json_parse_exact keeps the text of a number that is not an exact 64-bit
// integer (see json_is_number), so an integer field never sees a rounded one.
pub fn json_parse_exact(src string) !json2.Any {
	return json_parse_as(src, true)
}

fn json_parse_as(src string, exact bool) !json2.Any {
	json_precheck(src)!
	mut p := JsonParser{ src: src, exact: exact }
	v := p.value()!
	p.space()
	if p.pos != src.len {
		return error('protojson: trailing JSON data')
	}
	return v
}

// Reject excessive nesting before entering the recursive scanner.
fn json_precheck(src string) ! {
	mut depth := 0
	mut in_str := false
	mut esc := false
	for c in src {
		if in_str {
			if esc {
				esc = false
			} else if c == `\\` {
				esc = true
			} else if c == `"` {
				in_str = false
			}
			continue
		}
		match c {
			`"` {
				in_str = true
			}
			`{`, `[` {
				depth++
				if depth > json_max_depth {
					return error('protojson: nesting deeper than ${json_max_depth}')
				}
			}
			`}`, `]` {
				depth--
				if depth < 0 {
					return error('protojson: unbalanced brackets')
				}
			}
			else {}
		}
	}
	if depth != 0 || in_str {
		return error('protojson: truncated document')
	}
}

struct JsonParser {
	src   string
	exact bool
mut:
	pos int
}

fn (mut p JsonParser) space() {
	for p.pos < p.src.len && p.src[p.pos] in [` `, `\t`, `\r`, `\n`] { p.pos++ }
}

fn (mut p JsonParser) take(c u8) bool {
	p.space()
	if p.pos < p.src.len && p.src[p.pos] == c {
		p.pos++
		return true
	}
	return false
}

fn (mut p JsonParser) value() !json2.Any {
	p.space()
	if p.pos >= p.src.len { return error('protojson: missing value') }
	match p.src[p.pos] {
		`"` { return json2.Any(p.string_token()!) }
		`{` {
			p.pos++
			mut obj := map[string]json2.Any{}
			if p.take(`}`) { return json2.Any(obj) }
			for {
				key := p.string_token()!
				if key in obj { return error('protojson: duplicate object key') }
				if !p.take(`:`) { return error('protojson: missing colon') }
				obj[key] = p.value()!
				if p.take(`}`) { break }
				if !p.take(`,`) { return error('protojson: missing comma') }
			}
			return json2.Any(obj)
		}
		`[` {
			p.pos++
			mut arr := []json2.Any{}
			if p.take(`]`) { return json2.Any(arr) }
			for {
				arr << p.value()!
				if p.take(`]`) { break }
				if !p.take(`,`) { return error('protojson: missing comma') }
			}
			return json2.Any(arr)
		}
		else {
			start := p.pos
			for p.pos < p.src.len && p.src[p.pos] !in [` `, `\t`, `\r`, `\n`, `,`, `]`, `}`] {
				p.pos++
			}
			s := p.src[start..p.pos]
			match s {
				'true' { return json2.Any(true) }
				'false' { return json2.Any(false) }
				'null' { return json2.Any(json2.Null{}) }
				else {}
			}
			if !is_json_number(s) { return error('protojson: invalid number') }
			if v := json_key_i64(s) {
				if v == 0 && s.starts_with('-') { return json2.Any(strconv.atof64(s)!) }
				return json2.Any(v)
			}
			if v := json_key_u64(s) { return json2.Any(v) }
			if !p.exact {
				f := strconv.atof64(s)!
				if math.is_nan(f) || math.is_inf(f, 0) {
					return error('protojson: number out of float range')
				}
				return json2.Any(f)
			}
			// time.Time cannot originate from a JSON token, so object data cannot forge this marker.
			return json2.Any({
				'\x00number': json2.Any(s.clone())
				'\x00marker': json2.Any(time.Time{})
			})
		}
	}
}

fn (mut p JsonParser) hex4() !rune {
	if p.pos + 4 > p.src.len { return error('protojson: truncated unicode escape') }
	mut v := rune(0)
	for c in p.src[p.pos..p.pos + 4] {
		v <<= 4
		match c {
			`0`...`9` { v += c - `0` }
			`a`...`f` { v += c - `a` + 10 }
			`A`...`F` { v += c - `A` + 10 }
			else { return error('protojson: invalid unicode escape') }
		}
	}
	p.pos += 4
	return v
}

fn (mut p JsonParser) string_token() !string {
	if !p.take(`"`) { return error('protojson: expected string') }
	mut out := []u8{}
	for p.pos < p.src.len {
		c := p.src[p.pos]
		p.pos++
		if c == `"` {
			s := out.bytestr()
			if !utf8.validate_str(s) { return error('protojson: invalid UTF-8') }
			return s
		}
		if c < 0x20 { return error('protojson: control character in string') }
		if c != `\\` {
			out << c
			continue
		}
		if p.pos >= p.src.len { return error('protojson: truncated escape') }
		esc := p.src[p.pos]
		p.pos++
		match esc {
			`"`, `\\`, `/` { out << esc }
			`b` { out << u8(8) }
			`f` { out << u8(12) }
			`n` { out << `\n` }
			`r` { out << `\r` }
			`t` { out << `\t` }
			`u` {
				mut r := p.hex4()!
				if r >= 0xd800 && r <= 0xdbff {
					if p.pos + 2 > p.src.len || p.src[p.pos..p.pos + 2] != '\\u' {
						return error('protojson: missing low surrogate')
					}
					p.pos += 2
					lo := p.hex4()!
					if lo < 0xdc00 || lo > 0xdfff {
						return error('protojson: invalid low surrogate')
					}
					r = 0x10000 + ((r - 0xd800) << 10) + lo - 0xdc00
				} else if r >= 0xdc00 && r <= 0xdfff {
					return error('protojson: unpaired low surrogate')
				}
				out << r.str().bytes()
			}
			else { return error('protojson: invalid escape') }
		}
	}
	return error('protojson: unterminated string')
}

// validates the JSON number grammar: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
fn is_json_number(s string) bool {
	mut i := 0
	n := s.len
	if i < n && s[i] == `-` {
		i++
	}
	if i >= n {
		return false
	}
	if s[i] == `0` {
		i++
	} else if s[i] >= `1` && s[i] <= `9` {
		for i < n && s[i] >= `0` && s[i] <= `9` {
			i++
		}
	} else {
		return false
	}
	if i < n && s[i] == `.` {
		i++
		if i >= n || !(s[i] >= `0` && s[i] <= `9`) {
			return false
		}
		for i < n && s[i] >= `0` && s[i] <= `9` {
			i++
		}
	}
	if i < n && (s[i] == `e` || s[i] == `E`) {
		i++
		if i < n && (s[i] == `+` || s[i] == `-`) {
			i++
		}
		if i >= n || !(s[i] >= `0` && s[i] <= `9`) {
			return false
		}
		for i < n && s[i] >= `0` && s[i] <= `9` {
			i++
		}
	}
	return i == n
}

fn json_number_literal(a json2.Any) ?string {
	if a is map[string]json2.Any {
		if a.len != 2 { return none }
		marker := a['\x00marker'] or { return none }
		lit := a['\x00number'] or { return none }
		if marker is time.Time && lit is string { return lit }
	}
	return none
}

pub fn json_is_number(a json2.Any) bool {
	if _ := json_number_literal(a) { return true }
	return false
}

pub fn json_object(a json2.Any) !map[string]json2.Any {
	if json_is_number(a) { return error('protojson: expected object, got number') }
	if a is map[string]json2.Any {
		return a
	}
	return error('protojson: expected object, got ${a.type_name()}')
}

pub fn json_array(a json2.Any) ![]json2.Any {
	if a is []json2.Any {
		return a
	}
	return error('protojson: expected array, got ${a.type_name()}')
}

pub fn json_stringv(a json2.Any) !string {
	if a is string {
		if !utf8.validate_str(a) { return error('protojson: invalid UTF-8') }
		return a.clone()
	}
	return error('protojson: expected string, got ${a.type_name()}')
}

pub fn json_boolv(a json2.Any) !bool {
	if a is bool {
		return a
	}
	return error('protojson: expected bool, got ${a.type_name()}')
}

pub fn json_intv(a json2.Any) !i64 {
	if lit := json_number_literal(a) { return json_key_i64(lit) }
	match a {
		i64 {
			return a
		}
		int {
			return a
		}
		i32 {
			return i64(a)
		}
		i16 {
			return i64(a)
		}
		i8 {
			return i64(a)
		}
		u8 {
			return i64(a)
		}
		u16 {
			return i64(a)
		}
		u32 {
			return i64(a)
		}
		u64 {
			if a > 9223372036854775807 {
				return error('protojson: integer out of i64 range')
			}
			return i64(a)
		}
		f64 {
			// casting non-finite or out-of-range floats to i64 is UB in C
			if math.is_nan(a) || math.is_inf(a, 0) || a < -9.223372036854776e18
				|| a >= 9.223372036854776e18 {
				return error('protojson: number out of integer range')
			}
			if a != f64(i64(a)) {
				return error('protojson: expected integer, got fraction')
			}
			return i64(a)
		}
		f32 {
			return json_intv(json2.Any(f64(a)))
		}
		string {
			return json_key_i64(a)
		}
		else {
			return error('protojson: expected integer, got ${a.type_name()}')
		}
	}
}

pub fn json_uintv(a json2.Any) !u64 {
	if lit := json_number_literal(a) { return json_key_u64(lit) }
	match a {
		u64 {
			return a
		}
		u32 {
			return u64(a)
		}
		u16 {
			return u64(a)
		}
		u8 {
			return u64(a)
		}
		i64, int, i32, i16, i8 {
			v := json_intv(a)!
			if v < 0 {
				return error('protojson: negative value for unsigned field')
			}
			return u64(v)
		}
		f64 {
			if math.is_nan(a) || math.is_inf(a, 0) || a < 0 || a >= 1.8446744073709552e19 {
				return error('protojson: number out of unsigned range')
			}
			if a != f64(u64(a)) {
				return error('protojson: expected unsigned integer')
			}
			return u64(a)
		}
		f32 {
			return json_uintv(json2.Any(f64(a)))
		}
		string {
			return json_key_u64(a)
		}
		else {
			return error('protojson: expected unsigned integer, got ${a.type_name()}')
		}
	}
}

pub fn json_floatv(a json2.Any) !f64 {
	if lit := json_number_literal(a) {
		v := strconv.atof64(lit)!
		if math.is_nan(v) || math.is_inf(v, 0) {
			return error('protojson: number out of float range')
		}
		return v
	}
	match a {
		f64 {
			return a
		}
		f32 {
			return f64(a)
		}
		i64 {
			return f64(a)
		}
		int {
			return f64(a)
		}
		i32 {
			return f64(a)
		}
		i16 {
			return f64(a)
		}
		i8 {
			return f64(a)
		}
		u64 {
			return f64(a)
		}
		u32 {
			return f64(a)
		}
		u16 {
			return f64(a)
		}
		u8 {
			return f64(a)
		}
		string {
			match a {
				'NaN' {
					return math.nan()
				}
				'Infinity' {
					return math.inf(1)
				}
				'-Infinity' {
					return math.inf(-1)
				}
				else {
					return strconv.atof64(a) or {
						return error('protojson: bad float string `${a}`')
					}
				}
			}
		}
		else {
			return error('protojson: expected number, got ${a.type_name()}')
		}
	}
}

// float fields reject a finite JSON number that overflows f32; only the
// explicit "Infinity"/"-Infinity"/"NaN" strings may yield a non-finite float
pub fn json_f32v(a json2.Any) !f32 {
	v := json_floatv(a)!
	f := f32(v)
	if math.is_inf(f, 0) && !math.is_inf(v, 0) {
		return error('protojson: value out of float range')
	}
	return f
}

// double fields: a non-finite result from a JSON number (as opposed to the
// string spellings) means the literal overflowed the double range
pub fn json_f64v(a json2.Any) !f64 {
	if a is string {
		return json_floatv(a)!
	}
	v := json_floatv(a)!
	if math.is_nan(v) || math.is_inf(v, 0) {
		return error('protojson: value out of double range')
	}
	return v
}

fn json_decimal_digits(s string) !int {
	mut n := 0
	if s == '' { return error('protojson: missing digits') }
	for c in s {
		if c < `0` || c > `9` { return error('protojson: expected decimal digits') }
		n = n * 10 + int(c - `0`)
	}
	return n
}

// Validate the whole RFC3339 token before computing the UTC instant.
pub fn parse_timestamp_rfc3339(s string) !(i64, int) {
	if s.len < 20 || s[4] != `-` || s[7] != `-` || s[10] != `T`
		|| s[13] != `:` || s[16] != `:` {
		return error('protojson: invalid timestamp')
	}
	year := json_decimal_digits(s[..4])!
	month := json_decimal_digits(s[5..7])!
	day := json_decimal_digits(s[8..10])!
	hour := json_decimal_digits(s[11..13])!
	minute := json_decimal_digits(s[14..16])!
	second := json_decimal_digits(s[17..19])!
	if year < 1 || day < 1 || day > time.days_in_month(month, year)!
		|| hour > 23 || minute > 59 || second > 59 {
		return error('protojson: invalid timestamp fields')
	}
	mut pos := 19
	mut nanos := 0
	if s[pos] == `.` {
		pos++
		start := pos
		for pos < s.len && s[pos] >= `0` && s[pos] <= `9` { pos++ }
		n := pos - start
		if n < 1 || n > 9 { return error('protojson: invalid timestamp fraction') }
		nanos = json_decimal_digits(s[start..pos])!
		for _ in n .. 9 { nanos *= 10 }
	}
	mut offset := 0
	if pos + 1 == s.len && s[pos] == `Z` {
	} else if pos + 6 == s.len && s[pos] in [`+`, `-`] && s[pos + 3] == `:` {
		oh := json_decimal_digits(s[pos + 1..pos + 3])!
		om := json_decimal_digits(s[pos + 4..])!
		if oh > 23 || om > 59 { return error('protojson: invalid timestamp offset') }
		offset = (oh * 60 + om) * 60
		if s[pos] == `-` { offset = -offset }
	} else {
		return error('protojson: invalid timestamp zone')
	}
	t := time.new(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
	secs := t.unix() - offset
	if secs < -62135596800 || secs > 253402300799 {
		return error('protojson: timestamp out of range')
	}
	return secs, nanos
}

// Duration has its own decimal grammar; integer-field exponent forms do not apply.
pub fn parse_duration(s string) !(i64, int) {
	if s.len < 2 || !s.ends_with('s') { return error('protojson: bad duration') }
	neg := s.starts_with('-')
	body := s[if neg { 1 } else { 0 }..s.len - 1]
	parts := body.split('.')
	if parts.len > 2 || parts[0] == '' { return error('protojson: bad duration') }
	mut secs := i64(0)
	for c in parts[0] {
		if c < `0` || c > `9` { return error('protojson: bad duration seconds') }
		secs = secs * 10 + i64(c - `0`)
		if secs > 315576000000 { return error('protojson: duration out of range') }
	}
	mut nanos := 0
	if parts.len == 2 {
		if parts[1].len < 1 || parts[1].len > 9 { return error('protojson: bad duration fraction') }
		for c in parts[1] {
			if c < `0` || c > `9` { return error('protojson: bad duration fraction') }
			nanos = nanos * 10 + int(c - `0`)
		}
		for _ in parts[1].len .. 9 { nanos *= 10 }
	}
	return if neg { -secs } else { secs }, if neg { -nanos } else { nanos }
}

// json_bytesv reads a bytes field: base64 in the standard or the URL-safe
// alphabet, padded or not, which is what the protojson spec has a parser
// accept. The string is checked before it is decoded because vlib's
// base64.decode checks nothing — it looks every byte up in a table that ends
// at `z`, so a byte past that reads beyond the table and any other stray byte
// counts as zero bits. Either way a malformed string came back as bytes nobody
// sent, where Go's protojson refuses it.
pub fn json_bytesv(a json2.Any) ![]u8 {
	s := json_stringv(a)!
	// padding only ever completes the last quantum, so it is one or two `=`
	// closing a string whose length is a multiple of four
	mut n := s.len
	if n > 0 && n % 4 == 0 && s[n - 1] == `=` {
		n -= if s[n - 2] == `=` { 2 } else { 1 }
	}
	mut url_safe := false
	for i in 0 .. n {
		c := s[i]
		if c == `-` || c == `_` {
			url_safe = true
		} else if !(c.is_alnum() || c == `+` || c == `/`) {
			return error('protojson: invalid base64 `${s}`')
		}
	}
	// a lone trailing character carries six bits, which is not a byte
	if n % 4 == 1 {
		return error('protojson: invalid base64 `${s}`')
	}
	if !url_safe && s.len % 4 == 0 {
		return base64.decode(s)
	}
	// vlib decodes the standard alphabet only, and nothing at all unpadded
	mut std := s[..n]
	if url_safe {
		std = std.replace_each(['-', '+', '_', '/'])
	}
	return base64.decode(std + '='.repeat((4 - n % 4) % 4))
}

pub fn json_int32v(a json2.Any) !int {
	v := json_intv(a)!
	if v < -2147483648 || v > 2147483647 {
		return error('protojson: value ${v} out of int32 range')
	}
	return int(v)
}

pub fn json_uint32v(a json2.Any) !u32 {
	v := json_uintv(a)!
	if v > 4294967295 {
		return error('protojson: value ${v} out of uint32 range')
	}
	return u32(v)
}

// FieldMask paths: snake_case segments <-> lowerCamel segments.
pub fn json_camel_path(p string) string {
	mut out := []u8{cap: p.len}
	mut up := false
	for c in p {
		if c == `_` {
			up = true
			continue
		}
		out << if up && c >= `a` && c <= `z` { c - 32 } else { c }
		up = false
	}
	return out.bytestr()
}

pub fn json_snake_path(p string) string {
	mut out := []u8{cap: p.len}
	for c in p {
		if c >= `A` && c <= `Z` {
			out << `_`
			out << c + 32
		} else {
			out << c
		}
	}
	return out.bytestr()
}

fn json_valid_path(p string) bool {
	mut start := true
	for c in p {
		if c == `.` {
			if start { return false }
			start = true
			continue
		}
		letter := c == `_` || (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)
		if !letter && (start || c < `0` || c > `9`) { return false }
		start = false
	}
	return !start
}

pub fn json_camel_path_checked(p string) !string {
	camel := json_camel_path(p)
	if !json_valid_path(p) || json_snake_path(camel) != p {
		return error('protojson: irreversible FieldMask path')
	}
	return camel
}

pub fn json_snake_path_checked(p string) !string {
	snake := json_snake_path(p)
	if p.contains('_') || !json_valid_path(snake) {
		return error('protojson: invalid FieldMask path')
	}
	return snake
}

// map keys arrive as strings regardless of the proto key type
// Normalize decimal/exponent spellings without rounding through a float.
fn json_integer_text(k string) !string {
	if !is_json_number(k) {
		return error('protojson: invalid integer')
	}
	neg := k.starts_with('-')
	body := if neg { k[1..] } else { k }
	parts := body.to_lower().split('e')
	mut exp := i64(0)
	if parts.len == 2 {
		// Saturation is enough: a nonzero integer cannot need this many digits.
		for c in parts[1].trim_left('+-') {
			exp = if exp < 1000000 { exp * 10 + i64(c - `0`) } else { exp }
		}
		if parts[1].starts_with('-') { exp = -exp }
	}
	mantissa := parts[0].split('.')
	mut digits := mantissa.join('')
	if mantissa.len == 2 { exp -= mantissa[1].len }
	digits = digits.trim_left('0')
	if digits == '' { return '0' }
	if exp < 0 {
		if -exp >= digits.len { return error('protojson: fractional integer') }
		cut := digits.len + int(exp)
		for c in digits[cut..] {
			if c != `0` { return error('protojson: fractional integer') }
		}
		digits = digits[..cut]
	} else {
		if exp + digits.len > 20 { return error('protojson: integer out of range') }
		digits += '0'.repeat(int(exp))
	}
	return if neg { '-' + digits } else { digits }
}

pub fn json_key_i64(k string) !i64 {
	s := json_integer_text(k)!
	v := strconv.parse_int(s, 10, 64)!
	if v.str() != s { return error('protojson: integer out of range') }
	return v
}

pub fn json_key_u64(k string) !u64 {
	s := json_integer_text(k)!
	if s.starts_with('-') { return error('protojson: negative unsigned integer') }
	v := strconv.parse_uint(s, 10, 64)!
	if v.str() != s { return error('protojson: unsigned integer out of range') }
	return v
}

// Map keys use integer syntax, unlike scalar values with decimal/exponent forms.
fn json_map_integer_text(k string, signed bool) !string {
	mut body := k
	neg := body.starts_with('-')
	if body.starts_with('+') || (signed && neg) { body = body[1..] }
	if body == '' { return error('protojson: empty integer key') }
	for c in body {
		if c < `0` || c > `9` { return error('protojson: invalid integer key') }
	}
	digits := body.trim_left('0')
	if digits == '' { return '0' }
	return if neg { '-' + digits } else { digits }
}

pub fn json_map_key_i64(k string) !i64 {
	return json_key_i64(json_map_integer_text(k, true)!)
}

pub fn json_map_key_u64(k string) !u64 {
	return json_key_u64(json_map_integer_text(k, false)!)
}

pub fn json_key_bool(k string) !bool {
	return match k {
		'true' { true }
		'false' { false }
		else { return error('protojson: invalid bool key') }
	}
}

pub fn json_str_out(s string) !json2.Any {
	if !utf8.validate_str(s) { return error('protojson: invalid UTF-8') }
	return json2.Any(s)
}

// emission: 64-bit ints are JSON strings (JS numbers lose precision),
// non-finite floats are the spec's string spellings
pub fn json_i64(v i64) json2.Any {
	return json2.Any(v.str())
}

pub fn json_u64(v u64) json2.Any {
	return json2.Any(v.str())
}

pub fn json_f64(v f64) json2.Any {
	if math.is_nan(v) {
		return json2.Any('NaN')
	}
	if math.is_inf(v, 1) {
		return json2.Any('Infinity')
	}
	if math.is_inf(v, -1) {
		return json2.Any('-Infinity')
	}
	return json2.Any(v)
}

pub fn json_f32(v f32) json2.Any {
	if math.is_nan(f64(v)) {
		return json2.Any('NaN')
	}
	if math.is_inf(f64(v), 1) {
		return json2.Any('Infinity')
	}
	if math.is_inf(f64(v), -1) {
		return json2.Any('-Infinity')
	}
	return json2.Any(v)
}

pub fn json_b64(b []u8) json2.Any {
	return json2.Any(base64.encode(b))
}
