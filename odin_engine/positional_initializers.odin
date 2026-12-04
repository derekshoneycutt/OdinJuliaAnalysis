package main

import "core:odin/ast"

POSITIONAL_STRUCT_RULE :: "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS"

Positional_Counts :: struct {
    structs: int,
    non_structs: int,
    unresolved: int,
}

Positional_Binding :: struct {
    scope: ^ast.Node,
    value: ^ast.Expr,
}

Positional_Index :: struct {
    parents: map[^ast.Node]^ast.Node,
    bindings: map[string]Positional_Binding,
    parent: ^ast.Node,
}

// Build the lookup in the current file arena; no pointers escape to another file.
index_positional_file :: proc(file: ^ast.File) -> Positional_Index {
    index: Positional_Index
    visitor: ast.Visitor = {
        visit = visit_positional_index,
        data = rawptr(&index),
    }
    ast.walk(&visitor, file)
    return index
}

// Keep duplicate names unresolved rather than attempting Odin's shadowing semantics.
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

// Retain only simple immutable type candidates; other declarations still shadow names.
positional_index_declaration :: proc(
    index: ^Positional_Index, declaration: ^ast.Value_Decl) {
    binding: Positional_Binding
    if !declaration.is_mutable && len(declaration.names) == 1 &&
       len(declaration.values) == 1 && declaration.type == nil {
        binding.scope = positional_declaration_scope(index, declaration)
        binding.value = declaration.values[0]
    }
    for name in declaration.names {
        positional_bind_name(index, name, binding)
    }
}

// Record parents only for this file and conservative declaration evidence.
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
    case ^ast.Field:
        for name in item.names {
            positional_bind_name(index, name, {})
        }
    case ^ast.Range_Stmt:
        for name in item.vals {
            positional_bind_name(index, name, {})
        }
    }
    return visitor
}

// A unique declaration must also be visible from the referencing expression.
positional_named_type :: proc(
    index: ^Positional_Index, identifier: ^ast.Ident) -> ^ast.Expr {
    binding := index.bindings[identifier.name]
    if binding.scope == nil {
        return nil
    }
    for node := index.parents[identifier]; node != nil; node = index.parents[node] {
        if node == binding.scope {
            return binding.value
        }
    }
    return nil
}

// Bounded alias traversal avoids cycles without retaining dependency ASTs.
positional_type :: proc(
    index: ^Positional_Index, expression: ^ast.Expr, depth: int) -> ^ast.Expr {
    if expression == nil || depth <= 0 {
        return nil
    }
    #partial switch item in ast.unparen_expr(expression).derived {
    case ^ast.Ident:
        return positional_type(index, positional_named_type(index, item), depth - 1)
    case ^ast.Distinct_Type:
        return positional_type(index, item.type, depth - 1)
    case ^ast.Struct_Type, ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Map_Type,
         ^ast.Matrix_Type, ^ast.Bit_Set_Type, ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return expression
    }
    return nil
}

// Only direct typed bindings and nested array/slice literals supply inferred types.
positional_literal_type :: proc(
    index: ^Positional_Index, literal: ^ast.Comp_Lit, depth: int) -> ^ast.Expr {
    if depth <= 0 {
        return nil
    }
    if literal.type != nil {
        return positional_type(index, literal.type, depth)
    }
    node: ^ast.Node = literal
    parent := index.parents[node]
    for parent != nil {
        if _, wrapped := parent.derived.(^ast.Paren_Expr); !wrapped {
            break
        }
        node, parent = parent, index.parents[parent]
    }
    if parent == nil {
        return nil
    }
    #partial switch item in parent.derived {
    case ^ast.Value_Decl:
        for value in item.values {
            if value == node {
                return positional_type(index, item.type, depth - 1)
            }
        }
    case ^ast.Comp_Lit:
        base := positional_literal_type(index, item, depth - 1)
        return positional_array_type(index, base, depth - 1)
    }
    return nil
}

// Nested positional rows are non-struct aggregates, not matrix scalar elements.
positional_array_type :: proc(
    index: ^Positional_Index, base: ^ast.Expr, depth: int) -> ^ast.Expr {
    if base == nil {
        return nil
    }
    #partial switch item in ast.unparen_expr(base).derived {
    case ^ast.Array_Type:
        return positional_type(index, item.elem, depth)
    case ^ast.Dynamic_Array_Type:
        return positional_type(index, item.elem, depth)
    case ^ast.Fixed_Capacity_Dynamic_Array_Type:
        return positional_type(index, item.elem, depth)
    case ^ast.Matrix_Type:
        return base
    }
    return nil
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

// Unknown types contribute coverage counts but never style diagnostics.
collect_positional_initializer :: proc(
    data: ^Analysis_Visitor_Data, literal: ^ast.Comp_Lit) {
    if !positional_candidate(literal) {
        return
    }
    base := positional_literal_type(data.positional_index, literal, 32)
    if base == nil {
        data.positional_counts.unresolved += 1
        return
    }
    if _, structure := ast.unparen_expr(base).derived.(^ast.Struct_Type); !structure {
        data.positional_counts.non_structs += 1
        return
    }
    data.positional_counts.structs += 1
    append_initializer_finding(data.findings, {
        rule_id = POSITIONAL_STRUCT_RULE,
        line = literal.open.line,
        column = literal.open.column,
        message = "Name every supplied field in a nonempty struct initializer.",
        certainty = "definite",
    })
}
