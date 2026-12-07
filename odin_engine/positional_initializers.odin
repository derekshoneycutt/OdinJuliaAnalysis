package main

import "base:runtime"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:path/filepath"
import "core:strings"

INITIALIZER_REGISTER_LIMIT :: #config(INITIALIZER_REGISTER_LIMIT, 12 * 1024 * 1024)
INITIALIZER_TYPE_CHUNK_SIZE :: 256

Registered_Type_Kind :: enum {
    Unknown,
    Struct,
    Non_Struct,
    Array,
    Pointer,
    Alias,
    Imported_Alias,
    Procedure,
}

Registered_Type_Reference :: struct {
    kind: Registered_Type_Kind,
    name: string,
    binding: string,
    pointee_kind: Registered_Type_Kind,
}

Registered_Type :: struct {
    package_id: int,
    file_id: int,
    name: string,
    kind: Registered_Type_Kind,
    alias_name: string,
    alias_binding: string,
    pointee_kind: Registered_Type_Kind,
    element_id: int,
    first_field: int,
    field_count: int,
    is_private: bool,
    conditional: bool,
    test_only: bool,
    ambiguous: bool,
}

Registered_Package :: struct {
    directory: string,
    name: string,
}

Registered_File :: struct {
    path: string,
    package_id: int,
    first_import: int,
    import_count: int,
    test_only: bool,
}

Registered_Import :: struct {
    binding: string,
    target_directory: string,
    package_id: int,
    file_id: int,
    is_using: bool,
    ambiguous: bool,
    core_testing: bool,
}

Registered_Parameter :: struct {
    name: string,
    reference: Registered_Type_Reference,
    array_id: int,
    generic_name: string,
}

Registered_Field :: struct {
    name: string,
    reference: Registered_Type_Reference,
    array_id: int,
    procedure_id: int,
}

Registered_Field_Range :: struct {
    first: int,
    count: int,
    valid: bool,
}

Initializer_Lookup_Context :: struct {
    package_id: int,
    file_id: int,
}

Initializer_Reference_Context :: struct {
    array_id: int,
    file_id: int,
}

Registered_Declaration_Facts :: struct {
    reference: Registered_Type_Reference,
    element_id: int,
    fields: Registered_Field_Range,
}

Initializer_Register_Evidence :: struct {
    limit: uint,
    high_water: uint,
    declaration_count: int,
    parameter_count: int,
    field_count: int,
}

Registered_Procedure :: struct {
    package_id: int,
    file_id: int,
    first_parameter: int,
    parameter_count: int,
    result_reference: Registered_Type_Reference,
    result_array_id: int,
    generic: bool,
}

Initializer_Register :: struct {
    arena: ^virtual.Arena,
    allocator: runtime.Allocator,
    limit: uint,
    high_water: uint,
    packages: [dynamic]Registered_Package,
    files: [dynamic]Registered_File,
    imports: [dynamic]Registered_Import,
    types: [dynamic][]Registered_Type,
    type_count: int,
    declaration_count: int,
    procedures: [dynamic]Registered_Procedure,
    parameters: [dynamic][]Registered_Parameter,
    parameter_count: int,
    fields: [dynamic][]Registered_Field,
    field_count: int,
    exhausted: bool,
}

Positional_Type_Kind :: enum {
    Unknown,
    Struct,
    Non_Struct,
    Array,
    Pointer,
    Procedure,
}

Positional_Type :: struct {
    kind: Positional_Type_Kind,
    expression: ^ast.Expr,
    registered_id: int,
    procedure_id: int,
    requester_package_id: int,
    proof: Positional_Proof,
    package_directory: string,
    declaration_name: string,
    resolved_kind: Positional_Type_Kind,
    pointer_depth: int,
}

Initializer_Call_Signature :: struct {
    local_type: ^ast.Proc_Type,
    procedure_id: int,
    first_parameter: int,
    parameter_count: int,
    testing_expect_value: bool,
}

POSITIONAL_STRUCT_RULE :: "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS"

Positional_Proof :: enum {
    Unknown,
    Explicit_Type,
    Declared_Type,
    Direct_Call,
    Return_Result,
    Nested_Element,
    Named_Field,
    Assignment_Target,
}

Positional_Counts :: struct {
    structs: int,
    non_structs: int,
    unresolved: int,
    explicit_type: int,
    declared_type: int,
    direct_call: int,
    return_result: int,
    nested_element: int,
    named_field: int,
    assignment_target: int,
}

Positional_Binding :: struct {
    scope: ^ast.Node,
    value: ^ast.Expr,
}

Positional_Value_Binding :: struct {
    name: string,
    scope: ^ast.Node,
    qualifier_scope: ^ast.Node,
    declaration: ^ast.Node,
    type: ^ast.Expr,
    value: ^ast.Expr,
    parameter: bool,
    qualifier_only: bool,
}

Positional_Index :: struct {
    parents: map[^ast.Node]^ast.Node,
    bindings: map[string]Positional_Binding,
    value_bindings: [dynamic]Positional_Value_Binding,
    parent: ^ast.Node,
    register: ^Initializer_Register,
    file_id: int,
    package_id: int,
}

Initializer_Prepass_Data :: struct {
    register: ^Initializer_Register,
    positional_index: ^Positional_Index,
    file_id: int,
    package_id: int,
    conditional_file: bool,
    test_file: bool,
    private_file: bool,
    file_scope_only: bool,
    failed: bool,
}

// Keep register growth inside its run-owned arena and report exhaustion to the caller.
initializer_register_reserve :: proc(
    $T: typeid, values: ^[dynamic]T, required: int,
    register: ^Initializer_Register) -> bool {
    if required <= cap(values^) {
        return true
    }
    new_capacity := 2*cap(values^) + max(8, required-len(values^))
    bytes := uint(new_capacity * size_of(T))
    used := virtual.arena_total_used(register.arena)
    if bytes+64 > register.limit || used > register.limit-bytes-64 {
        register.exhausted = true
        return false
    }
    if reserve(values, new_capacity) != .None {
        register.exhausted = true
        return false
    }
    register.high_water = virtual.arena_total_used(register.arena)
    return true
}

// Copy source text into the persistent register arena.
initializer_register_copy :: proc(
    register: ^Initializer_Register, value: string) -> (string, bool) {
    used := virtual.arena_total_used(register.arena)
    bytes := uint(len(value) + 32)
    if bytes > register.limit || used > register.limit-bytes {
        register.exhausted = true
        return "", false
    }
    copied, copy_error := strings.clone(value, register.allocator)
    if copy_error != nil {
        register.exhausted = true
        return "", false
    }
    register.high_water = virtual.arena_total_used(register.arena)
    return copied, true
}

// Normalize supplied paths so package identity does not depend on spelling.
initializer_normalize_path :: proc(
    path: string, allocator: runtime.Allocator) -> (string, bool) {
    absolute, absolute_error := filepath.abs(path, allocator)
    if absolute_error != nil {
        return "", false
    }
    clean, clean_error := filepath.clean(absolute, allocator)
    if clean_error != nil {
        return "", false
    }
    return clean, true
}

// Create the bounded declaration register with empty file-local tables.
initializer_register_init :: proc(
    register: ^Initializer_Register, arena: ^virtual.Arena,
    allocator: runtime.Allocator, limit: uint) {
    register^ = {
        arena = arena,
        allocator = allocator,
        limit = limit,
        packages = make([dynamic]Registered_Package, 0, allocator),
        files = make([dynamic]Registered_File, 0, allocator),
        imports = make([dynamic]Registered_Import, 0, allocator),
        types = make([dynamic][]Registered_Type, 0, allocator),
        procedures = make([dynamic]Registered_Procedure, 0, allocator),
        parameters = make([dynamic][]Registered_Parameter, 0, allocator),
        fields = make([dynamic][]Registered_Field, 0, allocator),
    }
}

// Allocate stable record chunks from the capped register arena.
initializer_append_chunked :: proc(
    $T: typeid, register: ^Initializer_Register,
    chunks: ^[dynamic][]T, count: ^int, value: T) -> int {
    if count^ % INITIALIZER_TYPE_CHUNK_SIZE == 0 {
        bytes := uint(INITIALIZER_TYPE_CHUNK_SIZE * size_of(T))
        used := virtual.arena_total_used(register.arena)
        if bytes+64 > register.limit || used > register.limit-bytes-64 ||
           !initializer_register_reserve(
               []T, chunks, len(chunks^)+1, register) {
            register.exhausted = true
            return 0
        }
        chunk, err := make(
            []T, INITIALIZER_TYPE_CHUNK_SIZE, register.allocator)
        if err != nil {
            register.exhausted = true
            return 0
        }
        append(chunks, chunk)
        register.high_water = virtual.arena_total_used(register.arena)
    }
    id := count^
    chunks^[id / INITIALIZER_TYPE_CHUNK_SIZE][id % INITIALIZER_TYPE_CHUNK_SIZE] = value
    count^ += 1
    return count^
}

// Access a registered parameter by its zero-based index.
initializer_parameter_at :: proc(
    register: ^Initializer_Register, index: int) -> ^Registered_Parameter {
    return &register.parameters[index / INITIALIZER_TYPE_CHUNK_SIZE][
        index % INITIALIZER_TYPE_CHUNK_SIZE]
}

// Access a registered struct field by its zero-based index.
initializer_field_at :: proc(
    register: ^Initializer_Register, index: int) -> ^Registered_Field {
    return &register.fields[index / INITIALIZER_TYPE_CHUNK_SIZE][
        index % INITIALIZER_TYPE_CHUNK_SIZE]
}

// Access a registered type by its zero-based index.
initializer_type_at :: proc(
    register: ^Initializer_Register, index: int) -> ^Registered_Type {
    return &register.types[index / INITIALIZER_TYPE_CHUNK_SIZE][
        index % INITIALIZER_TYPE_CHUNK_SIZE]
}

// Resolve one package identity by normalized directory and declared package name.
initializer_package_id :: proc(
    register: ^Initializer_Register, directory, name: string) -> int {
    for package_record, index in register.packages {
        if package_record.directory == directory && package_record.name == name {
            return index
        }
    }
    return -1
}

// Return the register file matching one normalized absolute path.
initializer_file_id :: proc(
    register: ^Initializer_Register, path: string) -> int {
    for file, index in register.files {
        if file.path == path {
            return index
        }
    }
    return -1
}

// Add one package and source file, copying identities out of parser scratch.
initializer_register_file :: proc(
    register: ^Initializer_Register, path, package_name: string,
    test_only: bool) -> int {
    directory := filepath.dir(path)
    package_id := initializer_package_id(register, directory, package_name)
    if package_id < 0 {
        copied_directory, directory_ok := initializer_register_copy(register, directory)
        copied_name, name_ok := initializer_register_copy(register, package_name)
        if !directory_ok || !name_ok ||
           !initializer_register_reserve(
               Registered_Package, &register.packages,
               len(register.packages)+1, register) {
            return -1
        }
        append(&register.packages, {copied_directory, copied_name})
        package_id = len(register.packages) - 1
    }
    copied_path, path_ok := initializer_register_copy(register, path)
    if !path_ok ||
       !initializer_register_reserve(
           Registered_File, &register.files, len(register.files)+1, register) {
        return -1
    }
    append(&register.files, {
        path = copied_path,
        package_id = package_id,
        first_import = len(register.imports),
        test_only = test_only,
    })
    return len(register.files) - 1
}

