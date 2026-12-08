module gen

import os

// grpc is optional so generator tests also run without the transport module.
fn test_grpc_stub_structure() ! {
	f := parse('syntax = "proto3";
package kv;
service KV {
	rpc Get (GetRequest) returns (GetResponse);
	rpc WatchAll (GetRequest) returns (stream GetResponse);
	rpc PutAll (stream GetRequest) returns (GetResponse);
	rpc Chat (stream GetRequest) returns (stream GetResponse);
}
message GetRequest { string key = 1; }
message GetResponse { bytes value = 1; }')!
	code := generate_grpc(f, GenOpts{ module_name: 'kvpb' })!
	assert code.contains('module kvpb')
	assert code.contains('import grpc')
	assert code.contains('pub struct KVClient {')
	// unary
	assert code.contains('pub fn (mut x KVClient) get(req GetRequest, opts ...grpc.CallOption) !grpc.Reply[GetResponse] {')
	assert code.contains("x.c.unary('/kv.KV/Get', req.encode(), ...opts)")
	// server-streaming: one request, the response stream buffered into a list
	assert code.contains('pub fn (mut x KVClient) watch_all(req GetRequest, opts ...grpc.CallOption) !grpc.Reply[[]GetResponse] {')
	assert code.contains("x.c.server_stream('/kv.KV/WatchAll', req.encode(), ...opts)")
	// client-streaming: the request stream buffered into a list, one response
	assert code.contains('pub fn (mut x KVClient) put_all(reqs []GetRequest, opts ...grpc.CallOption) !grpc.Reply[GetResponse] {')
	assert code.contains("x.c.client_stream('/kv.KV/PutAll', bodies, ...opts)")
	// bidirectional streaming stays skipped
	assert code.contains('// rpc Chat skipped: bidirectional streaming is not supported yet')
	assert !code.contains('chat(')
	// handler interface: unary + both streaming signatures
	assert code.contains('pub interface KVHandler {')
	assert code.contains('\tget(mut ctx grpc.ServerContext, req GetRequest) !GetResponse')
	assert code.contains('\twatch_all(mut ctx grpc.ServerContext, req GetRequest) ![]GetResponse')
	assert code.contains('\tput_all(mut ctx grpc.ServerContext, reqs []GetRequest) !GetResponse')
	assert code.contains('pub struct KVService {')
	// Connect dispatch: unary only (streaming paths fall through to found=false)
	assert code.contains('pub fn (mut s KVService) call(path string, codec grpc.Codec, body []u8, mut ctx grpc.ServerContext) !([]u8, bool) {')
	assert code.contains("'/kv.KV/Get' {")
	assert code.contains('s.h.get(mut ctx, req)!')
	// native gRPC dispatch: unary + buffered streaming, message-list in/out
	assert code.contains('pub fn (mut s KVService) grpc_call(path string, reqs [][]u8, mut ctx grpc.ServerContext) !([][]u8, bool) {')
	assert code.contains("'/kv.KV/WatchAll' {")
	assert code.contains("'/kv.KV/PutAll' {")
	// without -json the JSON codec is refused at runtime
	assert code.contains('JSON codec unavailable')
	jcode := generate_grpc_set(FileSet{ root: f, files: [f] }, GenOpts{
		module_name: 'kvpb'
		json:        true
	})!
	assert jcode.contains('GetRequest.from_json(body.bytestr()) or {')
	assert jcode.contains('resp.json()!.bytes()')
}

fn test_grpc_no_package_path() ! {
	f :=
		parse('syntax = "proto3"; service S { rpc Do (M) returns (M); } message M { int32 x = 1; }')!
	code := generate_grpc(f, GenOpts{})!
	assert code.contains("x.c.unary('/S/Do', req.encode(), ...opts)")
}

fn test_grpc_requires_services() {
	f := parse('syntax = "proto3"; message M { int32 x = 1; }') or {
		assert false, err.msg()
		return
	}
	if _ := generate_grpc(f, GenOpts{}) {
		assert false, 'expected error for service-free file'
	}
}

fn test_lowercase_service_type() ! {
	f := parse('syntax = "proto3"; package demo; message Req {} service svc { rpc Hello(Req) returns (Req); }')!
	code := generate_grpc(f, GenOpts{})!
	assert code.contains('pub struct SvcClient {')
	assert code.contains('pub interface SvcHandler {')
	assert code.contains('pub struct SvcService {')
	assert code.contains("'/demo.svc/Hello'")
}

fn test_lowercase_service_compiles_when_grpc_available() ! {
	if !os.exists(os.join_path(os.getenv('VMODULES'), 'grpc', 'v.mod')) {
		return
	}
	f := parse('syntax = "proto3"; package demo; message Req {} service svc { rpc hello(Req) returns (Req); }')!
	dir := os.join_path(os.temp_dir(), 'vpbgen_service_names_${os.getpid()}')
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or {} }
	os.write_file(os.join_path(dir, 'schema_pb.v'), generate(f, GenOpts{})!)!
	os.write_file(os.join_path(dir, 'schema_grpc.v'), generate_grpc(f, GenOpts{})!)!
	os.write_file(os.join_path(dir, 'main.v'), 'fn main() { _ := SvcClient{} }')!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, 'run', dir])
	assert res.exit_code == 0, res.output
}

