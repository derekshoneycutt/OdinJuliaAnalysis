package main

import "base:runtime"
import "core:odin/ast"
import "core:os"
import "core:path/filepath"
import "core:strings"

STRUCT_INITIALIZER_RULE :: "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS"

Initializer_Node :: struct {
    file: ^ast.File,
    parent: ^ast.Node,
}

Initializer_Binding :: struct {
    declared: ^ast.Expr,
    value: ^ast.Expr,
    conditional: bool,
}

Initializer_Scope_Key :: struct {
    scope: ^ast.Node,
    name: string,
}

Initializer_Index :: struct {
    allocator: runtime.Allocator,
    files: map[string]^ast.File,
    directories: map[string][]os.File_Info,
    nodes: map[^ast.Node]Initializer_Node,
    bindings: map[Initializer_Scope_Key]Initializer_Binding,
    collections: map[string]string,
}

Initializer_Index_Walk :: struct {
    index: ^Initializer_Index,
    file: ^ast.File,
    parent: ^ast.Node,
}

Initializer_Check_Walk :: struct {
    index: ^Initializer_Index,
    findings: ^[dynamic]Finding,
}

Initializer_Slot :: struct {
    name: string,
    position: int,
    map_key: bool,
}

Initializer_Group_Query :: struct {
    slot: Initializer_Slot,
    parameter: bool,
}

Initializer_Type :: struct {
    expression: ^ast.Expr,
    // Matrix rows are aggregates, but have no separate type expression.
    matrix_row: bool,
}

Initializer_Scalar :: enum {
    Unknown,
    Numeric,
    String,
    Boolean,
}

// Keep declarations local to the same lexical blocks used by the AST walk.
initializer_scope :: proc(node: ^ast.Node) -> ^ast.Node {
    #partial switch _ in node.derived {
    case ^ast.Block_Stmt, ^ast.Case_Clause, ^ast.If_Stmt, ^ast.For_Stmt,
         ^ast.Range_Stmt, ^ast.Switch_Stmt, ^ast.Type_Switch_Stmt, ^ast.Proc_Lit,
         ^ast.Struct_Type, ^ast.File:
        return node
    }
    return nil
}

// Conditional package declarations can vary with target and #config.
initializer_declaration_scope :: proc(
    index: ^Initializer_Index,
    node: ^ast.Node) -> (scope: ^ast.Node, conditional: bool) {
    for parent := index.nodes[node].parent; parent != nil;
        parent = index.nodes[parent].parent {
        if _, is_when := parent.derived.(^ast.When_Stmt); is_when {
            conditional = true
        }
        if block, is_block := parent.derived.(^ast.Block_Stmt); is_block {
            outer := index.nodes[block].parent
            if outer != nil {
                if _, is_when := outer.derived.(^ast.When_Stmt); is_when {
                    continue
                }
            }
        }
        if scope = initializer_scope(parent); scope != nil {
            return
        }
    }
    return
}

// Retain ambiguous bindings so lookup cannot fall through to a shadowed name.
index_initializer_binding :: proc(
    index: ^Initializer_Index, scope: ^ast.Node, name: ^ast.Expr,
    binding: Initializer_Binding) {
    identifier, ok := identifier_name(name)
    if !ok || identifier == "_" || scope == nil {
        return
    }
    key: Initializer_Scope_Key = {
        scope = scope,
        name = identifier,
    }
    if _, exists := index.bindings[key]; exists {
        index.bindings[key] = {
            conditional = true,
        }
    } else {
        index.bindings[key] = binding
    }
}

// Index declarations for type lookup.
index_initializer_node :: proc(walk: ^Initializer_Index_Walk, node: ^ast.Node) {
    #partial switch item in node.derived {
    case ^ast.Value_Decl:
        scope, conditional := initializer_declaration_scope(walk.index, node)
        for name, i in item.names {
            value := item.values[i] if len(item.names) == len(item.values) else nil
            index_initializer_binding(walk.index, scope, name, {
                declared = item.type,
                value = value,
                conditional = conditional,
            })
        }
    case ^ast.Proc_Lit:
        index_initializer_parameters(walk.index, item, item.type.params)
        index_initializer_parameters(walk.index, item, item.type.results)
    }
}