// Resolve only explicit relative or absolute imports against supplied source files.
initializer_import_directory :: proc(
    source_directory, target: string,
    allocator: runtime.Allocator) -> string {
    if strings.contains(target, ":") {
        return ""
    }
    path := target
    if !filepath.is_abs(target) {
        joined, join_error := filepath.join({source_directory, target}, allocator)
        if join_error != nil {
            return ""
        }
        path = joined
    }
    normalized, valid := initializer_normalize_path(path, allocator)
    if !valid {
        return ""
    }
    return normalized
}

// Derive the default Odin import binding for a relative package path.
initializer_import_binding :: proc(declaration: ^ast.Import_Decl) -> string {
    if len(declaration.name.text) > 0 {
        return declaration.name.text
    }
    return filepath.base(strings.trim(declaration.relpath.text, "\""))
}

// Record source-file imports and mark duplicate aliases as ambiguous.
initializer_register_import :: proc(
    register: ^Initializer_Register, file_id: int,
    declaration: ^ast.Import_Decl,
    scratch_allocator: runtime.Allocator) -> bool {
    file := &register.files[file_id]
    directory := register.packages[file.package_id].directory
    target := strings.trim(declaration.relpath.text, "\"")
    target_directory := initializer_import_directory(
        directory, target, scratch_allocator)
    copied_binding, binding_ok := initializer_register_copy(
        register, initializer_import_binding(declaration))
    copied_target, target_ok := initializer_register_copy(register, target_directory)
    if !binding_ok || !target_ok ||
       !initializer_register_reserve(
           Registered_Import, &register.imports,
           len(register.imports)+1, register) {
        return false
    }
    ambiguous := false
    for import_index in file.first_import..<len(register.imports) {
        if register.imports[import_index].binding == copied_binding {
            register.imports[import_index].ambiguous = true
            ambiguous = true
        }
    }
    append(&register.imports, Registered_Import{
        binding = copied_binding,
        target_directory = copied_target,
        package_id = -1,
        file_id = file_id,
        is_using = declaration.is_using,
        ambiguous = ambiguous,
        core_testing = target == "core:testing",
    })
    file.import_count += 1
    return true
}

// Link only import directories that identify one package in the supplied files.
initializer_register_link_imports :: proc(register: ^Initializer_Register) {
    for import_index in 0..<len(register.imports) {
        import_record := register.imports[import_index]
        if import_record.target_directory == "" ||
           import_record.ambiguous || import_record.is_using {
            continue
        }
        package_id := -1
        for package_record, candidate_id in register.packages {
            if package_record.directory != import_record.target_directory {
                continue
            }
            if package_id >= 0 {
                package_id = -1
                break
            }
            package_id = candidate_id
        }
        register.imports[import_index].package_id = package_id
    }
}

// Classify built-in Odin scalar types as proven non-structs.
initializer_builtin_type :: proc(name: string) -> bool {
    switch name {
    case "bool", "b8", "b16", "b32", "b64",
         "int", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64",
         "uint", "uintptr", "f16", "f32", "f64", "complex32", "complex64",
         "quaternion128", "string", "cstring", "rune", "byte", "rawptr",
         "typeid", "any":
        return true
    }
    return false
}

// Read a simple imported type reference from the current file's AST.
initializer_selector_reference :: proc(
    selector: ^ast.Selector_Expr) -> Registered_Type_Reference {
    qualifier, valid := selector.expr.derived.(^ast.Ident)
    if !valid {
        return {}
    }
    return {
        kind = .Imported_Alias,
        name = selector.field.name,
        binding = qualifier.name,
    }
}

// Classify a built-in type or retain the name of a simple alias.
initializer_identifier_reference :: proc(
    identifier: ^ast.Ident) -> Registered_Type_Reference {
    if initializer_builtin_type(identifier.name) {
        return {
            kind = .Non_Struct,
        }
    }
    return {
        kind = .Alias,
        name = identifier.name,
    }
}

// Retain the pointee reference needed to follow a registered pointer.
initializer_pointer_reference :: proc(
    expression: ^ast.Expr, depth: int) -> Registered_Type_Reference {
    pointee := initializer_type_reference(expression, depth-1)
    return {
        kind = .Pointer,
        name = pointee.name,
        binding = pointee.binding,
        pointee_kind = pointee.kind,
    }
}

// Extract only direct aggregate kinds and simple alias targets from a type expression.
initializer_type_reference :: proc(
    expression: ^ast.Expr, depth: int) -> Registered_Type_Reference {
    if expression == nil || depth <= 0 {
        return {}
    }
    unparenthesized := ast.unparen_expr(expression)
    #partial switch item in unparenthesized.derived {
    case ^ast.Struct_Type:
        return {
            kind = .Struct,
        }
    case ^ast.Distinct_Type:
        return initializer_type_reference(item.type, depth-1)
    case ^ast.Helper_Type:
        return initializer_type_reference(item.type, depth-1)
    case ^ast.Ident:
        return initializer_identifier_reference(item)
    case ^ast.Selector_Expr:
        return initializer_selector_reference(item)
    case ^ast.Array_Type, ^ast.Dynamic_Array_Type,
         ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return {
            kind = .Array,
        }
    case ^ast.Pointer_Type:
        return initializer_pointer_reference(item.elem, depth)
    case ^ast.Map_Type, ^ast.Matrix_Type, ^ast.Bit_Set_Type, ^ast.Enum_Type,
         ^ast.Union_Type, ^ast.Proc_Type,
         ^ast.Multi_Pointer_Type, ^ast.Typeid_Type:
        return {
            kind = .Non_Struct,
        }
    }
    return {}
}

// Copy nested array element type facts without retaining source AST pointers.
initializer_register_element :: proc(
    register: ^Initializer_Register, package_id, file_id: int,
    expression: ^ast.Expr, depth: int) -> int {
    if expression == nil || depth <= 0 {
        return 0
    }
    reference := initializer_type_reference(expression, depth)
    if reference.kind == .Unknown {
        return 0
    }
    element_id := 0
    if reference.kind == .Array {
        element := initializer_array_element(expression)
        element_id = initializer_register_element(
            register, package_id, file_id, element, depth-1)
    }
    copied_alias, alias_ok := initializer_register_copy(register, reference.name)
    copied_binding, binding_ok := initializer_register_copy(register, reference.binding)
    if !alias_ok || !binding_ok {
        return 0
    }
    entry: Registered_Type = {
        package_id = package_id,
        file_id = file_id,
        kind = reference.kind,
        alias_name = copied_alias,
        alias_binding = copied_binding,
        pointee_kind = reference.pointee_kind,
        element_id = element_id,
    }
    return initializer_append_chunked(
        Registered_Type, register, &register.types, &register.type_count, entry)
}

// Return the element syntax of an array, stripping transparent distinct wrappers.
initializer_array_element :: proc(expression: ^ast.Expr) -> ^ast.Expr {
    if expression == nil {
        return nil
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Distinct_Type:
        return initializer_array_element(item.type)
    case ^ast.Array_Type:
        return item.elem
    case ^ast.Dynamic_Array_Type:
        return item.elem
    case ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return item.elem
    }
    return nil
}

// Find a same-package type declaration without guessing across packages.
initializer_find_type :: proc(
    register: ^Initializer_Register, package_id: int, name: string) -> int {
    for index in 0..<register.type_count {
        declaration := initializer_type_at(register, index)
        if declaration.package_id == package_id && declaration.name == name {
            return index
        }
    }
    return -1
}

// Add one declaration, preserving duplicate and conditional names as blockers.
initializer_register_declaration :: proc(
    register: ^Initializer_Register, declaration: Registered_Type) -> bool {
    register.declaration_count += 1
    existing := initializer_find_type(
        register, declaration.package_id, declaration.name)
    if existing >= 0 {
        initializer_type_at(register, existing).ambiguous = true
        return true
    }
    copied_name, name_ok := initializer_register_copy(register, declaration.name)
    copied_alias, alias_ok := initializer_register_copy(register, declaration.alias_name)
    copied_binding, binding_ok := initializer_register_copy(
        register, declaration.alias_binding)
    if !name_ok || !alias_ok || !binding_ok {
        return false
    }
    entry: Registered_Type = {
        package_id = declaration.package_id,
        file_id = declaration.file_id,
        name = copied_name,
        kind = .Unknown if declaration.conditional else declaration.kind,
        alias_name = copied_alias,
        alias_binding = copied_binding,
        pointee_kind = declaration.pointee_kind,
        element_id = declaration.element_id,
        first_field = declaration.first_field,
        field_count = declaration.field_count,
        is_private = declaration.is_private,
        conditional = declaration.conditional,
        test_only = declaration.test_only,
    }
    return initializer_append_chunked(
        Registered_Type, register, &register.types, &register.type_count, entry) > 0
}

// Keep package declarations outside procedure bodies and flag compile-time branches.
positional_package_declaration :: proc(
    index: ^Positional_Index, node: ^ast.Node) -> (bool, bool) {
    conditional := false
    for parent := index.parents[node]; parent != nil; parent = index.parents[parent] {
        #partial switch _ in parent.derived {
        case ^ast.Proc_Lit:
            return false, false
        case ^ast.When_Stmt:
            conditional = true
        case ^ast.File:
            return true, conditional
        }
    }
    return false, false
}

// Construct a declaration record before copying it into the register.
initializer_declaration_entry :: proc(
    data: ^Initializer_Prepass_Data, declaration: ^ast.Value_Decl,
    reference: Registered_Type_Reference, element_id: int,
    conditional: bool) -> Registered_Type {
    return {
        package_id = data.package_id,
        file_id = data.file_id,
        kind = reference.kind,
        alias_name = reference.name,
        alias_binding = reference.binding,
        pointee_kind = reference.pointee_kind,
        element_id = element_id,
        is_private = data.private_file || has_attribute(declaration, "private"),
        conditional = conditional || data.file_scope_only,
        test_only = data.test_file,
    }
}

// Copy one fixed parameter's type and name into the run-owned register.
initializer_register_parameter :: proc(
    data: ^Initializer_Prepass_Data,
    field: ^ast.Field, name: string) -> bool {
    register := data.register
    reference := initializer_type_reference(field.type, 32)
    type_name, type_ok := initializer_register_copy(register, reference.name)
    binding, binding_ok := initializer_register_copy(register, reference.binding)
    copied_name, name_ok := initializer_register_copy(register, name)
    generic_name := initializer_poly_name(field.type, 32)
    copied_generic, generic_ok := initializer_register_copy(register, generic_name)
    array_id := 0
    if reference.kind == .Array {
        array_id = initializer_register_element(
            register, data.package_id, data.file_id, field.type, 32)
    }
    if !type_ok || !binding_ok || !name_ok || !generic_ok || register.exhausted {
        return false
    }
    parameter: Registered_Parameter = {
        name = copied_name,
        reference = {
            kind = reference.kind,
            name = type_name,
            binding = binding,
            pointee_kind = reference.pointee_kind,
        },
        array_id = array_id,
        generic_name = copied_generic,
    }
    return initializer_append_chunked(
        Registered_Parameter, register, &register.parameters,
        &register.parameter_count, parameter) > 0
}