fn test_service_type_collision() ! {
	f := parse('syntax = "proto3"; message SvcClient {} message Req {} service svc { rpc Hello(Req) returns (Req); }')!
	if _ := generate_grpc(f, GenOpts{}) {
		assert false, 'service type collides with message type'
	}
}

fn test_connect_decode_error_status_structure() ! {
	f := parse('syntax = "proto3"; message Req { int32 n = 1; } service Svc { rpc Get(Req) returns (Req); }')!
	for json in [false, true] {
		code := generate_grpc(f, GenOpts{ json: json })!
		connect := code.all_after('SvcService) call(').all_before('pub fn (mut s SvcService) grpc_call(')
		assert connect.contains('Req.decode(body) or {')
		count := if json { 2 } else { 1 }
		assert connect.count('.invalid_argument') == count
		assert connect.count('message: err.msg()') == count
		if json {
			assert connect.contains('Req.from_json(body.bytestr()) or {')
		}
		native := code.all_after('SvcService) grpc_call(')
		assert native.contains('Req.decode(reqs[0])!')
		assert !native.contains('.invalid_argument')
		client := code.all_before('pub interface SvcHandler')
		assert client.contains('Req.decode(raw.payload)!')
	}
}

fn test_connect_decode_errors_when_grpc_available() ! {
	if !os.exists(os.join_path(os.getenv('VMODULES'), 'grpc', 'v.mod')) {
		return
	}
	f := parse('syntax = "proto3"; message Req { int32 n = 1; } service Svc { rpc Get(Req) returns (Req); }')!
	mut failures := []string{}
	for json in [false, true] {
		dir := os.join_path(os.temp_dir(), 'vpbgen_connect_decode_${json}_${os.getpid()}')
		os.mkdir_all(dir)!
		defer { os.rmdir_all(dir) or {} }
		os.write_file(os.join_path(dir, 'schema_pb.v'), generate(f, GenOpts{ json: json })!)!
		os.write_file(os.join_path(dir, 'schema_grpc.v'), generate_grpc(f, GenOpts{ json: json })!)!
		json_check := if json {
			r'expect_request_error(mut s, .json, "{".bytes())
			expect_request_error(mut s, .json, "{\"n\":\"bad\"}".bytes())'
		} else {
			''
		}
		os.write_file(os.join_path(dir, 'main.v'), 'import grpc
struct Handler {}
fn (mut h Handler) get(mut _ grpc.ServerContext, req Req) !Req {
	if req.n == 42 { return error("handler failure") }
	return req
}
fn expect_request_error(mut s SvcService, codec grpc.Codec, body []u8) {
	mut ctx := grpc.ServerContext{}
	s.call("/Svc/Get", codec, body, mut ctx) or {
		assert err is grpc.StatusError
		if err is grpc.StatusError {
			assert err.status.code == .invalid_argument
			assert err.status.message.len > 0
		}
		return
	}
	assert false, "invalid request accepted"
}
fn expect_native_decode_error(mut s SvcService) {
	mut ctx := grpc.ServerContext{}
	s.grpc_call("/Svc/Get", [[u8(8)]], mut ctx) or {
		assert err !is grpc.StatusError
		return
	}
	assert false, "invalid native request accepted"
}
fn expect_handler_error(mut s SvcService) {
	mut ctx := grpc.ServerContext{}
	s.call("/Svc/Get", .proto, Req{n: 42}.encode(), mut ctx) or {
		assert err !is grpc.StatusError
		return
	}
	assert false, "handler error lost"
}
fn main() {
	mut s := SvcService{h: Handler{}}
	mut ctx := grpc.ServerContext{}
	out, found := s.call("/Svc/Get", .proto, Req{n: 7}.encode(), mut ctx) or { panic(err) }
	assert found
	assert (Req.decode(out) or { panic(err) }).n == 7
	${json_check}
	expect_request_error(mut s, .proto, [u8(8)])
	expect_native_decode_error(mut s)
	expect_handler_error(mut s)
}')!
		vexe := os.getenv_opt('VEXE') or { 'v' }
		res := os.exec([vexe, 'run', dir])
		if res.exit_code != 0 {
			failures << 'json=${json}: ${res.output}'
		}
	}
	assert failures.len == 0, failures.join('\n')
}