// Parameter and named result types participate in local name lookup.
index_initializer_parameters :: proc(
    index: ^Initializer_Index, scope: ^ast.Node, fields: ^ast.Field_List) {
    if fields == nil {
        return
    }
    for field in fields.list {
        for name in field.names {
            index_initializer_binding(index, scope, name, {
                declared = field.type,
                value = field.default_value,
            })
        }
    }
}

// Track AST parents for recovering the expected type of a bare literal.
visit_initializer_index :: proc(
    visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    walk := (^Initializer_Index_Walk)(visitor.data)
    if node == nil {
        walk.parent = walk.index.nodes[walk.parent].parent
        return visitor
    }
    walk.index.nodes[node] = {
        file = walk.file,
        parent = walk.parent,
    }
    index_initializer_node(walk, node)
    walk.parent = node
    return visitor
}

// Index dependency files for lookup without collecting their lint candidates.
index_initializer_file :: proc(index: ^Initializer_Index, file: ^ast.File) {
    walk: Initializer_Index_Walk = {
        index = index,
        file = file,
    }
    visitor: ast.Visitor = {
        visit = visit_initializer_index,
        data = rawptr(&walk),
    }
    ast.walk(&visitor, file)
}

// Load sibling declarations even when file discovery excluded the dependency files.
initializer_package :: proc(
    index: ^Initializer_Index, directory: string) -> []os.File_Info {
    if cached, ok := index.directories[directory]; ok {
        return cached
    }
    handle, open_error := os.open(directory)
    if open_error != nil {
        index.directories[directory] = nil
        return nil
    }
    defer os.close(handle)
    entries, read_error := os.read_directory(handle, -1, index.allocator)
    if read_error == nil {
        index.directories[directory] = entries
    }
    return index.directories[directory]
}

// Parse and index a dependency only once, on demand.
initializer_dependency :: proc(
    index: ^Initializer_Index, directory, name: string) -> ^ast.File {
    if !strings.ends_with(name, ".odin") {
        return nil
    }
    path, error := filepath.join({directory, name})
    if error != nil {
        return nil
    }
    if file, cached := index.files[path]; cached {
        return file if file != nil && file.syntax_error_count == 0 else nil
    }
    file, parsed := parse_odin_file(path, index.allocator)
    if parsed && file.syntax_error_count == 0 {
        index_initializer_file(index, file)
    } else {
        file = nil
    }
    index.files[path] = file
    return file
}

// Find an unambiguous package declaration, independent of filesystem order.
initializer_package_binding :: proc(
    index: ^Initializer_Index,
    directory, package_name: string,
    name: string) -> (binding: Initializer_Binding, found: bool) {
    for entry in initializer_package(index, directory) {
        file := initializer_dependency(index, directory, entry.name)
        if file == nil || (package_name != "" && file.pkg_name != package_name) {
            continue
        }
        if candidate, ok := index.bindings[{
            scope = file,
            name = name,
        }]; ok {
            if found {
                return {
                    conditional = true,
                }, true
            }
            binding, found = candidate, true
        }
    }
    return
}

// Prefer lexical bindings over package-wide declarations.
initializer_lookup :: proc(
    index: ^Initializer_Index, node: ^ast.Node,
    name: string) -> (Initializer_Binding, bool) {
    file := index.nodes[node].file
    for parent := index.nodes[node].parent; parent != nil;
        parent = index.nodes[parent].parent {
        if parent == file {
            break
        }
        if binding, ok := index.bindings[{
            scope = parent,
            name = name,
        }]; ok {
            return binding, true
        }
    }
    if file == nil {
        return {}, false
    }
    return initializer_package_binding(
        index, filepath.dir(file.fullpath), file.pkg_name, name)
}

// Follow an import alias to the package directory, including configured collections.
initializer_import_path :: proc(
    index: ^Initializer_Index, file: ^ast.File,
    declaration: ^ast.Import_Decl) -> string {
    target := strings.trim(declaration.relpath.text, "\"")
    root := filepath.dir(file.fullpath)
    collection, separator, relative := strings.partition(target, ":")
    if separator != "" {
        root = index.collections[collection]
        if root == "" {
            return ""
        }
        target = relative
    }
    path, error := filepath.join({root, target})
    return path if error == nil else ""
}