// Copy one direct, non-promoted struct field into the run-owned register.
initializer_register_field :: proc(
    data: ^Initializer_Prepass_Data,
    field: ^ast.Field, name: string) -> bool {
    register := data.register
    reference := initializer_type_reference(field.type, 32)
    type_name, type_ok := initializer_register_copy(register, reference.name)
    binding, binding_ok := initializer_register_copy(register, reference.binding)
    copied_name, name_ok := initializer_register_copy(register, name)
    array_id := 0
    if reference.kind == .Array {
        array_id = initializer_register_element(
            register, data.package_id, data.file_id, field.type, 32)
    }
    procedure_id := initializer_register_procedure(
        data, initializer_proc_type(field.type, 32))
    if !type_ok || !binding_ok || !name_ok || register.exhausted {
        return false
    }
    entry: Registered_Field = {
        name = copied_name,
        reference = {
            kind = reference.kind,
            name = type_name,
            binding = binding,
            pointee_kind = reference.pointee_kind,
        },
        array_id = array_id,
        procedure_id = procedure_id,
    }
    return initializer_append_chunked(
        Registered_Field, register, &register.fields,
        &register.field_count, entry) > 0
}

// Locate direct struct syntax through transparent distinct declarations.
initializer_struct_type :: proc(expression: ^ast.Expr) -> ^ast.Struct_Type {
    if expression == nil {
        return nil
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Struct_Type:
        return item
    case ^ast.Distinct_Type:
        return initializer_struct_type(item.type)
    }
    return nil
}

// Register grouped direct fields while leaving promoted fields unresolved.
initializer_register_struct_fields :: proc(
    data: ^Initializer_Prepass_Data, expression: ^ast.Expr) -> Registered_Field_Range {
    structure := initializer_struct_type(expression)
    if structure == nil || structure.fields == nil ||
       structure.poly_params != nil || len(structure.where_clauses) > 0 {
        return {
            valid = true,
        }
    }
    first := data.register.field_count
    for field in structure.fields.list {
        if .Using in field.flags {
            continue
        }
        for name in field.names {
            identifier, valid := identifier_name(name)
            if valid && !initializer_register_field(data, field, identifier) {
                return {}
            }
        }
    }
    return {
        first = first,
        count = data.register.field_count-first,
        valid = true,
    }
}

// Recognize non-array built-in aggregate forms that admit compound literals.
initializer_non_struct_aggregate :: proc(expression: ^ast.Expr) -> bool {
    if expression == nil {
        return false
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Distinct_Type:
        return initializer_non_struct_aggregate(item.type)
    case ^ast.Map_Type, ^ast.Matrix_Type, ^ast.Bit_Set_Type:
        return true
    }
    return false
}

// Extract one bare, unspecialized type parameter without following composites.
initializer_poly_name :: proc(expression: ^ast.Expr, depth: int) -> string {
    if expression == nil || depth <= 0 {
        return ""
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Poly_Type:
        if item.specialization == nil && item.type != nil {
            return item.type.name
        }
    }
    return ""
}

// Recognize a repeated bare type parameter that can share sibling evidence.
initializer_repeated_poly :: proc(procedure: ^ast.Proc_Type) -> bool {
    if procedure == nil || procedure.params == nil {
        return false
    }
    for field in procedure.params.list {
        name := initializer_poly_name(field.type, 32)
        count := len(field.names)
        if name == "" {
            continue
        }
        occurrences := max(1, count)
        for previous in procedure.params.list {
            if previous == field {
                break
            }
            if initializer_poly_name(previous.type, 32) == name {
                occurrences += max(1, len(previous.names))
            }
        }
        if occurrences >= 2 {
            return true
        }
    }
    return false
}

// Check whether a fixed single result can classify a compound literal.
initializer_result_relevant :: proc(procedure: ^ast.Proc_Type) -> bool {
    if positional_return_slot_count(procedure.results) != 1 {
        return false
    }
    expression := positional_return_slot_type(procedure.results, 0)
    reference := initializer_type_reference(expression, 32)
    return reference.kind == .Struct || reference.kind == .Array ||
        reference.kind == .Pointer ||
        reference.kind == .Alias || reference.kind == .Imported_Alias ||
        initializer_non_struct_aggregate(expression)
}

// Skip procedures with no parameter or result useful to initializer proof.
initializer_signature_relevant :: proc(procedure: ^ast.Proc_Type) -> bool {
    if procedure.params == nil {
        return false
    }
    for field in procedure.params.list {
        reference := initializer_type_reference(field.type, 32)
        if reference.kind == .Struct || reference.kind == .Array ||
            reference.kind == .Pointer ||
            reference.kind == .Alias || reference.kind == .Imported_Alias ||
            initializer_non_struct_aggregate(field.type) {
            return true
        }
    }
    return initializer_repeated_poly(procedure)
}

// Copy all ordered parameter slots, including grouped and unnamed parameters.
initializer_register_parameters :: proc(
    data: ^Initializer_Prepass_Data, procedure: ^ast.Proc_Type) -> bool {
    for field in procedure.params.list {
        count := max(1, len(field.names))
        for field_index in 0..<count {
            name := ""
            if len(field.names) > 0 {
                name, _ = identifier_name(field.names[field_index])
            }
            if !initializer_register_parameter(data, field, name) {
                return false
            }
        }
    }
    return true
}

// Copy one fixed, non-polymorphic single result into the register.
initializer_register_result :: proc(
    data: ^Initializer_Prepass_Data,
    procedure: ^ast.Proc_Type) -> (Registered_Type_Reference, int) {
    if procedure.generic || !initializer_result_relevant(procedure) {
        return {}, 0
    }
    result_type := positional_return_slot_type(procedure.results, 0)
    if initializer_poly_name(result_type, 32) != "" {
        return {}, 0
    }
    reference := initializer_type_reference(result_type, 32)
    name, name_ok := initializer_register_copy(data.register, reference.name)
    binding, binding_ok := initializer_register_copy(
        data.register, reference.binding)
    if !name_ok || !binding_ok {
        return {}, 0
    }
    reference.name, reference.binding = name, binding
    array_id := 0
    if reference.kind == .Array {
        array_id = initializer_register_element(
            data.register, data.package_id, data.file_id, result_type, 32)
    }
    return reference, array_id
}

// Register a fixed or simply polymorphic procedure's ordered parameter slots.
initializer_register_procedure :: proc(
    data: ^Initializer_Prepass_Data, procedure: ^ast.Proc_Type) -> int {
    if procedure == nil ||
       (!initializer_signature_relevant(procedure) &&
        !initializer_result_relevant(procedure)) {
        return 0
    }
    register := data.register
    first := register.parameter_count
    if !initializer_register_parameters(data, procedure) {
        return 0
    }
    if !initializer_register_reserve(
        Registered_Procedure, &register.procedures,
        len(register.procedures)+1, register) {
        return 0
    }
    result_reference, result_array_id := initializer_register_result(data, procedure)
    if register.exhausted {
        return 0
    }
    append(&register.procedures, {
        package_id = data.package_id,
        file_id = data.file_id,
        first_parameter = first,
        parameter_count = register.parameter_count - first,
        result_reference = result_reference,
        result_array_id = result_array_id,
        generic = procedure.generic,
    })
    return len(register.procedures)
}

// Register a direct procedure literal after checking its where clauses.
initializer_register_literal_procedure :: proc(
    data: ^Initializer_Prepass_Data, literal: ^ast.Proc_Lit) -> int {
    if literal.type == nil || len(literal.where_clauses) > 0 {
        return 0
    }
    return initializer_register_procedure(data, literal.type)
}

// Locate a procedure type beneath transparent helper and distinct wrappers.
initializer_proc_type :: proc(expression: ^ast.Expr, depth: int) -> ^ast.Proc_Type {
    if expression == nil || depth <= 0 {
        return nil
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Helper_Type:
        return initializer_proc_type(item.type, depth-1)
    case ^ast.Distinct_Type:
        return initializer_proc_type(item.type, depth-1)
    case ^ast.Proc_Type:
        return item
    }
    return nil
}

// Register the fixed procedure signature represented by one declaration value.
initializer_prepass_procedure :: proc(
    data: ^Initializer_Prepass_Data, value: ^ast.Expr) -> int {
    if literal, ok := value.derived.(^ast.Proc_Lit); ok {
        return initializer_register_literal_procedure(data, literal)
    }
    return initializer_register_procedure(data, initializer_proc_type(value, 32))
}

// Register direct field facts for eligible package struct declarations.
initializer_declaration_fields :: proc(
    data: ^Initializer_Prepass_Data, declaration: ^ast.Value_Decl,
    reference: Registered_Type_Reference,
    conditional: bool) -> Registered_Field_Range {
    if conditional || declaration.is_mutable || declaration.type != nil ||
       len(declaration.names) != 1 || len(declaration.values) != 1 ||
       reference.kind != .Struct {
        return {
            valid = true,
        }
    }
    return initializer_register_struct_fields(data, declaration.values[0])
}

// Build all compact facts for one eligible package declaration.
initializer_prepass_facts :: proc(
    data: ^Initializer_Prepass_Data, declaration: ^ast.Value_Decl,
    conditional: bool) -> Registered_Declaration_Facts {
    if conditional || declaration.is_mutable || declaration.type != nil ||
       len(declaration.names) != 1 || len(declaration.values) != 1 {
        return {
            fields = {
                valid = true,
            },
        }
    }
    facts: Registered_Declaration_Facts = {
        reference = initializer_type_reference(declaration.values[0], 32),
        fields = {
            valid = true,
        },
    }
    if facts.reference.kind == .Array {
        element := initializer_array_element(declaration.values[0])
        facts.element_id = initializer_register_element(
            data.register, data.package_id, data.file_id, element, 32)
    }
    procedure_id := initializer_prepass_procedure(data, declaration.values[0])
    if procedure_id > 0 {
        facts.element_id = procedure_id
        facts.reference.kind = .Procedure
    }
    if facts.reference.kind == .Struct {
        facts.fields = initializer_declaration_fields(
            data, declaration, facts.reference, conditional)
    }
    return facts
}

// Register every package binding so unknown and duplicate names remain blockers.
initializer_prepass_declaration :: proc(
    data: ^Initializer_Prepass_Data, declaration: ^ast.Value_Decl) {
    package_scope, conditional := positional_package_declaration(
        data.positional_index, cast(^ast.Node)declaration)
    if !package_scope {
        return
    }
    conditional = conditional || data.conditional_file
    facts := initializer_prepass_facts(data, declaration, conditional)
    if !facts.fields.valid {
        data.failed = true
        return
    }
    for name_expression in declaration.names {
        name, valid := identifier_name(name_expression)
        entry := initializer_declaration_entry(
            data, declaration, facts.reference, facts.element_id, conditional)
        entry.name = name
        entry.first_field = facts.fields.first
        entry.field_count = facts.fields.count
        if valid && !initializer_register_declaration(data.register, entry) {
            data.failed = true
            return
        }
    }
}

