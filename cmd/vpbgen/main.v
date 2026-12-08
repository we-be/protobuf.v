// vpbgen: generate V encode/decode code from a proto3 file.
//
//   v run cmd/vpbgen [-m module_name] [-I dir]... [-json] [-o out_pb.v] [-grpc out_grpc.v] schema.proto
//
// Imports resolve against -I dirs in order, then the schema's own
// directory, then embedded google/protobuf well-known types; the output
// is self-contained (imported types are generated too). Writes to stdout
// when -o is omitted. -grpc additionally emits gRPC client stubs for the
// file's services (same module as the message code; the generated file
// imports the `grpc` module). -json adds canonical-JSON (protojson)
// methods to the generated messages. Output is v fmt'd when possible.
module main

import os
import protobuf.gen

@[noreturn]
fn fail(msg string) {
	eprintln(msg)
	exit(1)
}

fn arg_val(args []string, i int) string {
	if i + 1 >= args.len {
		fail('missing value after ${args[i]}')
	}
	return args[i + 1]
}

fn write_out(path string, code string) {
	os.write_file(path, code) or { fail('cannot write ${path}: ${err}') }
	vexe := os.getenv('VEXE')
	if vexe != '' {
		os.exec([vexe, 'fmt', '-w', path])
	}
	eprintln('generated ${path}')
}

fn main() {
	args := os.args[1..]
	mut mod := 'main'
	mut out := ''
	mut grpc_out := ''
	mut input := ''
	mut inc := []string{}
	mut json := false
	mut i := 0
	for i < args.len {
		match args[i] {
			'-m' {
				mod = arg_val(args, i)
				i += 2
			}
			'-I' {
				inc << arg_val(args, i)
				i += 2
			}
			'-json' {
				json = true
				i++
			}
			'-o' {
				out = arg_val(args, i)
				i += 2
			}
			'-grpc' {
				grpc_out = arg_val(args, i)
				i += 2
			}
			else {
				if input != '' {
					fail('usage: vpbgen [-m module] [-o out.v] [-grpc out_grpc.v] file.proto')
				}
				input = args[i]
				i++
			}
		}
	}
	if input == '' {
		fail('usage: vpbgen [-m module] [-o out.v] [-grpc out_grpc.v] file.proto')
	}
	fs := gen.load(input, gen.LoadOpts{ paths: inc }) or { fail(err.msg()) }
	code := gen.generate_set(fs, gen.GenOpts{ module_name: mod, json: json }) or {
		fail('${input}: ${err.msg()}')
	}
	gcode := if grpc_out != '' {
		gen.generate_grpc_set(fs, gen.GenOpts{ module_name: mod, json: json }) or {
			fail('${input}: ${err.msg()}')
		}
	} else {
		''
	}
	if out == '' {
		print(code)
	} else {
		write_out(out, code)
	}
	if grpc_out != '' {
		write_out(grpc_out, gcode)
	}
}