// Resolve a qualified AST reference without guessing from its spelling.
initializer_import_binding :: proc(
    index: ^Initializer_Index,
    selector: ^ast.Selector_Expr) -> (Initializer_Binding, bool) {
    alias, ok := identifier_name(selector.expr)
    file := index.nodes[selector].file
    if !ok || file == nil {
        return {}, false
    }
    if _, shadowed := initializer_lookup(index, selector, alias); shadowed {
        return {}, false
    }
    for declaration in file.imports {
        name := declaration.name.text
        if name != "" && name != alias {
            continue
        }
        path := initializer_import_path(index, file, declaration)
        if path == "" {
            continue
        }
        if name == "" {
            name = filepath.base(path)
            for entry in initializer_package(index, path) {
                imported := initializer_dependency(index, path, entry.name)
                if imported != nil {
                    name = imported.pkg_name
                    break
                }
            }
        }
        if name == alias {
            return initializer_package_binding(index, path, "", selector.field.name)
        }
    }
    return {}, false
}

// Resolve type names, distinct wrappers and polymorphic type applications.
initializer_base_type :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr, depth: int) -> ^ast.Expr {
    if expression == nil || depth <= 0 {
        return nil
    }
    #partial switch item in expression.derived {
    case ^ast.Paren_Expr:
        return initializer_base_type(index, item.expr, depth - 1)
    case ^ast.Distinct_Type:
        return initializer_base_type(index, item.type, depth - 1)
    case ^ast.Call_Expr:
        return initializer_applied_base(index, item, depth - 1)
    case ^ast.Ident, ^ast.Selector_Expr:
        binding, found := initializer_reference(index, expression)
        if found && !binding.conditional {
            value := binding.declared if binding.declared != nil else binding.value
            return initializer_base_type(index, value, depth - 1)
        }
        if !found && initializer_scalar(expression) != .Unknown {
            return expression
        }
        return nil
    case ^ast.Struct_Type, ^ast.Union_Type, ^ast.Enum_Type, ^ast.Bit_Set_Type,
         ^ast.Bit_Field_Type, ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Map_Type,
         ^ast.Fixed_Capacity_Dynamic_Array_Type, ^ast.Matrix_Type, ^ast.Pointer_Type,
         ^ast.Multi_Pointer_Type, ^ast.Proc_Lit, ^ast.Proc_Type, ^ast.Proc_Group:
        return expression
    }
    return nil
}

// Only struct and union type constructors can be applied here.
initializer_applied_base :: proc(
    index: ^Initializer_Index, call: ^ast.Call_Expr, depth: int) -> ^ast.Expr {
    base := initializer_base_type(index, call.expr, depth)
    if base != nil {
        #partial switch _ in base.derived {
        case ^ast.Struct_Type, ^ast.Union_Type:
            return base
        }
    }
    return nil
}

// Only reject overloads on scalar categories that Odin cannot implicitly interchange.
initializer_scalar :: proc(expression: ^ast.Expr) -> Initializer_Scalar {
    if expression == nil {
        return .Unknown
    }
    if literal, ok := expression.derived.(^ast.Basic_Lit); ok {
        #partial switch literal.tok.kind {
        case .String:
            return .String
        case .Integer, .Float:
            return .Numeric
        }
    }
    name, ok := identifier_name(expression)
    if !ok {
        return .Unknown
    }
    switch name {
    case "bool", "b8", "b16", "b32", "b64", "true", "false":
        return .Boolean
    case "string", "cstring":
        return .String
    case "int", "uint", "uintptr", "i8", "i16", "i32", "i64", "i128",
         "u8", "u16", "u32", "u64", "u128", "f16", "f32", "f64",
         "byte", "rune":
        return .Numeric
    }
    return .Unknown
}

// Find a declaration for a bare or package-qualified name.
initializer_reference :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr) -> (Initializer_Binding, bool) {
    if expression == nil {
        return {}, false
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Ident:
        return initializer_lookup(index, item, item.name)
    case ^ast.Selector_Expr:
        return initializer_import_binding(index, item)
    }
    return {}, false
}