// Separate plain test files from unresolved conditional build selections.
initializer_file_build_context :: proc(file: ^ast.File) -> (bool, bool) {
    has_test := false
    for tag in file.tags {
        if strings.starts_with(tag.text, "#+test") {
            has_test = true
        } else if strings.starts_with(tag.text, "#+build") ||
                  strings.starts_with(tag.text, "#+ignore") {
            return true, false
        }
    }
    name := filepath.base(file.fullpath)
    suffixes: []string = {
        "_windows.odin", "_linux.odin", "_darwin.odin", "_freebsd.odin",
        "_openbsd.odin", "_netbsd.odin", "_unix.odin",
        "_wasi.odin", "_js.odin", "_orca.odin", "_freestanding.odin",
        "_amd64.odin", "_i386.odin", "_arm32.odin", "_arm64.odin",
        "_wasm32.odin", "_wasm64p32.odin", "_riscv64.odin",
    }
    for suffix in suffixes {
        if strings.ends_with(name, suffix) {
            return true, false
        }
    }
    return false, has_test
}

// File tags can restrict declarations beyond their package.
initializer_file_privacy :: proc(file: ^ast.File) -> (bool, bool) {
    for tag in file.tags {
        if strings.starts_with(tag.text, "#+private") {
            return true, strings.contains(tag.text, "file")
        }
    }
    return false, false
}

// Collect top-level declaration facts during the prepass AST walk.
visit_initializer_prepass :: proc(
    visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil {
        return visitor
    }
    data := (^Initializer_Prepass_Data)(visitor.data)
    if declaration, is_value := node.derived.(^ast.Value_Decl); is_value {
        initializer_prepass_declaration(data, declaration)
    }
    return visitor
}

// Retain compact facts from one parsed file without retaining its syntax tree.
initializer_register_parsed_file :: proc(
    register: ^Initializer_Register, file: ^ast.File, normalized: string,
    scratch_allocator: runtime.Allocator) -> bool {
    if initializer_file_id(register, normalized) >= 0 {
        return true
    }
    conditional_file, test_file := initializer_file_build_context(file)
    file_id := initializer_register_file(
        register, normalized, file.pkg_name, test_file)
    if file_id < 0 {
        return false
    }
    for declaration in file.imports {
        if !initializer_register_import(
            register, file_id, declaration, scratch_allocator) {
            return false
        }
    }
    positional_index := index_positional_file(file, nil, scratch_allocator)
    private_file, file_scope_only := initializer_file_privacy(file)
    data: Initializer_Prepass_Data = {
        register = register,
        positional_index = &positional_index,
        file_id = file_id,
        package_id = register.files[file_id].package_id,
        conditional_file = conditional_file,
        test_file = test_file,
        private_file = private_file,
        file_scope_only = file_scope_only,
    }
    visitor: ast.Visitor = {
        visit = visit_initializer_prepass,
        data = rawptr(&data),
    }
    ast.walk(&visitor, file)
    return !data.failed && !register.exhausted
}

// Parse one supplied file before extracting its package and type facts.
initializer_register_prepass_file :: proc(
    register: ^Initializer_Register, path: string,
    scratch_allocator: runtime.Allocator) -> bool {
    source, read_error := os.read_entire_file(path, scratch_allocator)
    if read_error != nil {
        return true
    }
    no_position: tokenizer.Pos
    file := ast.new(ast.File, no_position, no_position)
    file.fullpath = path
    file.src = string(source)
    odin_parser := parser.default_parser()
    parsed := parser.parse_file(&odin_parser, file)
    if !parsed || file.syntax_error_count != 0 {
        return true
    }
    normalized, valid := initializer_normalize_path(file.fullpath, scratch_allocator)
    if !valid {
        return false
    }
    return initializer_register_parsed_file(register, file, normalized, scratch_allocator)
}

// Build a temporary-file index; its AST pointers never leave the current file.
index_positional_file :: proc(
    file: ^ast.File, register: ^Initializer_Register,
    allocator: runtime.Allocator) -> Positional_Index {
    index: Positional_Index = {
        file_id = -1,
        package_id = -1,
        register = register,
        value_bindings = make([dynamic]Positional_Value_Binding, 0, allocator),
    }
    if register != nil {
        normalized, valid := initializer_normalize_path(file.fullpath, allocator)
        if valid {
            index.file_id = initializer_file_id(register, normalized)
            if index.file_id >= 0 {
                index.package_id = register.files[index.file_id].package_id
            }
        }
    }
    visitor: ast.Visitor = {
        visit = visit_positional_index,
        data = rawptr(&index),
    }
    ast.walk(&visitor, file)
    return index
}

// Keep duplicate names unresolved rather than attempting Odin shadowing semantics.
positional_bind_name :: proc(
    index: ^Positional_Index, name: ^ast.Expr, binding: Positional_Binding) {
    identifier, named := identifier_name(name)
    if !named {
        return
    }
    if _, duplicate := index.bindings[identifier]; duplicate {
        index.bindings[identifier] = {}
    } else {
        index.bindings[identifier] = binding
    }
}

// Conditional declarations cannot prove which type is active.
positional_declaration_scope :: proc(
    index: ^Positional_Index, node: ^ast.Node) -> ^ast.Node {
    scope: ^ast.Node
    for parent := index.parents[node]; parent != nil; parent = index.parents[parent] {
        #partial switch _ in parent.derived {
        case ^ast.When_Stmt:
            return nil
        case ^ast.Block_Stmt, ^ast.File:
            if scope == nil {
                scope = parent
            }
        }
    }
    return scope
}

// Find the nearest scope that can contain a lexical qualifier binding.
positional_qualifier_scope :: proc(
    index: ^Positional_Index, node: ^ast.Node) -> ^ast.Node {
    for parent := index.parents[node]; parent != nil; parent = index.parents[parent] {
        #partial switch _ in parent.derived {
        case ^ast.Block_Stmt, ^ast.File, ^ast.If_Stmt, ^ast.When_Stmt,
             ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Case_Clause,
             ^ast.Switch_Stmt,
             ^ast.Type_Switch_Stmt, ^ast.Unroll_Range_Stmt:
            return parent
        }
    }
    return nil
}

// Retain simple immutable bindings; other declarations still shadow type names.
positional_index_declaration :: proc(
    index: ^Positional_Index, declaration: ^ast.Value_Decl) {
    binding: Positional_Binding
    if !declaration.is_mutable && len(declaration.names) == 1 &&
       len(declaration.values) == 1 && declaration.type == nil {
        binding.scope = positional_declaration_scope(
            index, cast(^ast.Node)declaration)
        binding.value = declaration.values[0]
    }
    for name in declaration.names {
        positional_bind_name(index, name, binding)
    }
}

// Retain only a locally provable type syntax for assignment root lookup.
positional_declaration_value_type :: proc(
    declaration: ^ast.Value_Decl) -> (^ast.Expr, ^ast.Expr) {
    if declaration.type != nil {
        return declaration.type, nil
    }
    if len(declaration.names) != 1 || len(declaration.values) != 1 {
        return nil, nil
    }
    value := ast.unparen_expr(declaration.values[0])
    literal, valid := value.derived.(^ast.Comp_Lit)
    if !valid {
        return nil, value
    }
    return literal.type, value if literal.type == nil else nil
}

// Index assignment roots without letting same-named sibling procedures collide.
positional_index_value_declaration :: proc(
    index: ^Positional_Index, declaration: ^ast.Value_Decl) {
    scope := positional_declaration_scope(
        index, cast(^ast.Node)declaration)
    qualifier_scope := positional_qualifier_scope(
        index, cast(^ast.Node)declaration)
    qualifier_only := scope == nil
    if scope != nil {
        _, file_scope := scope.derived.(^ast.File)
        qualifier_only = qualifier_only || file_scope
    }
    value_type, value := positional_declaration_value_type(declaration)
    for name in declaration.names {
        identifier, valid := identifier_name(name)
        if !valid {
            continue
        }
        append(&index.value_bindings, Positional_Value_Binding{
            name = identifier,
            scope = scope,
            qualifier_scope = qualifier_scope,
            declaration = cast(^ast.Node)declaration,
            type = value_type if !qualifier_only else nil,
            value = value if !qualifier_only else nil,
            qualifier_only = qualifier_only,
        })
    }
}

// Index a procedure parameter only while its field belongs to that procedure's params.
positional_index_parameter :: proc(
    index: ^Positional_Index, field: ^ast.Field) {
    procedure: ^ast.Proc_Lit
    field_list: ^ast.Field_List
    for parent := index.parents[cast(^ast.Node)field];
         parent != nil; parent = index.parents[parent] {
        #partial switch item in parent.derived {
        case ^ast.Field_List:
            field_list = item
        case ^ast.Proc_Lit:
            procedure = item
            break
        }
    }
    parameter := procedure != nil && procedure.type != nil &&
        field_list == procedure.type.params
    result := procedure != nil && procedure.type != nil &&
        field_list == procedure.type.results
    if !parameter && !result {
        return
    }
    for name in field.names {
        identifier, valid := identifier_name(name)
        if !valid {
            continue
        }
        append(&index.value_bindings, Positional_Value_Binding{
            name = identifier,
            scope = cast(^ast.Node)procedure,
            qualifier_scope = cast(^ast.Node)procedure,
            declaration = cast(^ast.Node)field,
            type = field.type,
            parameter = true,
            qualifier_only = !parameter,
        })
    }
}

// Index range variables in their loop scope for qualifier and value lookup.
positional_index_range :: proc(
    index: ^Positional_Index, statement: ^ast.Range_Stmt) {
    for name in statement.vals {
        positional_bind_name(index, name, {})
        identifier, valid := identifier_name(name)
        if valid {
            append(&index.value_bindings, Positional_Value_Binding{
                name = identifier,
                scope = cast(^ast.Node)statement.body,
                qualifier_scope = cast(^ast.Node)statement.body,
                declaration = cast(^ast.Node)statement,
            })
        }
    }
}

// Index unrolled range variables without exposing them to the range expression.
positional_index_unroll_range :: proc(
    index: ^Positional_Index, statement: ^ast.Unroll_Range_Stmt) {
    for name in ([2]^ast.Expr{statement.val0, statement.val1}) {
        positional_bind_name(index, name, {})
        identifier, valid := identifier_name(name)
        if valid {
            append(&index.value_bindings, Positional_Value_Binding{
                name = identifier,
                scope = cast(^ast.Node)statement.body,
                qualifier_scope = cast(^ast.Node)statement.body,
                declaration = cast(^ast.Node)statement,
            })
        }
    }
}

// Keep local using statements conservative within their lexical scope.
positional_index_using :: proc(
    index: ^Positional_Index, node: ^ast.Node) {
    scope := positional_qualifier_scope(index, node)
    if scope != nil {
        append(&index.value_bindings, Positional_Value_Binding{
            qualifier_scope = scope,
            declaration = node,
            qualifier_only = true,
        })
    }
}

// Record local parents and declarations for conservative shadow handling.
visit_positional_index :: proc(
    visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    index := (^Positional_Index)(visitor.data)
    if node == nil {
        index.parent = index.parents[index.parent]
        return visitor
    }
    index.parents[node] = index.parent
    index.parent = node
    #partial switch item in node.derived {
    case ^ast.Value_Decl:
        positional_index_declaration(index, item)
        positional_index_value_declaration(index, item)
    case ^ast.Field:
        for name in item.names {
            positional_bind_name(index, name, {})
        }
        positional_index_parameter(index, item)
    case ^ast.Range_Stmt:
        positional_index_range(index, item)
    case ^ast.Unroll_Range_Stmt:
        positional_index_unroll_range(index, item)
    case ^ast.Using_Stmt:
        positional_index_using(index, node)
    }
    return visitor
}

