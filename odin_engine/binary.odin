package main

import "base:runtime"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:os"

BINARY_VERSION :: 1
BINARY_STRING_REFERENCE :: u32(0x80000000)

Binary_Writer :: struct {
    data: [dynamic]u8,
    strings: map[string]u32,
}

// Own one file's encoded bytes and string dictionary in its existing arena.
binary_writer_init :: proc(allocator: runtime.Allocator) -> Binary_Writer {
    return Binary_Writer{
        data = make([dynamic]u8, 0, 65536, allocator),
        strings = make(map[string]u32, allocator),
    }
}

// Reject wire lengths that cannot be represented without truncation.
binary_count :: proc(value: int) -> u32 {
    if value < 0 || u64(value) > u64(max(u32)) {
        fmt.eprintln("Odin binary analysis field exceeds its 32-bit length.")
        os.exit(2)
    }
    return u32(value)
}

// Append a single byte or boolean in the explicit wire representation.
binary_write_byte :: proc(writer: ^Binary_Writer, value: u8) {
    append(&writer.data, value)
}

// Append one boolean without depending on Odin's native bool layout.
binary_write_bool :: proc(writer: ^Binary_Writer, value: bool) {
    binary_write_byte(writer, 1 if value else 0)
}

// Append an unsigned 32-bit value in little-endian order.
binary_write_u32 :: proc(writer: ^Binary_Writer, value: u32) {
    append(&writer.data, u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24))
}

// Append an Odin integer as a fixed signed 64-bit little-endian value.
binary_write_int :: proc(writer: ^Binary_Writer, value: int) {
    bits := cast(u64)value
    binary_write_u32(writer, u32(bits))
    binary_write_u32(writer, u32(bits >> 32))
}

// Append a length-prefixed UTF-8 string without dictionary lookup.
binary_write_plain_string :: proc(writer: ^Binary_Writer, value: string) {
    if u64(len(value)) >= u64(BINARY_STRING_REFERENCE) {
        fmt.eprintln("Odin binary analysis string exceeds its dictionary-safe length.")
        os.exit(2)
    }
    binary_write_u32(writer, binary_count(len(value)))
    append(&writer.data, value)
}

// Intern repeated nonempty strings within one file's bounded dictionary.
binary_write_string :: proc(writer: ^Binary_Writer, value: string) {
    if len(value) == 0 {
        binary_write_u32(writer, 0)
        return
    }
    if id, found := writer.strings[value]; found {
        binary_write_u32(writer, BINARY_STRING_REFERENCE | id)
        return
    }
    id := binary_count(len(writer.strings))
    if id >= BINARY_STRING_REFERENCE {
        fmt.eprintln("Odin binary analysis string dictionary exhausted.")
        os.exit(2)
    }
    writer.strings[value] = id
    binary_write_plain_string(writer, value)
}

// Append a string vector with a bounded element count.
binary_write_strings :: proc(writer: ^Binary_Writer, values: []string) {
    binary_write_u32(writer, binary_count(len(values)))
    for value in values {
        binary_write_string(writer, value)
    }
}

// Append an integer vector in field order.
binary_write_ints :: proc(writer: ^Binary_Writer, values: []int) {
    binary_write_u32(writer, binary_count(len(values)))
    for value in values {
        binary_write_int(writer, value)
    }
}

// Append the native initializer register without a JSON representation.
binary_write_register :: proc(
    writer: ^Binary_Writer, value: Initializer_Register_Evidence) {
    binary_write_int(writer, int(value.limit))
    binary_write_int(writer, int(value.high_water))
    binary_write_int(writer, value.declaration_count)
    binary_write_int(writer, value.parameter_count)
    binary_write_int(writer, value.field_count)
}

// Append positional initializer counts in their schema order.
binary_write_positional :: proc(writer: ^Binary_Writer, value: Positional_Counts) {
    binary_write_int(writer, value.structs)
    binary_write_int(writer, value.non_structs)
    binary_write_int(writer, value.unresolved)
    binary_write_int(writer, value.explicit_type)
    binary_write_int(writer, value.declared_type)
    binary_write_int(writer, value.direct_call)
    binary_write_int(writer, value.return_result)
    binary_write_int(writer, value.nested_element)
    binary_write_int(writer, value.named_field)
    binary_write_int(writer, value.assignment_target)
}