// Select a named field or flatten a field list's grouped declarations by position.
initializer_field_type :: proc(
    fields: ^ast.Field_List, name: string, position: int) -> ^ast.Expr {
    if fields == nil {
        return nil
    }
    remaining := position
    for field in fields.list {
        if name == "" {
            width := max(1, len(field.names))
            if remaining >= 0 && remaining < width {
                return field.type
            }
            remaining -= width
            continue
        }
        for identifier in field.names {
            if field_name, ok := identifier_name(identifier); ok && field_name == name {
                return field.type
            }
        }
    }
    return nil
}

// Recover explicit types and straightforward inferred bindings used on assignment LHSs.
initializer_value_type :: proc(
    index: ^Initializer_Index, input: ^ast.Expr, depth: int) -> ^ast.Expr {
    if input == nil || depth <= 0 {
        return nil
    }
    expression := ast.unparen_expr(input)
    if binding, found := initializer_reference(index, expression); found {
        if binding.conditional || binding.declared != nil {
            return binding.declared if !binding.conditional else nil
        }
        return initializer_value_type(index, binding.value, depth - 1)
    }
    #partial switch item in expression.derived {
    case ^ast.Comp_Lit:
        return item.type
    case ^ast.Type_Cast:
        return item.type
    case ^ast.Call_Expr:
        return initializer_call_result(index, item, depth - 1)
    case ^ast.Selector_Expr:
        return initializer_selector_type(index, item, depth - 1)
    case ^ast.Index_Expr:
        base := initializer_value_type(index, item.expr, depth - 1)
        return initializer_element_type(index, base, {}, depth - 1).expression
    case ^ast.Deref_Expr:
        return initializer_indirect_type(index, item.expr, depth - 1, true)
    }
    return nil
}

// Field selection accepts both a struct value and Odin's implicit pointer dereference.
initializer_selector_type :: proc(
    index: ^Initializer_Index, selector: ^ast.Selector_Expr, depth: int) -> ^ast.Expr {
    base := initializer_indirect_type(index, selector.expr, depth, false)
    if structure, ok := initializer_structure(index, base, depth); ok {
        return initializer_field_type(structure.fields, selector.field.name, 0)
    }
    return nil
}

// Look through a pointer, requiring one only for explicit dereference.
initializer_indirect_type :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr,
    depth: int, require_pointer: bool) -> ^ast.Expr {
    nominal := initializer_value_type(index, expression, depth)
    base := initializer_base_type(index, nominal, depth)
    if base != nil {
        if pointer, ok := base.derived.(^ast.Pointer_Type); ok {
            return pointer.elem
        }
    }
    return nil if require_pointer else base
}

// Do not mistake a procedure group for the type of its return value.
initializer_call_result :: proc(
    index: ^Initializer_Index, call: ^ast.Call_Expr, depth: int) -> ^ast.Expr {
    if signature := initializer_proc_type(index, call.expr, depth); signature != nil {
        return initializer_field_type(signature.results, "", 0)
    }
    base := initializer_base_type(index, call.expr, depth)
    if base != nil {
        if group, ok := base.derived.(^ast.Proc_Group); ok {
            return initializer_group_type(index, group, call, {}, depth - 1)
        }
        return call.expr
    }
    return nil
}

// Resolve a struct without conflating it with a pointer or an array of structs.
initializer_structure :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr,
    depth: int) -> (^ast.Struct_Type, bool) {
    base := initializer_base_type(index, expression, depth)
    if base != nil {
        return base.derived.(^ast.Struct_Type)
    }
    return nil, false
}

// Resolve a declared procedure or a value with a procedure type.
initializer_proc_type :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr, depth: int) -> ^ast.Proc_Type {
    base := initializer_base_type(index, expression, depth)
    if base == nil {
        return nil
    }
    #partial switch item in base.derived {
    case ^ast.Proc_Lit:
        return item.type
    case ^ast.Proc_Type:
        return item
    }
    return nil
}

// Propagate the parent aggregate's field or element type to a nested literal.
initializer_element_type :: proc(
    index: ^Initializer_Index, expression: ^ast.Expr,
    slot: Initializer_Slot, depth: int) -> Initializer_Type {
    base := initializer_base_type(index, expression, depth)
    if base == nil {
        return {}
    }
    #partial switch item in base.derived {
    case ^ast.Struct_Type:
        field_type := initializer_field_type(item.fields, slot.name, slot.position)
        return {
            expression = initializer_specialized_field(
                index, expression, item, field_type, depth),
        }
    case ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return {
            expression = initializer_array_element(base),
        }
    case ^ast.Map_Type:
        return {
            expression = item.key if slot.map_key else item.value,
        }
    case ^ast.Matrix_Type:
        return {
            expression = item.elem,
            matrix_row = true,
        }
    }
    return {}
}