// Resolve a unique local binding only when it is visible at the reference.
positional_named_type :: proc(
    index: ^Positional_Index, identifier: ^ast.Ident) -> (^ast.Expr, bool) {
    binding, found := index.bindings[identifier.name]
    if !found {
        return nil, false
    }
    if binding.scope == nil {
        return nil, true
    }
    for node := index.parents[identifier]; node != nil; node = index.parents[node] {
        if node == binding.scope {
            return binding.value, true
        }
    }
    return nil, true
}

// Return whether a visible lexical binding blocks one package qualifier.
positional_qualifier_shadowed :: proc(
    index: ^Positional_Index, qualifier: ^ast.Ident) -> bool {
    for binding in index.value_bindings {
        if binding.name != "" && binding.name != qualifier.name {
            continue
        }
        if positional_value_scope_distance(
            index, cast(^ast.Node)qualifier, binding.qualifier_scope) < 0 {
            continue
        }
        if binding.declaration.pos.offset < qualifier.pos.offset {
            return true
        }
    }
    return false
}

// Find the package imported under one exact file-local binding.
initializer_import_package :: proc(
    register: ^Initializer_Register, file_id: int, binding: string) -> int {
    if file_id < 0 || file_id >= len(register.files) {
        return -1
    }
    file := register.files[file_id]
    for import_index in file.first_import..<file.first_import+file.import_count {
        import_record := register.imports[import_index]
        if import_record.binding == binding {
            if import_record.ambiguous || import_record.is_using {
                return -1
            }
            return import_record.package_id
        }
    }
    return -1
}

// A using import can introduce names that the syntax-only register cannot disambiguate.
initializer_has_using_import :: proc(
    register: ^Initializer_Register, file_id: int) -> bool {
    if file_id < 0 || file_id >= len(register.files) {
        return true
    }
    file := register.files[file_id]
    for import_index in file.first_import..<file.first_import+file.import_count {
        if register.imports[import_index].is_using {
            return true
        }
    }
    return false
}

// Keep test-only declarations inside the same package's test build.
initializer_declaration_visible :: proc(
    register: ^Initializer_Register, declaration: Registered_Type,
    requester_file_id: int) -> bool {
    if declaration.conditional {
        return false
    }
    if !declaration.test_only {
        return true
    }
    if requester_file_id < 0 || requester_file_id >= len(register.files) {
        return false
    }
    requester := register.files[requester_file_id]
    return requester.test_only && requester.package_id == declaration.package_id
}

// Resolve registered aliases with a bounded cycle guard and visibility check.
initializer_registered_type :: proc(
    register: ^Initializer_Register,
    package_id: int, requester: Initializer_Lookup_Context,
    name: string, depth: int) -> Positional_Type {
    if package_id < 0 || depth <= 0 {
        return {}
    }
    declaration_id := initializer_find_type(register, package_id, name)
    if declaration_id < 0 {
        return {}
    }
    declaration := initializer_type_at(register, declaration_id)^
    if declaration.ambiguous ||
       !initializer_declaration_visible(
           register, declaration, requester.file_id) ||
       (declaration.is_private && package_id != requester.package_id) {
        return {}
    }
    return initializer_registered_node(
        register, requester, declaration_id+1, depth-1)
}

// Resolve an alias using the imports of the file that declared it.
initializer_registered_import_alias :: proc(
    register: ^Initializer_Register, declaration: Registered_Type,
    requester: Initializer_Lookup_Context, depth: int) -> Positional_Type {
    if initializer_find_type(
        register, declaration.package_id, declaration.alias_binding) >= 0 {
        return {}
    }
    target_package := initializer_import_package(
        register, declaration.file_id, declaration.alias_binding)
    return initializer_registered_type(
        register, target_package, requester, declaration.alias_name, depth-1)
}

// Preserve the canonical package declaration for exact policy matching.
initializer_registered_struct :: proc(
    register: ^Initializer_Register,
    declaration: Registered_Type, node_id: int) -> Positional_Type {
    return {
        kind = .Struct,
        registered_id = node_id,
        package_directory = register.packages[declaration.package_id].directory,
        declaration_name = declaration.name,
    }
}

// Preserve one registered procedure signature for typed-field call lookup.
initializer_registered_procedure :: proc(
    declaration: Registered_Type, node_id: int) -> Positional_Type {
    return {
        kind = .Procedure,
        registered_id = node_id,
        procedure_id = declaration.element_id,
    }
}

// Follow one registered pointer through its declaration-site reference.
initializer_registered_pointer :: proc(
    register: ^Initializer_Register, declaration: ^Registered_Type,
    requester: Initializer_Lookup_Context, depth: int) -> Positional_Type {
    return positional_resolved_pointer(initializer_reference_type(
        register, declaration, {
            kind = declaration.pointee_kind,
            name = declaration.alias_name,
            binding = declaration.alias_binding,
        }, {
            file_id = requester.file_id,
        }, depth-1))
}

// Follow an alias using the imports captured from its declaring file.
initializer_registered_alias :: proc(
    register: ^Initializer_Register, declaration: Registered_Type,
    requester: Initializer_Lookup_Context, depth: int) -> Positional_Type {
    if initializer_has_using_import(register, declaration.file_id) {
        return {}
    }
    if declaration.kind == .Alias {
        return initializer_registered_type(
            register, declaration.package_id, requester,
            declaration.alias_name, depth-1)
    }
    return initializer_registered_import_alias(
        register, declaration, requester, depth)
}

// Follow copied array, pointer, and alias nodes using declaration imports.
initializer_registered_node :: proc(
    register: ^Initializer_Register,
    requester: Initializer_Lookup_Context,
    node_id, depth: int) -> Positional_Type {
    if node_id <= 0 || node_id > register.type_count || depth <= 0 {
        return {}
    }
    declaration := initializer_type_at(register, node_id-1)^
    #partial switch declaration.kind {
    case .Struct:
        return initializer_registered_struct(register, declaration, node_id)
    case .Non_Struct:
        return {
            kind = .Non_Struct,
        }
    case .Array:
        return {
            kind = .Array,
            registered_id = node_id,
            requester_package_id = requester.package_id,
        }
    case .Pointer:
        return initializer_registered_pointer(
            register, &declaration, requester, depth)
    case .Alias, .Imported_Alias:
        return initializer_registered_alias(
            register, declaration, requester, depth)
    case .Procedure:
        return initializer_registered_procedure(declaration, node_id)
    }
    return {}
}

// Resolve a visible local binding while checking package-wide ambiguity.
positional_local_type :: proc(
    index: ^Positional_Index, item: ^ast.Ident,
    local: ^ast.Expr, depth: int) -> Positional_Type {
    binding := index.bindings[item.name]
    if binding.scope == nil || index.register == nil {
        return positional_type(index, local, depth-1)
    }
    if _, package_scope := binding.scope.derived.(^ast.File); !package_scope {
        return positional_type(index, local, depth-1)
    }
    declaration_id := initializer_find_type(
        index.register, index.package_id, item.name)
    if declaration_id >= 0 {
        declaration := initializer_type_at(index.register, declaration_id)^
        if declaration.conditional && !declaration.ambiguous &&
           declaration.file_id == index.file_id {
            return positional_type(index, local, depth-1)
        }
    }
    return initializer_registered_type(
        index.register, index.package_id, {
            package_id = index.package_id,
            file_id = index.file_id,
        },
        item.name, depth-1)
}

// Resolve an identifier only after local shadowing and using-import blockers.
positional_identifier_type :: proc(
    index: ^Positional_Index, item: ^ast.Ident, depth: int) -> Positional_Type {
    local, found_local := positional_named_type(index, item)
    if found_local {
        return positional_local_type(index, item, local, depth)
    }
    if initializer_builtin_type(item.name) {
        return {
            kind = .Non_Struct,
        }
    }
    if index.register == nil ||
       initializer_has_using_import(index.register, index.file_id) {
        return {}
    }
    return initializer_registered_type(
        index.register, index.package_id, {
            package_id = index.package_id,
            file_id = index.file_id,
        },
        item.name, depth-1)
}

// Resolve an imported selector only when its qualifier is unshadowed.
positional_selector_type :: proc(
    index: ^Positional_Index,
    item: ^ast.Selector_Expr, depth: int) -> Positional_Type {
    qualifier, valid := item.expr.derived.(^ast.Ident)
    if !valid || index.register == nil {
        return {}
    }
    if positional_qualifier_shadowed(index, qualifier) {
        return {}
    }
    if initializer_find_type(index.register, index.package_id, qualifier.name) >= 0 {
        return {}
    }
    package_id := initializer_import_package(
        index.register, index.file_id, qualifier.name)
    return initializer_registered_type(
        index.register, package_id, {
            package_id = index.package_id,
            file_id = index.file_id,
        },
        item.field.name, depth-1)
}

// Resolve aggregate type syntax without duplicating alias lookup logic.
positional_aggregate_type :: proc(
    expression: ^ast.Expr) -> Positional_Type {
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Struct_Type:
        return {
            kind = .Struct,
            expression = expression,
        }
    case ^ast.Array_Type, ^ast.Dynamic_Array_Type,
         ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return {
            kind = .Array,
            expression = expression,
        }
    case ^ast.Pointer_Type:
        return {
            kind = .Pointer,
            expression = item.elem,
        }
    }
    return {}
}

// Resolve type syntax locally first, then consult only its exact package/import.
positional_type :: proc(
    index: ^Positional_Index, expression: ^ast.Expr, depth: int) -> Positional_Type {
    if expression == nil || depth <= 0 {
        return {}
    }
    unparenthesized := ast.unparen_expr(expression)
    #partial switch item in unparenthesized.derived {
    case ^ast.Ident:
        return positional_identifier_type(index, item, depth)
    case ^ast.Selector_Expr:
        return positional_selector_type(index, item, depth)
    case ^ast.Distinct_Type:
        return positional_type(index, item.type, depth-1)
    case ^ast.Struct_Type, ^ast.Array_Type, ^ast.Dynamic_Array_Type,
         ^ast.Fixed_Capacity_Dynamic_Array_Type, ^ast.Pointer_Type:
        return positional_aggregate_type(expression)
    case ^ast.Proc_Type:
        return {
            kind = .Procedure,
            expression = expression,
        }
    case ^ast.Map_Type, ^ast.Matrix_Type, ^ast.Bit_Set_Type,
         ^ast.Enum_Type, ^ast.Union_Type,
         ^ast.Multi_Pointer_Type, ^ast.Typeid_Type:
        return {
            kind = .Non_Struct,
            expression = expression,
        }
    }
    return {}
}

// Find an unambiguous registered procedure visible from the caller.
initializer_call_declaration :: proc(
    index: ^Positional_Index, package_id: int, name: string) -> int {
    if package_id < 0 {
        return -1
    }
    id := initializer_find_type(index.register, package_id, name)
    if id < 0 {
        return -1
    }
    declaration := initializer_type_at(index.register, id)^
    if declaration.kind != .Procedure || declaration.ambiguous ||
       !initializer_declaration_visible(
           index.register, declaration, index.file_id) ||
       (declaration.is_private && package_id != index.package_id) {
        return -1
    }
    return id
}