// Append one native finding in canonical field order.
binary_write_finding :: proc(writer: ^Binary_Writer, value: Finding) {
    binary_write_string(writer, value.rule_id)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
    binary_write_string(writer, value.message)
    binary_write_string(writer, value.subject)
    binary_write_string(writer, value.operation)
    binary_write_string(writer, value.procedure)
    binary_write_string(writer, value.target)
    binary_write_string(writer, value.allocator_source)
    binary_write_string(writer, value.certainty)
}

// Append parser-backed separator evidence without repeated field names.
binary_write_separator :: proc(writer: ^Binary_Writer, value: Separator_Evidence) {
    binary_write_string(writer, value.kind)
    binary_write_string(writer, value.separator_context)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
    binary_write_int(writer, value.offset)
    binary_write_bool(writer, value.before_eligible)
    binary_write_int(writer, value.before_spaces)
    binary_write_bool(writer, value.before_ascii_spaces)
    binary_write_bool(writer, value.after_eligible)
    binary_write_int(writer, value.after_spaces)
    binary_write_bool(writer, value.after_ascii_spaces)
    binary_write_bool(writer, value.internal_required)
    binary_write_bool(writer, value.internal_adjacent)
}

// Append one initializer field and its executable-line evidence.
binary_write_initializer_field :: proc(
    writer: ^Binary_Writer, value: Initializer_Field_Evidence) {
    binary_write_int(writer, value.start_offset)
    binary_write_int(writer, value.end_offset)
    binary_write_bool(writer, value.simple)
    binary_write_int(writer, value.aggregate_offset)
    binary_write_ints(writer, value.code_lines[:])
}

// Append one initializer and its bounded field vector.
binary_write_initializer :: proc(writer: ^Binary_Writer, value: Initializer_Evidence) {
    binary_write_int(writer, value.start_offset)
    binary_write_int(writer, value.open_offset)
    binary_write_int(writer, value.end_offset)
    binary_write_int(writer, value.start_line)
    binary_write_int(writer, value.end_line)
    binary_write_bool(writer, value.valid)
    binary_write_int(writer, value.shell_lines)
    binary_write_u32(writer, binary_count(len(value.fields)))
    for field in value.fields {
        binary_write_initializer_field(writer, field)
    }
}

// Append parser-backed procedure metrics and flat-switch evidence.
binary_write_procedure :: proc(writer: ^Binary_Writer, value: Procedure_Metric) {
    binary_write_string(writer, value.name)
    binary_write_int(writer, value.start_line)
    binary_write_int(writer, value.end_line)
    binary_write_int(writer, value.parameter_count)
    binary_write_int(writer, value.return_count)
    binary_write_int(writer, value.cyclomatic_complexity)
    binary_write_bool(writer, value.documented)
    binary_write_string(writer, value.documentation)
    binary_write_int(writer, value.start_offset)
    binary_write_int(writer, value.end_offset)
    binary_write_bool(writer, value.flat_switch_candidate)
    binary_write_ints(writer, value.flat_switch_outside_lines[:])
}

// Append one explicit declaration symbol and its flags.
binary_write_symbol :: proc(writer: ^Binary_Writer, value: Declaration_Symbol) {
    binary_write_string(writer, value.name)
    binary_write_string(writer, value.kind)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
    binary_write_bool(writer, value.is_struct)
    binary_write_bool(writer, value.is_init)
    binary_write_bool(writer, value.is_rodata)
}

// Append one import binding in canonical field order.
binary_write_import :: proc(writer: ^Binary_Writer, value: Import_Edge) {
    binary_write_string(writer, value.target)
    binary_write_string(writer, value.binding)
    binary_write_bool(writer, value.is_using)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
}

// Append one parser-visible reference without repeated field names.
binary_write_reference :: proc(writer: ^Binary_Writer, value: Reference_Record) {
    binary_write_string(writer, value.name)
    binary_write_string(writer, value.scope)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
}

// Append one explicit call edge in canonical field order.
binary_write_call :: proc(writer: ^Binary_Writer, value: Call_Edge) {
    binary_write_string(writer, value.caller)
    binary_write_string(writer, value.callee)
    binary_write_string(writer, value.kind)
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
}