// Read the element expression from the three array forms.
initializer_array_element :: proc(base: ^ast.Expr) -> ^ast.Expr {
    #partial switch item in base.derived {
    case ^ast.Array_Type:
        return item.elem
    case ^ast.Dynamic_Array_Type:
        return item.elem
    case ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return item.elem
    }
    return nil
}

// Substitute a direct type parameter in an instantiated struct's field declaration.
initializer_specialized_field :: proc(
    index: ^Initializer_Index, nominal: ^ast.Expr, structure: ^ast.Struct_Type,
    field_type: ^ast.Expr, depth: int) -> ^ast.Expr {
    name, named := identifier_name(field_type)
    if !named || structure.poly_params == nil {
        return field_type
    }
    application := initializer_type_application(index, nominal, depth)
    if application == nil {
        return field_type
    }
    position := 0
    for parameter in structure.poly_params.list {
        for parameter_name in parameter.names {
            if initializer_parameter_name(parameter_name) == name {
                return initializer_type_argument(application, name, position)
            }
            position += 1
        }
    }
    return field_type
}

// A declared polymorphic name carries its identifier inside a Poly_Type node.
initializer_parameter_name :: proc(expression: ^ast.Expr) -> string {
    if poly, ok := expression.derived.(^ast.Poly_Type); ok {
        return poly.type.name
    }
    name, _ := identifier_name(expression)
    return name
}

// Find the application even when the literal uses an alias or a distinct wrapper.
initializer_type_application :: proc(
    index: ^Initializer_Index, nominal: ^ast.Expr, depth: int) -> ^ast.Call_Expr {
    if nominal == nil || depth <= 0 {
        return nil
    }
    expression := ast.unparen_expr(nominal)
    #partial switch item in expression.derived {
    case ^ast.Call_Expr:
        return item
    case ^ast.Distinct_Type:
        return initializer_type_application(index, item.type, depth - 1)
    case ^ast.Ident, ^ast.Selector_Expr:
        if binding, found := initializer_reference(index, expression);
           found && !binding.conditional {
            return initializer_type_application(index, binding.value, depth - 1)
        }
    }
    return nil
}

// Find a type argument by name or by its ordinary positional slot.
initializer_type_argument :: proc(
    application: ^ast.Call_Expr, name: string, slot: int) -> ^ast.Expr {
    for argument, i in application.args {
        if named, ok := argument.derived.(^ast.Field_Value); ok {
            if argument_name, _ := identifier_name(named.field); argument_name == name {
                return named.value
            }
        } else if i == slot {
            return argument
        }
    }
    return nil
}

// Locate the child's positional or keyed slot in an argument or element list.
initializer_slot :: proc(expressions: []^ast.Expr, node: ^ast.Node) -> (string, int) {
    for expression, i in expressions {
        if expression == node {
            if field, named := expression.derived.(^ast.Field_Value); named {
                name, _ := identifier_name(field.field)
                return name, i
            }
            return "", i
        }
    }
    return "", -1
}

// Recover the type designated by the enclosing declaration, expression or procedure.
initializer_expected_type :: proc(
    index: ^Initializer_Index, node: ^ast.Node, depth: int) -> Initializer_Type {
    if depth <= 0 {
        return {}
    }
    parent := index.nodes[node].parent
    if parent == nil {
        return {}
    }
    #partial switch item in parent.derived {
    case ^ast.Paren_Expr, ^ast.Ternary_If_Expr, ^ast.Ternary_When_Expr, ^ast.Auto_Cast:
        return initializer_expected_type(index, parent, depth - 1)
    case ^ast.Assign_Stmt:
        return initializer_assignment_type(index, item, node, depth - 1)
    case ^ast.Index_Expr:
        if node == item.index {
            return initializer_index_type(index, item, depth - 1)
        }
    case ^ast.Return_Stmt:
        return initializer_return_type(index, item, node)
    case ^ast.Field_Value:
        return initializer_container_type(index, parent, node == item.field, depth - 1)
    case ^ast.Comp_Lit, ^ast.Call_Expr:
        return initializer_container_type(index, node, false, depth - 1)
    }
    return {
        expression = initializer_declared_context(parent, node),
    }
}