// Retrieve a registered signature after package and visibility checks.
initializer_registered_signature :: proc(
    index: ^Positional_Index, package_id: int,
    name: string) -> Initializer_Call_Signature {
    id := initializer_call_declaration(index, package_id, name)
    if id < 0 {
        return {}
    }
    declaration := initializer_type_at(index.register, id)
    procedure := index.register.procedures[declaration.element_id-1]
    return {
        procedure_id = declaration.element_id,
        first_parameter = procedure.first_parameter,
        parameter_count = procedure.parameter_count,
    }
}

// A local constant procedure may be resolved without retaining its syntax.
initializer_local_signature :: proc(local: ^ast.Expr) -> Initializer_Call_Signature {
    if local == nil {
        return {}
    }
    literal, valid := ast.unparen_expr(local).derived.(^ast.Proc_Lit)
    if !valid || literal.type == nil ||
       len(literal.where_clauses) > 0 {
        return {}
    }
    return {
        local_type = literal.type,
    }
}

// Respect local shadows before resolving an unqualified package procedure.
initializer_identifier_signature :: proc(
    index: ^Positional_Index, callee: ^ast.Ident) -> Initializer_Call_Signature {
    local, found := positional_named_type(index, callee)
    if found {
        binding := index.bindings[callee.name]
        if binding.scope == nil {
            return {}
        }
        if _, package_scope := binding.scope.derived.(^ast.File); !package_scope {
            return initializer_local_signature(local)
        }
    }
    if initializer_has_using_import(index.register, index.file_id) {
        return {}
    }
    return initializer_registered_signature(index, index.package_id, callee.name)
}

// Resolve an imported procedure only through an unshadowed file-local binding.
initializer_selector_signature :: proc(
    index: ^Positional_Index,
    callee: ^ast.Selector_Expr) -> Initializer_Call_Signature {
    qualifier, valid := callee.expr.derived.(^ast.Ident)
    if !valid {
        return {}
    }
    if positional_qualifier_shadowed(index, qualifier) {
        return {}
    }
    if initializer_find_type(index.register, index.package_id, qualifier.name) >= 0 {
        return {}
    }
    file := index.register.files[index.file_id]
    for import_index in file.first_import..<file.first_import+file.import_count {
        import_record := index.register.imports[import_index]
        if !import_record.core_testing || import_record.binding != qualifier.name {
            continue
        }
        if callee.field.name == "expect_value" &&
           !import_record.ambiguous && !import_record.is_using {
            return {
                testing_expect_value = true,
            }
        }
        return {}
    }
    package_id := initializer_import_package(
        index.register, index.file_id, qualifier.name)
    return initializer_registered_signature(index, package_id, callee.field.name)
}

// Resolve a selector call through an exact direct procedure field.
initializer_field_signature :: proc(
    index: ^Positional_Index,
    callee: ^ast.Selector_Expr) -> Initializer_Call_Signature {
    field_type := positional_assignment_target_type(index, callee, 32)
    if field_type.kind != .Procedure {
        return {}
    }
    if field_type.expression != nil {
        procedure := initializer_proc_type(field_type.expression, 32)
        if procedure == nil || procedure.generic {
            return {}
        }
        return {
            local_type = procedure,
        }
    }
    if field_type.procedure_id <= 0 ||
       field_type.procedure_id > len(index.register.procedures) {
        return {}
    }
    procedure := index.register.procedures[field_type.procedure_id-1]
    return {
        procedure_id = field_type.procedure_id,
        first_parameter = procedure.first_parameter,
        parameter_count = procedure.parameter_count,
    }
}

// Resolve a simple direct callee without following values or procedure groups.
initializer_call_signature :: proc(
    index: ^Positional_Index, call: ^ast.Call_Expr) -> Initializer_Call_Signature {
    if index.register == nil || call.expr == nil {
        return {}
    }
    #partial switch callee in ast.unparen_expr(call.expr).derived {
    case ^ast.Ident:
        return initializer_identifier_signature(index, callee)
    case ^ast.Selector_Expr:
        field_signature := initializer_field_signature(index, callee)
        if field_signature.local_type != nil || field_signature.procedure_id > 0 {
            return field_signature
        }
        return initializer_selector_signature(index, callee)
    }
    return {}
}

// Map one `core:testing.expect_value` argument without reading collection source.
initializer_testing_parameter :: proc(position: int, name: string) -> int {
    switch name {
    case "":
        if position < 5 {
            return position
        }
    case "t":
        return 0
    case "value":
        return 1
    case "expected":
        return 2
    case "loc":
        return 3
    case "value_expr":
        return 4
    }
    return -1
}

// Find one named or positional parameter in either a local or registered signature.
initializer_call_parameter :: proc(
    signature: Initializer_Call_Signature,
    register: ^Initializer_Register,
    position: int, name: string) -> (int, ^ast.Expr) {
    if signature.testing_expect_value {
        return initializer_testing_parameter(position, name), nil
    }
    if signature.local_type == nil {
        for slot in 0..<signature.parameter_count {
            parameter := initializer_parameter_at(
                register, signature.first_parameter+slot)
            if (name != "" && parameter.name == name) ||
               (name == "" && slot == position) {
                return slot, nil
            }
        }
        return -1, nil
    }
    slot := 0
    for field in signature.local_type.params.list {
        count := max(1, len(field.names))
        for field_index in 0..<count {
            field_name := ""
            if len(field.names) > 0 {
                field_name, _ = identifier_name(field.names[field_index])
            }
            if (name != "" && field_name == name) || (name == "" && slot == position) {
                return slot, field.type
            }
            slot += 1
        }
    }
    return -1, nil
}

// Check whether an earlier argument already mapped to this parameter slot.
initializer_call_duplicate :: proc(
    call: ^ast.Call_Expr, signature: Initializer_Call_Signature,
    register: ^Initializer_Register, position, slot: int) -> bool {
    for argument, previous in call.args[:position] {
        name := ""
        if field, named := argument.derived.(^ast.Field_Value); named {
            name, _ = identifier_name(field.field)
        }
        previous_slot, _ := initializer_call_parameter(
            signature, register, previous, name)
        if previous_slot == slot {
            return true
        }
    }
    return false
}

// Map all call arguments first, rejecting invalid or repeated mappings.
initializer_call_slot :: proc(
    call: ^ast.Call_Expr, signature: Initializer_Call_Signature,
    target: ^ast.Node, register: ^Initializer_Register) -> (int, ^ast.Expr) {
    if call.ellipsis.kind == .Ellipsis {
        return -1, nil
    }
    selected := -1
    selected_type: ^ast.Expr
    named_mode := false
    for argument, position in call.args {
        name := ""
        value: ^ast.Node = argument
        if field, named := argument.derived.(^ast.Field_Value); named {
            name, _ = identifier_name(field.field)
            if name == "" {
                return -1, nil
            }
            named_mode = true
            value = field.value
        } else if named_mode {
            return -1, nil
        }
        slot, parameter_type := initializer_call_parameter(
            signature, register, position, name)
        if slot < 0 ||
           initializer_call_duplicate(call, signature, register, position, slot) {
            return -1, nil
        }
        if value == target {
            selected, selected_type = slot, parameter_type
        }
    }
    return selected, selected_type
}

// Resolve an alias copied from a declaration in the declaring file's context.
initializer_reference_alias_type :: proc(
    register: ^Initializer_Register, declaration: ^Registered_Type,
    reference: Registered_Type_Reference,
    ctx: Initializer_Reference_Context, depth: int) -> Positional_Type {
    if initializer_has_using_import(register, declaration.file_id) {
        return {}
    }
    requester: Initializer_Lookup_Context = {
        package_id = declaration.package_id,
        file_id = ctx.file_id,
    }
    if reference.kind == .Alias {
        return initializer_registered_type(
            register, declaration.package_id, requester, reference.name, depth-1)
    }
    return initializer_registered_import_alias(register, {
        package_id = declaration.package_id,
        file_id = declaration.file_id,
        alias_name = reference.name,
        alias_binding = reference.binding,
    }, requester, depth-1)
}

// Resolve a copied field or parameter using its declaration file and package.
initializer_reference_type :: proc(
    register: ^Initializer_Register, declaration: ^Registered_Type,
    reference: Registered_Type_Reference,
    ctx: Initializer_Reference_Context, depth: int) -> Positional_Type {
    #partial switch reference.kind {
    case .Struct:
        return {
            kind = .Struct,
        }
    case .Non_Struct:
        return {
            kind = .Non_Struct,
        }
    case .Array:
        return initializer_registered_node(
            register, {
                package_id = declaration.package_id,
                file_id = ctx.file_id,
            }, ctx.array_id, depth-1)
    case .Pointer:
        return positional_resolved_pointer(initializer_reference_type(
            register, declaration, {
                kind = reference.pointee_kind,
                name = reference.name,
                binding = reference.binding,
            }, ctx, depth-1))
    case .Alias, .Imported_Alias:
        return initializer_reference_alias_type(
            register, declaration, reference, ctx, depth)
    }
    return {}
}

// Resolve a registered parameter in the procedure declaration's file and package.
initializer_parameter_type :: proc(
    index: ^Positional_Index, signature: Initializer_Call_Signature,
    slot, depth: int) -> Positional_Type {
    procedure := index.register.procedures[signature.procedure_id-1]
    declaration: Registered_Type = {
        package_id = procedure.package_id,
        file_id = procedure.file_id,
    }
    parameter := initializer_parameter_at(index.register, signature.first_parameter+slot)
    return initializer_reference_type(
        index.register, &declaration,
        parameter.reference, {
            array_id = parameter.array_id,
            file_id = index.file_id,
        }, depth)
}

// Return the bare type parameter identity for one mapped registered/local slot.
initializer_parameter_generic :: proc(
    signature: Initializer_Call_Signature, register: ^Initializer_Register,
    slot: int) -> string {
    if signature.testing_expect_value {
        if slot == 1 || slot == 2 {
            return "T"
        }
        return ""
    }
    if signature.local_type == nil {
        if slot < 0 || slot >= signature.parameter_count {
            return ""
        }
        return initializer_parameter_at(
            register, signature.first_parameter+slot).generic_name
    }
    selected: ^ast.Expr
    current := 0
    for field in signature.local_type.params.list {
        count := max(1, len(field.names))
        if slot >= current && slot < current+count {
            selected = field.type
            break
        }
        current += count
    }
    return initializer_poly_name(selected, 32)
}

// Resolve the one fixed result declared by an exact local or registered call.
positional_call_result_type :: proc(
    index: ^Positional_Index, call: ^ast.Call_Expr, depth: int) -> Positional_Type {
    if depth <= 0 || call == nil {
        return {}
    }
    signature := initializer_call_signature(index, call)
    if signature.testing_expect_value {
        return {}
    }
    if signature.local_type != nil {
        if signature.local_type.generic ||
           positional_return_slot_count(signature.local_type.results) != 1 {
            return {}
        }
        result_type := positional_return_slot_type(signature.local_type.results, 0)
        if initializer_poly_name(result_type, 32) != "" {
            return {}
        }
        return positional_type(index, result_type, depth-1)
    }
    if signature.procedure_id <= 0 ||
       signature.procedure_id > len(index.register.procedures) {
        return {}
    }
    procedure := index.register.procedures[signature.procedure_id-1]
    if procedure.generic || procedure.result_reference.kind == .Unknown {
        return {}
    }
    return initializer_reference_type(index.register, &Registered_Type{
        package_id = procedure.package_id,
        file_id = procedure.file_id,
    }, procedure.result_reference, {
        array_id = procedure.result_array_id,
        file_id = index.file_id,
    }, depth)
}