// Append a tokenized procedure body and its source range.
binary_write_body :: proc(writer: ^Binary_Writer, value: Procedure_Body) {
    binary_write_string(writer, value.name)
    binary_write_strings(writer, value.tokens[:])
    binary_write_int(writer, value.start_line)
    binary_write_int(writer, value.end_line)
}

// Append a native interop signature and its ABI type vectors.
binary_write_interop :: proc(writer: ^Binary_Writer, value: Interop_Signature) {
    binary_write_string(writer, value.symbol)
    binary_write_string(writer, value.direction)
    binary_write_string(writer, value.library)
    binary_write_string(writer, value.calling_convention)
    binary_write_strings(writer, value.parameter_types[:])
    binary_write_strings(writer, value.return_types[:])
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
}

// Append unresolved initializer locations in schema order.
binary_write_unresolved :: proc(writer: ^Binary_Writer, value: Unresolved_Initializer) {
    binary_write_int(writer, value.line)
    binary_write_int(writer, value.column)
}

// Append one typed vector with its explicit element count.
binary_write_vector :: proc(
    writer: ^Binary_Writer, values: $T/[]$E, write: proc(^Binary_Writer, E)) {
    binary_write_u32(writer, binary_count(len(values)))
    for value in values {
        write(writer, value)
    }
}

// Append all native file facts in the same order as the JSON schema.
binary_write_file :: proc(writer: ^Binary_Writer, value: File_Summary) {
    binary_write_string(writer, value.path)
    binary_write_bool(writer, value.parsed)
    binary_write_int(writer, value.syntax_errors)
    binary_write_int(writer, value.syntax_warnings)
    binary_write_int(writer, value.struct_count)
    binary_write_positional(writer, value.positional_initializers)
    binary_write_vector(writer, value.unresolved_initializers[:], binary_write_unresolved)
    binary_write_vector(writer, value.findings[:], binary_write_finding)
    binary_write_vector(writer, value.separators[:], binary_write_separator)
    binary_write_vector(writer, value.initializers[:], binary_write_initializer)
    binary_write_vector(writer, value.procedures[:], binary_write_procedure)
    binary_write_vector(writer, value.symbols[:], binary_write_symbol)
    binary_write_vector(writer, value.imports[:], binary_write_import)
    binary_write_vector(writer, value.references[:], binary_write_reference)
    binary_write_vector(writer, value.call_edges[:], binary_write_call)
    binary_write_vector(writer, value.procedure_bodies[:], binary_write_body)
    binary_write_vector(writer, value.interop_signatures[:], binary_write_interop)
}

// Emit a framed file before resetting its arena-owned strings and dictionary.
binary_emit_file :: proc(
    path: string, allocator: runtime.Allocator, register: ^Initializer_Register) {
    summary := analyze_file(path, allocator, register)
    writer := binary_writer_init(allocator)
    binary_write_file(&writer, summary)
    header: [8]u8
    length := cast(u64)len(writer.data)
    for index in 0..<8 {
        header[index] = u8(length >> uint(index * 8))
    }
    write_analysis_bytes(header[:])
    write_analysis_bytes(writer.data[:])
}

// Emit a versioned binary envelope with one bounded frame per source file.
emit_binary_files :: proc(
    files: []string, scratch: ^vmem.Arena, allocator: runtime.Allocator,
    register: ^Initializer_Register) {
    writer := binary_writer_init(allocator)
    append(&writer.data, "EUOD")
    binary_write_u32(&writer, BINARY_VERSION)
    binary_write_plain_string(&writer, SCHEMA_VERSION)
    binary_write_plain_string(&writer, ENGINE_VERSION)
    binary_write_u32(&writer, binary_count(len(files)))
    write_analysis_bytes(writer.data[:])
    for path in files {
        binary_emit_file(path, allocator, register)
        vmem.arena_free_all(scratch)
    }
    register_writer := binary_writer_init(allocator)
    binary_write_register(&register_writer, initializer_register_evidence(register))
    append(&register_writer.data, "DONE")
    write_analysis_bytes(register_writer.data[:])
}