// A binding, cast or field default can explicitly supply the literal's type.
initializer_declared_context :: proc(parent, node: ^ast.Node) -> ^ast.Expr {
    #partial switch item in parent.derived {
    case ^ast.Value_Decl:
        if _, slot := initializer_slot(item.values, node); slot >= 0 {
            return item.type
        }
    case ^ast.Type_Cast:
        return item.type if node == item.expr else nil
    case ^ast.Field:
        return item.type if node == item.default_value else nil
    }
    return nil
}

// A compound map subscript inherits the map's key type, not its element type.
initializer_index_type :: proc(
    index: ^Initializer_Index, subscript: ^ast.Index_Expr,
    depth: int) -> Initializer_Type {
    nominal := initializer_value_type(index, subscript.expr, depth)
    base := initializer_base_type(index, nominal, depth)
    if base != nil {
        if dictionary, ok := base.derived.(^ast.Map_Type); ok {
            return {
                expression = dictionary.key,
            }
        }
    }
    return {}
}

// Match both sides of an ordinary one-to-one assignment.
initializer_assignment_type :: proc(
    index: ^Initializer_Index, statement: ^ast.Assign_Stmt, node: ^ast.Node,
    depth: int) -> Initializer_Type {
    _, slot := initializer_slot(statement.rhs, node)
    if slot >= 0 && len(statement.rhs) == len(statement.lhs) {
        return {
            expression = initializer_value_type(index, statement.lhs[slot], depth),
        }
    }
    return {}
}

// Match a return value to its innermost procedure signature.
initializer_return_type :: proc(
    index: ^Initializer_Index, statement: ^ast.Return_Stmt,
    node: ^ast.Node) -> Initializer_Type {
    _, slot := initializer_slot(statement.results, node)
    if slot >= 0 {
        for ancestor := index.nodes[statement].parent; ancestor != nil;
            ancestor = index.nodes[ancestor].parent {
            if procedure, ok := ancestor.derived.(^ast.Proc_Lit); ok {
                return {
                    expression = initializer_field_type(procedure.type.results, "", slot),
                }
            }
        }
    }
    return {}
}

// Both positional and named arguments inherit their declared parameter types.
initializer_container_type :: proc(
    index: ^Initializer_Index, node: ^ast.Node,
    map_key: bool, depth: int) -> Initializer_Type {
    parent := index.nodes[node].parent
    if parent == nil || depth <= 0 {
        return {}
    }
    #partial switch item in parent.derived {
    case ^ast.Comp_Lit:
        name, slot := initializer_slot(item.elems, node)
        nominal := item.type
        if nominal == nil {
            nominal = initializer_expected_type(index, parent, depth - 1).expression
        }
        return initializer_element_type(index, nominal, {
            name = name,
            position = slot,
            map_key = map_key,
        }, depth)
    case ^ast.Call_Expr:
        name, slot := initializer_slot(item.args, node)
        return {
            expression = initializer_call_parameter(index, item, name, slot, depth),
        }
    }
    return {}
}

// Select an unambiguous parameter without guessing which overload Odin will choose.
initializer_call_parameter :: proc(
    index: ^Initializer_Index, call: ^ast.Call_Expr,
    name: string, slot, depth: int) -> ^ast.Expr {
    if slot < 0 || depth <= 0 {
        return nil
    }
    if signature := initializer_proc_type(index, call.expr, depth); signature != nil {
        return initializer_field_type(signature.params, name, slot)
    }
    base := initializer_base_type(index, call.expr, depth)
    if base == nil {
        return nil
    }
    group, ok := base.derived.(^ast.Proc_Group)
    if !ok {
        return base
    }
    return initializer_group_type(index, group, call, {
        slot = {
            name = name,
            position = slot,
        },
        parameter = true,
    }, depth - 1)
}