// Resolve independent type evidence for one generic sibling expression.
positional_expression_type :: proc(
    index: ^Positional_Index, expression: ^ast.Expr, depth: int) -> Positional_Type {
    if expression == nil || depth <= 0 {
        return {}
    }
    unparenthesized := ast.unparen_expr(expression)
    #partial switch item in unparenthesized.derived {
    case ^ast.Comp_Lit:
        if item.type != nil {
            return positional_type(index, item.type, depth-1)
        }
    case ^ast.Call_Expr:
        return positional_call_result_type(index, item, depth-1)
    case ^ast.Unary_Expr:
        if item.op.kind == .And {
            return positional_address_type(index, item.expr, depth-1)
        }
    case ^ast.Ident, ^ast.Selector_Expr, ^ast.Index_Expr, ^ast.Deref_Expr:
        return positional_assignment_target_type(index, expression, depth-1)
    }
    return {}
}

// Compare concrete type identities without collapsing aggregate kind alone.
positional_same_type :: proc(left, right: Positional_Type) -> bool {
    if left.kind == .Unknown || right.kind == .Unknown ||
       left.kind != right.kind {
        return false
    }
    if left.kind == .Pointer &&
       (left.pointer_depth != right.pointer_depth ||
        left.resolved_kind != right.resolved_kind) {
        return false
    }
    if left.registered_id > 0 || right.registered_id > 0 {
        return left.registered_id == right.registered_id &&
            left.requester_package_id == right.requester_package_id
    }
    if left.expression != nil || right.expression != nil {
        return left.expression == right.expression
    }
    return left.package_directory == right.package_directory &&
        left.declaration_name == right.declaration_name
}

// Infer a bare type parameter from the other mapped arguments in the call.
positional_generic_call_type :: proc(
    index: ^Positional_Index, call: ^ast.Call_Expr,
    signature: Initializer_Call_Signature, selected, depth: int) -> Positional_Type {
    generic_name := initializer_parameter_generic(
        signature, index.register, selected)
    if generic_name == "" {
        return {}
    }
    resolved: Positional_Type
    for argument, position in call.args {
        name := ""
        value: ^ast.Expr = argument
        if field, named := argument.derived.(^ast.Field_Value); named {
            name, _ = identifier_name(field.field)
            value = field.value
        }
        slot, _ := initializer_call_parameter(
            signature, index.register, position, name)
        if slot == selected || slot < 0 ||
           initializer_parameter_generic(
               signature, index.register, slot) != generic_name {
            continue
        }
        candidate := positional_expression_type(index, value, depth-1)
        if candidate.kind == .Unknown {
            continue
        }
        if resolved.kind != .Unknown && !positional_same_type(resolved, candidate) {
            return {}
        }
        resolved = candidate
    }
    return resolved
}

// Preserve the origin of a proof without changing its aggregate classification.
positional_with_proof :: proc(
    resolved: Positional_Type, proof: Positional_Proof) -> Positional_Type {
    return {
        kind = resolved.kind,
        expression = resolved.expression,
        registered_id = resolved.registered_id,
        procedure_id = resolved.procedure_id,
        requester_package_id = resolved.requester_package_id,
        proof = proof,
        package_directory = resolved.package_directory,
        declaration_name = resolved.declaration_name,
    }
}

// Resolve the parameter of a direct call, including named argument values.
positional_call_type :: proc(
    index: ^Positional_Index, call: ^ast.Call_Expr,
    target: ^ast.Node, depth: int) -> Positional_Type {
    signature := initializer_call_signature(index, call)
    if signature.local_type == nil && signature.procedure_id == 0 &&
       !signature.testing_expect_value {
        return {}
    }
    slot, local_type := initializer_call_slot(call, signature, target, index.register)
    if slot < 0 {
        return {}
    }
    if signature.local_type != nil {
        if initializer_parameter_generic(
            signature, index.register, slot) != "" {
            return positional_with_proof(positional_generic_call_type(
                index, call, signature, slot, depth-1), .Direct_Call)
        }
        return positional_with_proof(
            positional_type(index, local_type, depth-1), .Direct_Call)
    }
    if signature.testing_expect_value {
        return positional_with_proof(positional_generic_call_type(
            index, call, signature, slot, depth-1), .Direct_Call)
    }
    if initializer_parameter_generic(signature, index.register, slot) != "" {
        return positional_with_proof(positional_generic_call_type(
            index, call, signature, slot, depth-1), .Direct_Call)
    }
    return positional_with_proof(
        initializer_parameter_type(index, signature, slot, depth-1), .Direct_Call)
}

// Resolve a named call argument only when its field belongs directly to the call.
positional_named_call_type :: proc(
    index: ^Positional_Index, field: ^ast.Field_Value,
    node: ^ast.Node, depth: int) -> Positional_Type {
    call_node := index.parents[cast(^ast.Node)field]
    if call_node == nil || field.value != node {
        return {}
    }
    if call, valid := call_node.derived.(^ast.Call_Expr); valid {
        return positional_call_type(index, call, node, depth-1)
    }
    return {}
}

// Resolve one exact direct field from an inline struct's current-file syntax.
positional_local_field_type :: proc(
    index: ^Positional_Index, base: Positional_Type,
    name: string, depth: int) -> Positional_Type {
    structure := initializer_struct_type(base.expression)
    if structure == nil || structure.fields == nil ||
       structure.poly_params != nil || len(structure.where_clauses) > 0 {
        return {}
    }
    selected: ^ast.Expr
    matches := 0
    for field in structure.fields.list {
        if .Using in field.flags {
            continue
        }
        for field_name in field.names {
            identifier, valid := identifier_name(field_name)
            if valid && identifier == name {
                selected = field.type
                matches += 1
            }
        }
    }
    if matches != 1 {
        return {}
    }
    return positional_type(index, selected, depth-1)
}

// Resolve one exact direct field from a registered canonical struct declaration.
positional_registered_field_type :: proc(
    index: ^Positional_Index, base: Positional_Type,
    name: string, depth: int) -> Positional_Type {
    if base.registered_id <= 0 || base.registered_id > index.register.type_count {
        return {}
    }
    declaration := initializer_type_at(index.register, base.registered_id-1)^
    selected := -1
    for offset in 0..<declaration.field_count {
        field_id := declaration.first_field + offset
        if field_id < 0 || field_id >= index.register.field_count {
            return {}
        }
        if initializer_field_at(index.register, field_id).name == name {
            if selected >= 0 {
                return {}
            }
            selected = field_id
        }
    }
    if selected < 0 {
        return {}
    }
    field := initializer_field_at(index.register, selected)
    if field.procedure_id > 0 {
        return {
            kind = .Procedure,
            procedure_id = field.procedure_id,
        }
    }
    return initializer_reference_type(
        index.register, &declaration, field.reference, {
            array_id = field.array_id,
            file_id = index.file_id,
        }, depth)
}

// Resolve an initializer member only when its containing literal is a direct struct.
positional_named_field_type :: proc(
    index: ^Positional_Index, field: ^ast.Field_Value,
    node: ^ast.Node, depth: int) -> Positional_Type {
    if index.register == nil || field.value != node {
        return {}
    }
    literal_node := index.parents[cast(^ast.Node)field]
    if literal_node == nil {
        return {}
    }
    literal, valid := literal_node.derived.(^ast.Comp_Lit)
    if !valid {
        return {}
    }
    name, named := identifier_name(field.field)
    if !named {
        return {}
    }
    base := positional_literal_type(index, literal, depth-1)
    if base.kind != .Struct {
        return {}
    }
    if base.expression != nil {
        return positional_with_proof(
            positional_local_field_type(index, base, name, depth), .Named_Field)
    }
    return positional_with_proof(
        positional_registered_field_type(index, base, name, depth), .Named_Field)
}

// Resolve a direct field without attaching initializer-specific proof metadata.
positional_direct_field_type :: proc(
    index: ^Positional_Index, base: Positional_Type,
    name: string, depth: int) -> Positional_Type {
    if base.kind != .Struct {
        return {}
    }
    if base.expression != nil {
        return positional_local_field_type(index, base, name, depth)
    }
    return positional_registered_field_type(index, base, name, depth)
}

// Return the nearest visible value scope distance, or -1 when it is not visible.
positional_value_scope_distance :: proc(
    index: ^Positional_Index, reference: ^ast.Node, scope: ^ast.Node) -> int {
    distance := 0
    for node := index.parents[reference]; node != nil; node = index.parents[node] {
        if node == scope {
            return distance
        }
        distance += 1
    }
    return -1
}

// Select the nearest visible assignment binding before its type is interpreted.
positional_selected_value_binding :: proc(
    index: ^Positional_Index, identifier: ^ast.Ident) -> (int, bool) {
    best := -1
    best_distance := max(int)
    latest_offset := -1
    ambiguous := false
    for binding, candidate in index.value_bindings {
        if binding.qualifier_only || binding.name != identifier.name {
            continue
        }
        distance := positional_value_scope_distance(
            index, cast(^ast.Node)identifier, binding.scope)
        if distance < 0 {
            continue
        }
        if !binding.parameter &&
           binding.declaration.pos.offset >= identifier.pos.offset {
            continue
        }
        if distance < best_distance {
            best, best_distance = candidate, distance
            latest_offset = binding.declaration.pos.offset
            ambiguous = false
        } else if distance == best_distance {
            if binding.declaration.pos.offset > latest_offset {
                best = candidate
                latest_offset = binding.declaration.pos.offset
                ambiguous = false
            } else if binding.declaration.pos.offset == latest_offset {
                ambiguous = true
            }
        }
    }
    valid := best >= 0 && !ambiguous
    return valid ? best : -1, valid
}

// Require an unqualified `new` call to identify Odin's unshadowed predeclared builtin.
positional_predeclared_new :: proc(
    index: ^Positional_Index, call: ^ast.Call_Expr) -> bool {
    callee, valid := ast.unparen_expr(call.expr).derived.(^ast.Ident)
    if !valid || callee.name != "new" || len(call.args) == 0 {
        return false
    }
    if _, shadowed := positional_selected_value_binding(index, callee);
       shadowed {
        return false
    }
    if index.register == nil ||
       initializer_find_type(index.register, index.package_id, "new") >= 0 ||
       initializer_has_using_import(index.register, index.file_id) {
        return false
    }
    file := index.register.files[index.file_id]
    for import_index in file.first_import..<file.first_import+file.import_count {
        if index.register.imports[import_index].binding == "new" {
            return false
        }
    }
    return true
}

// Wrap one resolved aggregate identity in a file-local pointer proof.
positional_resolved_pointer :: proc(
    base: Positional_Type) -> Positional_Type {
    if base.kind == .Unknown || base.kind == .Pointer {
        return {}
    }
    result := base
    result.resolved_kind = base.kind
    result.kind = .Pointer
    result.pointer_depth = 1
    return result
}

