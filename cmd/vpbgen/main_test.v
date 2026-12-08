module main

import os

struct CliResult {
	status int
	stdout string
	stderr string
}

fn cli_fixture(name string, schema string) !string {
	dir := os.join_path(os.temp_dir(), 'vpbgen_cli_${name}_${os.getpid()}')
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, 'schema.proto'), schema)!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	res := os.exec([vexe, '-o', os.join_path(dir, 'vpbgen'), os.join_path(@VMODROOT, 'cmd', 'vpbgen')])
	if res.exit_code != 0 {
		return error(res.output)
	}
	return dir
}

fn run_cli(dir string, args []string) CliResult {
	mut p := os.new_process(os.join_path(dir, 'vpbgen'))
	defer { p.close() }
	p.set_args(args)
	p.set_redirect_stdio()
	p.run()
	stdout := p.stdout_slurp()
	stderr := p.stderr_slurp()
	p.wait()
	return CliResult{p.code, stdout, stderr}
}

fn test_grpc_file_keeps_stdout_compilable() ! {
	dir := cli_fixture('stdout', 'syntax = "proto3"; message Req {} service Svc { rpc Do(Req) returns (Req); }')!
	defer { os.rmdir_all(dir) or {} }
	res := run_cli(dir, ['-grpc', os.join_path(dir, 'schema_grpc.v'),
		os.join_path(dir, 'schema.proto')])
	assert res.status == 0, res.stderr
	// This check needs only protobuf; the companion file imports grpc.
	edir := os.join_path(dir, 'e2e')
	os.mkdir_all(edir)!
	os.write_file(os.join_path(edir, 'schema_pb.v'), res.stdout)!
	os.write_file(os.join_path(edir, 'main.v'), 'fn main() {}')!
	vexe := os.getenv_opt('VEXE') or { 'v' }
	compiled := os.exec([vexe, '-o', os.join_path(dir, 'program'), edir])
	assert compiled.exit_code == 0, compiled.output
}

fn test_failed_grpc_generation_preserves_output_file() ! {
	dir := cli_fixture('file_failure', 'syntax = "proto3"; message Req {}')!
	defer { os.rmdir_all(dir) or {} }
	out := os.join_path(dir, 'schema_pb.v')
	os.write_file(out, 'previous output')!
	res := run_cli(dir, ['-o', out, '-grpc', os.join_path(dir, 'schema_grpc.v'),
		os.join_path(dir, 'schema.proto')])
	assert res.status != 0
	assert os.read_file(out)! == 'previous output'
	assert !os.exists(os.join_path(dir, 'schema_grpc.v'))
}

fn test_failed_grpc_generation_writes_no_stdout() ! {
	dir := cli_fixture('stdout_failure', 'syntax = "proto3"; message Req {}')!
	defer { os.rmdir_all(dir) or {} }
	res := run_cli(dir, ['-grpc', os.join_path(dir, 'schema_grpc.v'),
		os.join_path(dir, 'schema.proto')])
	assert res.status != 0
	assert res.stdout == ''
}