// Accept overloads only when all remaining candidates yield the same requested type.
initializer_group_type :: proc(
    index: ^Initializer_Index, group: ^ast.Proc_Group, call: ^ast.Call_Expr,
    query: Initializer_Group_Query, depth: int) -> ^ast.Expr {
    result: ^ast.Expr
    for member in group.args {
        signature := initializer_proc_type(index, member, depth)
        if signature == nil {
            return nil
        }
        if !initializer_overload_matches(index, signature, call, depth) {
            continue
        }
        fields := signature.params if query.parameter else signature.results
        parameter := initializer_field_type(fields, query.slot.name, query.slot.position)
        if parameter == nil {
            return nil
        }
        if result != nil && initializer_base_type(index, result, depth) !=
           initializer_base_type(index, parameter, depth) {
            return nil
        }
        result = parameter
    }
    return result
}

// Eliminate an overload when another supplied argument has an incompatible scalar type.
initializer_overload_matches :: proc(
    index: ^Initializer_Index, signature: ^ast.Proc_Type, call: ^ast.Call_Expr,
    depth: int) -> bool {
    for argument, slot in call.args {
        name, _ := initializer_slot(call.args, argument)
        value := argument
        if named, ok := value.derived.(^ast.Field_Value); ok {
            value = named.value
        }
        argument_kind := initializer_scalar_literal(ast.unparen_expr(value))
        if argument_kind == .Unknown {
            nominal := initializer_value_type(index, value, depth)
            base := initializer_base_type(index, nominal, depth)
            argument_kind = initializer_scalar(base)
        }
        parameter := initializer_field_type(signature.params, name, slot)
        base := initializer_base_type(index, parameter, depth)
        parameter_kind := initializer_scalar(base)
        if argument_kind != .Unknown && parameter_kind != .Unknown &&
           argument_kind != parameter_kind {
            return false
        }
    }
    return true
}

// Only literal spelling is evidence of a supplied argument's scalar category.
initializer_scalar_literal :: proc(expression: ^ast.Expr) -> Initializer_Scalar {
    if _, ok := expression.derived.(^ast.Basic_Lit); ok {
        return initializer_scalar(expression)
    }
    if name, ok := identifier_name(expression); ok &&
       (name == "true" || name == "false") {
        return .Boolean
    }
    return .Unknown
}

// Leave unsupported type contexts visible rather than making a style guess.
check_struct_initializer :: proc(
    index: ^Initializer_Index, compound: ^ast.Comp_Lit, findings: ^[dynamic]Finding) {
    expected: Initializer_Type = {
        expression = compound.type,
    }
    if compound.type == nil {
        expected = initializer_expected_type(index, compound, 48)
    }
    if expected.matrix_row {
        return
    }
    base := initializer_base_type(index, expected.expression, 48)
    if base == nil {
        append_initializer_finding(findings, {
            rule_id = STRUCT_INITIALIZER_RULE,
            line = compound.open.line,
            column = compound.open.column,
            message = "Could not determine the type of this positional initializer.",
            operation = "coverage",
            certainty = "unknown",
        })
    } else if _, is_struct := base.derived.(^ast.Struct_Type); is_struct {
        append_initializer_finding(findings, {
            rule_id = STRUCT_INITIALIZER_RULE,
            line = compound.open.line,
            column = compound.open.column,
            message = "Name every supplied field in a nonempty struct initializer.",
            certainty = "definite",
        })
    }
}

// Check positional candidates in source order using the completed index.
visit_struct_initializers :: proc(
    visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil {
        return visitor
    }
    if compound, ok := node.derived.(^ast.Comp_Lit); ok {
        for element in compound.elems {
            if _, named := element.derived.(^ast.Field_Value); !named {
                walk := (^Initializer_Check_Walk)(visitor.data)
                check_struct_initializer(walk.index, compound, walk.findings)
                break
            }
        }
    }
    return visitor
}

// Run lint only for requested source files, not imported dependencies.
check_file_initializers :: proc(
    index: ^Initializer_Index, file: ^ast.File, findings: ^[dynamic]Finding) {
    walk: Initializer_Check_Walk = {
        index = index,
        findings = findings,
    }
    visitor: ast.Visitor = {
        visit = visit_struct_initializers,
        data = rawptr(&walk),
    }
    ast.walk(&visitor, file)
}