// Preserve one inferred pointer without allocating storage outside the file index.
positional_address_type :: proc(
    index: ^Positional_Index, operand: ^ast.Expr, depth: int) -> Positional_Type {
    return positional_resolved_pointer(
        positional_assignment_target_type(index, operand, depth-1))
}

// Resolve copies, address-of paths, and the predeclared `new(T, ...)` root.
positional_value_expression_type :: proc(
    index: ^Positional_Index, value: ^ast.Expr, depth: int) -> Positional_Type {
    if value == nil || depth <= 0 {
        return {}
    }
    expression := ast.unparen_expr(value)
    #partial switch item in expression.derived {
    case ^ast.Ident:
        return positional_value_binding_type(index, item, depth-1)
    case ^ast.Unary_Expr:
        if item.op.kind == .And {
            return positional_address_type(index, item.expr, depth-1)
        }
    case ^ast.Call_Expr:
        if positional_predeclared_new(index, item) &&
           len(item.args) > 0 {
            return {
                kind = .Pointer,
                expression = ast.unparen_expr(item.args[0]),
            }
        }
    }
    return {}
}

// Resolve one nearest assignment root, treating unsupported nearer bindings as blockers.
positional_value_binding_type :: proc(
    index: ^Positional_Index, identifier: ^ast.Ident, depth: int) -> Positional_Type {
    best, valid := positional_selected_value_binding(index, identifier)
    if !valid {
        return {}
    }
    binding := index.value_bindings[best]
    if binding.type != nil {
        return positional_type(index, binding.type, depth-1)
    }
    return positional_value_expression_type(index, binding.value, depth-1)
}

// Follow one resolved or locally explicit pointee.
positional_pointer_type :: proc(
    index: ^Positional_Index, base: Positional_Type, depth: int) -> Positional_Type {
    if base.kind != .Pointer || depth <= 0 {
        return {}
    }
    if base.resolved_kind != .Unknown && base.pointer_depth > 0 {
        result := base
        result.pointer_depth -= 1
        result.kind = result.resolved_kind if result.pointer_depth == 0 else .Pointer
        return result
    }
    if base.expression == nil {
        return {}
    }
    return positional_type(index, base.expression, depth-1)
}

// Walk one assignment destination from root binding to exact terminal type.
positional_assignment_target_type :: proc(
    index: ^Positional_Index, target: ^ast.Expr, depth: int) -> Positional_Type {
    if target == nil || depth <= 0 {
        return {}
    }
    expression := ast.unparen_expr(target)
    #partial switch item in expression.derived {
    case ^ast.Ident:
        return positional_value_binding_type(index, item, depth)
    case ^ast.Selector_Expr:
        base := positional_assignment_target_type(index, item.expr, depth-1)
        owner := base
        if owner.kind == .Pointer {
            owner = positional_pointer_type(index, owner, depth-1)
        }
        return positional_direct_field_type(index, owner, item.field.name, depth-1)
    case ^ast.Index_Expr:
        base := positional_assignment_target_type(index, item.expr, depth-1)
        return positional_array_type(index, base, depth-1)
    case ^ast.Deref_Expr:
        base := positional_assignment_target_type(index, item.expr, depth-1)
        return positional_pointer_type(index, base, depth-1)
    }
    return {}
}

// Match a plain-assignment RHS to its exact destination slot.
positional_assignment_type :: proc(
    index: ^Positional_Index, statement: ^ast.Assign_Stmt,
    node: ^ast.Node, depth: int) -> Positional_Type {
    if statement.op.kind != .Eq ||
       len(statement.lhs) != len(statement.rhs) ||
       len(statement.rhs) == 0 {
        return {}
    }
    selected := -1
    for value, slot in statement.rhs {
        if value == node {
            if selected >= 0 {
                return {}
            }
            selected = slot
        }
    }
    if selected < 0 {
        return {}
    }
    return positional_with_proof(
        positional_assignment_target_type(index, statement.lhs[selected], depth),
        .Assignment_Target)
}

// Resolve a typed declaration only for one of its direct values.
positional_declared_literal_type :: proc(
    index: ^Positional_Index, declaration: ^ast.Value_Decl,
    node: ^ast.Node, depth: int) -> Positional_Type {
    for value in declaration.values {
        if value == node {
            return positional_type(index, declaration.type, depth-1)
        }
    }
    return {}
}

// Count expanded declared result slots without inferring multi-value expressions.
positional_return_slot_count :: proc(results: ^ast.Field_List) -> int {
    if results == nil {
        return 0
    }
    count := 0
    for field in results.list {
        count += max(1, len(field.names))
    }
    return count
}

// Find the declared type at one exact, expanded result slot.
positional_return_slot_type :: proc(
    results: ^ast.Field_List, selected: int) -> ^ast.Expr {
    slot := 0
    for field in results.list {
        count := max(1, len(field.names))
        if selected >= slot && selected < slot+count {
            return field.type
        }
        slot += count
    }
    return nil
}

// Resolve a direct return expression only against its innermost procedure.
positional_return_type :: proc(
    index: ^Positional_Index, statement: ^ast.Return_Stmt,
    node: ^ast.Node, depth: int) -> Positional_Type {
    procedure: ^ast.Proc_Lit
    for parent := index.parents[cast(^ast.Node)statement];
         parent != nil; parent = index.parents[parent] {
        literal, found := parent.derived.(^ast.Proc_Lit)
        if found {
            procedure = literal
            break
        }
    }
    if procedure == nil || procedure.type == nil || depth <= 0 {
        return {}
    }
    slot_count := positional_return_slot_count(procedure.type.results)
    if len(statement.results) != slot_count {
        return {}
    }
    selected := -1
    for result, position in statement.results {
        if result == node {
            selected = position
            break
        }
    }
    result_type := positional_return_slot_type(
        procedure.type.results, selected)
    if result_type == nil {
        return {}
    }
    return positional_with_proof(
        positional_type(index, result_type, depth-1), .Return_Result)
}

// Resolve one direct literal parent context after transparent wrappers are removed.
positional_literal_parent :: proc(
    index: ^Positional_Index, literal: ^ast.Comp_Lit) -> (^ast.Node, ^ast.Node) {
    node: ^ast.Node = literal
    parent := index.parents[node]
    for parent != nil {
        if _, wrapped := parent.derived.(^ast.Paren_Expr); !wrapped {
            break
        }
        node, parent = parent, index.parents[parent]
    }
    return node, parent
}

// Resolve one direct literal parent context after transparent wrappers are removed.
positional_parent_literal_type :: proc(
    index: ^Positional_Index, literal: ^ast.Comp_Lit, depth: int) -> Positional_Type {
    node, parent := positional_literal_parent(index, literal)
    if parent == nil {
        return {}
    }
    #partial switch item in parent.derived {
    case ^ast.Value_Decl:
        return positional_with_proof(
            positional_declared_literal_type(index, item, node, depth), .Declared_Type)
    case ^ast.Comp_Lit:
        base := positional_literal_type(index, item, depth-1)
        return positional_with_proof(
            positional_array_type(index, base, depth-1), .Nested_Element)
    case ^ast.Call_Expr:
        return positional_call_type(index, item, node, depth-1)
    case ^ast.Field_Value:
        call_type := positional_named_call_type(index, item, node, depth)
        if call_type.kind != .Unknown {
            return call_type
        }
        return positional_named_field_type(index, item, node, depth)
    case ^ast.Return_Stmt:
        return positional_return_type(index, item, node, depth)
    case ^ast.Assign_Stmt:
        return positional_assignment_type(index, item, node, depth)
    }
    return {}
}

// Infer direct typed values, call parameters, returns, and nested array elements.
positional_literal_type :: proc(
    index: ^Positional_Index, literal: ^ast.Comp_Lit, depth: int) -> Positional_Type {
    if depth <= 0 {
        return {}
    }
    if literal.type != nil {
        return positional_with_proof(
            positional_type(index, literal.type, depth), .Explicit_Type)
    }
    return positional_parent_literal_type(index, literal, depth)
}

// Resolve nested rows through local array syntax, including imported element types.
positional_array_type :: proc(
    index: ^Positional_Index, base: Positional_Type, depth: int) -> Positional_Type {
    if depth <= 0 {
        return {}
    }
    if base.expression != nil {
        #partial switch item in ast.unparen_expr(base.expression).derived {
        case ^ast.Array_Type:
            return positional_type(index, item.elem, depth-1)
        case ^ast.Dynamic_Array_Type:
            return positional_type(index, item.elem, depth-1)
        case ^ast.Fixed_Capacity_Dynamic_Array_Type:
            return positional_type(index, item.elem, depth-1)
        case ^ast.Matrix_Type:
            return base
        }
    }
    if base.registered_id > 0 && index.register != nil {
        element_id := initializer_type_at(index.register, base.registered_id-1).element_id
        return initializer_registered_node(
            index.register, {
                package_id = base.requester_package_id,
                file_id = index.file_id,
            },
            element_id, depth-1)
    }
    return {}
}

// Empty and fully named literals are not positional candidates.
positional_candidate :: proc(literal: ^ast.Comp_Lit) -> bool {
    for element in literal.elems {
        if _, named := element.derived.(^ast.Field_Value); !named {
            return true
        }
    }
    return false
}

// Record the exclusive proof path for one confirmed positional struct.
positional_count_struct_proof :: proc(
    counts: ^Positional_Counts, proof: Positional_Proof) {
    #partial switch proof {
    case .Explicit_Type:
        counts.explicit_type += 1
    case .Declared_Type:
        counts.declared_type += 1
    case .Direct_Call:
        counts.direct_call += 1
    case .Return_Result:
        counts.return_result += 1
    case .Nested_Element:
        counts.nested_element += 1
    case .Named_Field:
        counts.named_field += 1
    case .Assignment_Target:
        counts.assignment_target += 1
    }
}

// Unknown types contribute coverage counts but never style diagnostics.
collect_positional_initializer :: proc(
    data: ^Analysis_Visitor_Data, literal: ^ast.Comp_Lit) {
    if !positional_candidate(literal) {
        return
    }
    resolved := positional_literal_type(data.positional_index, literal, 32)
    if resolved.kind == .Unknown {
        data.positional_counts.unresolved += 1
        return
    }
    if resolved.kind != .Struct {
        data.positional_counts.non_structs += 1
        return
    }
    data.positional_counts.structs += 1
    positional_count_struct_proof(data.positional_counts, resolved.proof)
    append_initializer_finding(data.findings, {
        rule_id = POSITIONAL_STRUCT_RULE,
        line = literal.open.line,
        column = literal.open.column,
        message = "Name every supplied field in a nonempty struct initializer.",
        subject = resolved.declaration_name,
        target = resolved.package_directory,
        certainty = "definite",
    })
}

// Snapshot the bounded register's run-owned, non-AST evidence.
initializer_register_evidence :: proc(
    register: ^Initializer_Register) -> Initializer_Register_Evidence {
    return {
        limit = register.limit,
        high_water = register.high_water,
        declaration_count = register.declaration_count,
        parameter_count = register.parameter_count,
        field_count = register.field_count,
    }
}
