package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import vmem "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:strings"

SCHEMA_VERSION :: "3.21.0"
ENGINE_VERSION :: "0.26.0"
CLOSING_PAREN_MESSAGE :: "Closing `)` must share the final argument or parameter line."

Finding :: struct {
    rule_id: string,
    line: int,
    column: int,
    message: string,
    subject: string,
    operation: string,
    procedure: string,
    target: string,
    allocator_source: string,
    certainty: string,
}

// Carry AST-classified separator identity and measured gaps to Julia policy.
Separator_Evidence :: struct {
    kind: string,
    separator_context: string,
    line: int,
    column: int,
    offset: int,
    before_eligible: bool,
    before_spaces: int,
    before_ascii_spaces: bool,
    after_eligible: bool,
    after_spaces: int,
    after_ascii_spaces: bool,
    internal_required: bool,
    internal_adjacent: bool,
}

Procedure_Metric :: struct {
    name: string,
    start_line: int,
    end_line: int,
    parameter_count: int,
    return_count: int,
    cyclomatic_complexity: int,
    documented: bool,
    documentation: string,
    start_offset: int,
    end_offset: int,
    flat_switch_candidate: bool,
    flat_switch_outside_lines: [dynamic]int,
}

// Preserve source spans and expression classification for initializer counting.
Initializer_Field_Evidence :: struct {
    start_offset: int,
    end_offset: int,
    simple: bool,
    aggregate_offset: int,
    code_lines: [dynamic]int,
}

// Share parser-backed layout admission between diagnostics and reduced counting.
Initializer_Evidence :: struct {
    start_offset: int,
    open_offset: int,
    end_offset: int,
    start_line: int,
    end_line: int,
    valid: bool,
    shell_lines: int,
    fields: [dynamic]Initializer_Field_Evidence,
}

Declaration_Symbol :: struct {
    name: string,
    kind: string,
    line: int,
    column: int,
    is_struct: bool,
    is_init: bool,
    is_rodata: bool,
}

// Optional semantic metadata attached to one emitted declaration symbol.
Declaration_Symbol_Options :: struct {
    is_struct: bool,
    is_init: bool,
    is_rodata: bool,
}

Import_Edge :: struct {
    target: string,
    binding: string,
    is_using: bool,
    line: int,
    column: int,
}

Reference_Record :: struct {
    name: string,
    scope: string,
    line: int,
    column: int,
}

Call_Edge :: struct {
    caller: string,
    callee: string,
    kind: string,
    line: int,
    column: int,
}

Procedure_Body :: struct {
    name: string,
    tokens: [dynamic]string,
    start_line: int,
    end_line: int,
}

Interop_Signature :: struct {
    symbol: string,
    direction: string,
    library: string,
    calling_convention: string,
    parameter_types: [dynamic]string,
    return_types: [dynamic]string,
    line: int,
    column: int,
}

Unresolved_Initializer :: struct {
    line: int,
    column: int,
}

File_Summary :: struct {
    path: string,
    parsed: bool,
    syntax_errors: int,
    syntax_warnings: int,
    struct_count: int,
    positional_initializers: Positional_Counts,
    unresolved_initializers: [dynamic]Unresolved_Initializer,
    findings: [dynamic]Finding,
    separators: [dynamic]Separator_Evidence,
    initializers: [dynamic]Initializer_Evidence,
    procedures: [dynamic]Procedure_Metric,
    symbols: [dynamic]Declaration_Symbol,
    imports: [dynamic]Import_Edge,
    references: [dynamic]Reference_Record,
    call_edges: [dynamic]Call_Edge,
    procedure_bodies: [dynamic]Procedure_Body,
    interop_signatures: [dynamic]Interop_Signature,
}

Engine_Response :: struct {
    schema_version: string,
    engine_version: string,
    files: []File_Summary,
    initializer_register: Initializer_Register_Evidence,
}

Parenthesis_Frame :: struct {
    last_interior_line: int,
}

Procedure_Scope :: struct {
    name: string,
    start_offset: int,
    end_offset: int,
}

Context_Allocator_Alias :: struct {
    name: string,
    procedure: string,
    expression: ^ast.Expr,
    restored: bool,
}

Analysis_Visitor_Data :: struct {
    path: string,
    source: string,
    findings: ^[dynamic]Finding,
    separators: ^[dynamic]Separator_Evidence,
    initializers: ^[dynamic]Initializer_Evidence,
    separator_seen: []bool,
    tokens: []tokenizer.Token,
    context_allocator_aliases: ^[dynamic]Context_Allocator_Alias,
    procedure_scopes: ^[dynamic]Procedure_Scope,
    procedures: ^[dynamic]Procedure_Metric,
    symbols: ^[dynamic]Declaration_Symbol,
    imports: ^[dynamic]Import_Edge,
    references: ^[dynamic]Reference_Record,
    call_edges: ^[dynamic]Call_Edge,
    procedure_bodies: ^[dynamic]Procedure_Body,
    interop_signatures: ^[dynamic]Interop_Signature,
    allocator: runtime.Allocator,
    positional_index: ^Positional_Index,
    positional_counts: ^Positional_Counts,
    unresolved_initializers: ^[dynamic]Unresolved_Initializer,
}

// Measure horizontal whitespace bytes between adjacent tokens.
Separator_Gap :: struct {
    horizontal_only: bool,
    spaces: int,
    ascii_spaces: bool,
}

// Store the measured spacing and eligibility for one separator side.
Separator_Side_Evidence :: struct {
    eligible: bool,
    spaces: int,
    ascii_spaces: bool,
}

// Describe the syntax policy and composite adjacency for one separator.
Separator_Options :: struct {
    kind: string,
    separator_context: string,
    internal_required: bool,
}

// Identify the punctuation tokens that form one logical separator.
Token_Pair :: struct {
    first: int,
    last: int,
    found: bool,
}

// Configure optional metadata for one allocation finding.
Allocation_Finding_Options :: struct {
    allocator: ^ast.Expr,
    certainty: string,
    target: string,
}

// Tokenize one source file once for separator evidence and existing body analysis.
tokenize_source :: proc(
    source, path: string,
    allocator: runtime.Allocator) -> [dynamic]tokenizer.Token {
    tokens := make([dynamic]tokenizer.Token, 0, allocator)
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, source, path)
    for {
        token := tokenizer.scan(&scanner)
        append(&tokens, token)
        if token.kind == .EOF {
            return tokens
        }
    }
}

// Find a token by source offset using the ordered per-file token stream.
token_index_at :: proc(
    tokens: []tokenizer.Token,
    offset: int) -> int {
    index := token_index_at_or_after(tokens, offset)
    if index < len(tokens) && tokens[index].pos.offset == offset {
        return index
    }
    return -1
}

// Find the first token at or after an AST boundary in the ordered token stream.
token_index_at_or_after :: proc(
    tokens: []tokenizer.Token,
    offset: int) -> int {
    low := 0
    high := len(tokens)
    for low < high {
        middle := low + (high - low) / 2
        if tokens[middle].pos.offset < offset {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return low
}

// Count ASCII spaces and identify horizontal-only source bytes in one token gap.
separator_gap :: proc(source: string, start, end: int) -> Separator_Gap {
    gap: Separator_Gap = {
        horizontal_only = true,
        ascii_spaces = true,
    }
    for index in max(start, 0)..<min(end, len(source)) {
        character := source[index]
        if character == ' ' {
            gap.spaces += 1
        } else {
            gap.ascii_spaces = false
            if character != '\t' && character != '\v' && character != '\f' {
                gap.horizontal_only = false
            }
        }
    }
    return gap
}

// Skip comments and newline tokens while matching split logical punctuation.
next_composite_token :: proc(
    tokens: []tokenizer.Token,
    start, end: int) -> int {
    for index in start..<min(end, len(tokens)) {
        token := tokens[index]
        if token.kind == .Comment ||
            (token.kind == .Semicolon && token.text == "\n") {
            continue
        }
        return index
    }
    return -1
}

// Find a parser-anchored two-token Odin declaration operator in one AST span.
find_composite_token :: proc(
    data: ^Analysis_Visitor_Data,
    start, end: int,
    trailing_kind: tokenizer.Token_Kind) -> Token_Pair {
    first := token_index_at_or_after(data.tokens, start)
    for index := first; index < len(data.tokens) &&
        data.tokens[index].pos.offset < end; index += 1 {
        if data.tokens[index].kind != .Colon {
            continue
        }
        second := next_composite_token(data.tokens, index + 1, len(data.tokens))
        if second < 0 || data.tokens[second].pos.offset >= end {
            continue
        }
        if data.tokens[second].kind == trailing_kind {
            return Token_Pair{
                first = index,
                last = second,
                found = true,
            }
        }
    }
    return {}
}

// Find one syntax-classified token within a bounded AST source span.
find_token_kind :: proc(
    data: ^Analysis_Visitor_Data,
    start, end: int,
    kind: tokenizer.Token_Kind) -> int {
    first := token_index_at_or_after(data.tokens, start)
    for index := first; index < len(data.tokens) &&
        data.tokens[index].pos.offset < end; index += 1 {
        if data.tokens[index].kind == kind {
            return index
        }
    }
    return -1
}

// Measure eligible source spacing on one side of a syntax-classified separator.
separator_side_evidence :: proc(
    data: ^Analysis_Visitor_Data,
    separator_index, neighbor_index: int,
    before: bool) -> Separator_Side_Evidence {
    if neighbor_index < 0 || neighbor_index >= len(data.tokens) {
        return {}
    }
    separator := data.tokens[separator_index]
    neighbor := data.tokens[neighbor_index]
    gap: Separator_Gap
    if before {
        gap = separator_gap(
            data.source, neighbor.pos.offset + len(neighbor.text),
            separator.pos.offset)
    } else {
        gap = separator_gap(
            data.source, separator.pos.offset + len(separator.text),
            neighbor.pos.offset)
    }
    eligible := neighbor.kind != .Comment && neighbor.kind != .EOF &&
        neighbor.pos.line == separator.pos.line && gap.horizontal_only
    return Separator_Side_Evidence{
        eligible = eligible,
        spaces = gap.spaces,
        ascii_spaces = gap.ascii_spaces,
    }
}

// Append one logical separator only when its AST establishes the syntax role.
append_separator_evidence :: proc(
    data: ^Analysis_Visitor_Data,
    pair: Token_Pair,
    options: Separator_Options) {
    first_index := pair.first
    last_index := pair.last
    if first_index < 0 || last_index < first_index || last_index >= len(data.tokens) {
        return
    }
    first := data.tokens[first_index]
    last := data.tokens[last_index]
    if data.separator_seen[first_index] {
        return
    }
    data.separator_seen[first_index] = true
    before := separator_side_evidence(data, first_index, first_index - 1, true)
    after := separator_side_evidence(data, last_index, last_index + 1, false)
    append(&data.separators^, Separator_Evidence{
        kind = options.kind,
        separator_context = options.separator_context,
        line = first.pos.line,
        column = first.pos.column,
        offset = first.pos.offset,
        before_eligible = before.eligible,
        before_spaces = before.spaces,
        before_ascii_spaces = before.ascii_spaces,
        after_eligible = after.eligible,
        after_spaces = after.spaces,
        after_ascii_spaces = after.ascii_spaces,
        internal_required = options.internal_required,
        internal_adjacent = !options.internal_required ||
            first.pos.offset + len(first.text) == last.pos.offset,
    })
}

// Find initializer-dependent array types without inspecting self-contained value literals.
visit_initializer_dependent_type :: proc(
    visitor: ^ast.Visitor,
    node: ^ast.Node) -> ^ast.Visitor {
    if node == nil {
        return visitor
    }
    #partial switch value in node.derived {
    case ^ast.Comp_Lit:
        return nil
    case ^ast.Array_Type:
        if value.len != nil {
            if count, ok := ast.unparen_expr(value.len).derived.(^ast.Unary_Expr);
               ok && count.op.kind == .Question && count.expr == nil {
                (^bool)(visitor.data)^ = true
                return nil
            }
        }
    }
    return visitor
}

// Prefer declaration-side types only for direct, independently typed mutable literals.
check_compound_literal_declaration :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    if !declaration.is_mutable || declaration.type != nil ||
        len(declaration.names) != 1 || len(declaration.values) != 1 {
        return
    }
    compound, ok := ast.unparen_expr(declaration.values[0]).derived.(^ast.Comp_Lit)
    if !ok || compound.type == nil {
        return
    }
    dependent := false
    visitor: ast.Visitor = {
        visit = visit_initializer_dependent_type,
        data = &dependent,
    }
    ast.walk(&visitor, compound.type)
    if dependent {
        return
    }
    position := declaration.names[0].pos
    append(data.findings, Finding{
        rule_id = "ODIN-COMPOUND-LITERAL-DECLARATION",
        line = position.line,
        column = position.column,
        message = "Put the compound literal's type on the declaration: " +
            "use `name: Type = {...}` instead of `name := Type{...}`.",
        certainty = "definite",
    })
}

// Collect parser-backed spacing facts for one declared value binding.
collect_value_declaration_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    if len(declaration.names) == 0 {
        return
    }
    if declaration.type != nil {
        collect_typed_value_spacing(data, declaration)
        return
    }
    if len(declaration.values) > 0 {
        collect_inferred_value_spacing(data, declaration)
    }
}

// Collect the separators in a typed Odin value declaration.
collect_typed_value_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    last_name := declaration.names[len(declaration.names) - 1]
    colon := find_token_kind(
        data, last_name.end.offset, declaration.type.pos.offset, .Colon)
    append_separator_evidence(
        data,
        Token_Pair{
            first = colon,
            last = colon,
            found = true,
        },
        Separator_Options{
            kind = "colon",
            separator_context = "typed declaration",
            internal_required = false,
        })
    if len(declaration.values) == 0 {
        return
    }
    collect_typed_initializer_spacing(data, declaration)
}

// Collect the separator between a declared type and its initializer.
collect_typed_initializer_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    value := declaration.values[0]
    if declaration.is_mutable {
        equal := find_token_kind(
            data, declaration.type.end.offset, value.pos.offset, .Eq)
        append_separator_evidence(
            data,
            Token_Pair{
                first = equal,
                last = equal,
                found = true,
            },
            Separator_Options{
                kind = "equals",
                separator_context = "typed initializer",
                internal_required = false,
            })
    } else {
        value_colon := find_token_kind(
            data, declaration.type.end.offset, value.pos.offset, .Colon)
        append_separator_evidence(
            data,
            Token_Pair{
                first = value_colon,
                last = value_colon,
                found = true,
            },
            Separator_Options{
                kind = "constant",
                separator_context = "typed constant value",
                internal_required = false,
            })
    }
}

// Collect the composite separator in an inferred value declaration.
collect_inferred_value_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    last_name := declaration.names[len(declaration.names) - 1]
    value := declaration.values[0]
    separator_kind: tokenizer.Token_Kind = .Colon
    options: Separator_Options = {
        kind = "constant",
        separator_context = "constant declaration",
        internal_required = true,
    }
    if declaration.is_mutable {
        separator_kind = .Eq
        options = Separator_Options{
            kind = "inferred",
            separator_context = "inferred declaration",
            internal_required = true,
        }
    }
    pair := find_composite_token(
        data, last_name.end.offset, value.pos.offset, separator_kind)
    append_separator_evidence(data, pair, options)
}

// Collect declaration-colon and parameter-default separators for one field.
collect_field_spacing :: proc(data: ^Analysis_Visitor_Data, field: ^ast.Field) {
    if len(field.names) > 0 && field.type != nil {
        last_name := field.names[len(field.names) - 1]
        colon := find_token_kind(
            data, last_name.end.offset, field.type.pos.offset, .Colon)
        append_separator_evidence(
            data,
            Token_Pair{
                first = colon,
                last = colon,
                found = true,
            },
            Separator_Options{
                kind = "colon",
                separator_context = "field declaration",
                internal_required = false,
            })
    }
    collect_field_default_spacing(data, field)
}

// Collect the separator before a declared field's default value.
collect_field_default_spacing :: proc(data: ^Analysis_Visitor_Data, field: ^ast.Field) {
    if field.default_value == nil || len(field.names) == 0 {
        return
    }
    start := field.names[len(field.names) - 1].end.offset
    if field.type == nil {
        pair := find_composite_token(
            data, start, field.default_value.pos.offset, .Eq)
        append_separator_evidence(
            data, pair,
            Separator_Options{
                kind = "inferred",
                separator_context = "inferred field default",
                internal_required = true,
            })
        return
    }
    start = field.type.end.offset
    equal := find_token_kind(
        data, start, field.default_value.pos.offset, .Eq)
    append_separator_evidence(
        data,
        Token_Pair{
            first = equal,
            last = equal,
            found = true,
        },
        Separator_Options{
            kind = "equals",
            separator_context = "field default",
            internal_required = false,
        })
}

// Collect one parser-recorded equals separator for a named argument or literal field.
collect_field_value_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    field_value: ^ast.Expr,
    separator_context: string) {
    value, is_field_value := field_value.derived.(^ast.Field_Value)
    if !is_field_value {
        return
    }
    separator := token_index_at(data.tokens, value.sep.offset)
    if separator >= 0 && data.tokens[separator].kind == .Eq {
        append_separator_evidence(
            data,
            Token_Pair{
                first = separator,
                last = separator,
                found = true,
            },
            Separator_Options{
                kind = "equals",
                separator_context = separator_context,
                internal_required = false,
            })
    }
}

// Collect named call argument separators without scanning unrelated punctuation.
collect_call_argument_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr) {
    for argument in call.args {
        collect_field_value_spacing(data, argument, "named argument")
    }
}

// Collect named compound-literal initializer separators.
collect_compound_literal_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    compound: ^ast.Comp_Lit) {
    for element in compound.elems {
        collect_field_value_spacing(data, element, "compound-literal field")
    }
}

// Measure leading ASCII spaces independently of a token's horizontal column.
initializer_indentation :: proc(source: string, offset: int) -> int {
    start := offset
    for start > 0 && source[start - 1] != '\n' {
        start -= 1
    }
    indentation := 0
    for start < len(source) && source[start] == ' ' {
        indentation += 1
        start += 1
    }
    if start < len(source) && source[start] == '\t' {
        return -1
    }
    return indentation
}

// Recognize value references and literals without treating computation as data.
simple_initializer_value :: proc(expression: ^ast.Expr) -> bool {
    unwrapped := ast.unparen_expr(expression)
    #partial switch value in unwrapped.derived {
    case ^ast.Basic_Lit, ^ast.Ident, ^ast.Implicit_Selector_Expr:
        return true
    case ^ast.Selector_Expr:
        return simple_initializer_value(value.expr)
    case ^ast.Unary_Expr:
        if value.op.kind != .Add && value.op.kind != .Sub {
            return false
        }
        literal, numeric := ast.unparen_expr(value.expr).derived.(^ast.Basic_Lit)
        return numeric && literal.tok.kind in
            bit_set[tokenizer.Token_Kind]{.Integer, .Float, .Imag}
    }
    return false
}

// Ignore comments and tokenizer-inserted newline separators in code evidence.
initializer_code_token :: proc(token: tokenizer.Token) -> bool {
    return token.kind != .Comment && token.kind != .EOF &&
        !(token.kind == .Semicolon && token.text == "\n")
}

// Record physical lines touched by RHS tokens, including multiline strings.
initializer_rhs_lines :: proc(
    data: ^Analysis_Visitor_Data,
    expression: ^ast.Expr) -> [dynamic]int {
    lines := make([dynamic]int, 0, data.allocator)
    start := token_index_at_or_after(data.tokens, expression.pos.offset)
    for index := start; index < len(data.tokens) &&
        data.tokens[index].pos.offset < expression.end.offset; index += 1 {
        token := data.tokens[index]
        if !initializer_code_token(token) {
            continue
        }
        line := token.pos.line
        if len(lines) == 0 || lines[len(lines) - 1] != line {
            append(&lines, line)
        }
        for character in token.text {
            if character == '\n' {
                line += 1
                append(&lines, line)
            }
        }
    }
    return lines
}

// Separate substantive surrounding expressions from wrappers and separators.
initializer_substantive_token :: proc(token: tokenizer.Token) -> bool {
    if !initializer_code_token(token) {
        return false
    }
    return token.kind not_in bit_set[tokenizer.Token_Kind]{
        .Open_Paren, .Close_Paren, .Open_Bracket, .Close_Bracket,
        .Open_Brace, .Close_Brace, .Comma, .Semicolon,
    }
}

// Detect substantive code on one physical side of an initializer brace.
initializer_surrounding_code :: proc(
    data: ^Analysis_Visitor_Data,
    offset, line: int,
    before: bool) -> bool {
    index := token_index_at_or_after(data.tokens, offset)
    if before {
        index -= 1
    }
    for index >= 0 && index < len(data.tokens) {
        token := data.tokens[index]
        if token.pos.line != line {
            break
        }
        if initializer_substantive_token(token) {
            return true
        }
        index += -1 if before else 1
    }
    return false
}

// Require each named field's comma and indentation without inspecting comment text.
initializer_field_layout :: proc(
    data: ^Analysis_Visitor_Data,
    field: ^ast.Field_Value,
    indentation: int,
    previous_line: int) -> bool {
    if field.pos.line <= previous_line ||
        initializer_indentation(data.source, field.pos.offset) != indentation + 4 {
        return false
    }
    next := token_index_at_or_after(data.tokens, field.value.end.offset)
    next = next_composite_token(data.tokens, next, len(data.tokens))
    if next < 0 || data.tokens[next].kind != .Comma {
        return false
    }
    return true
}

// Verify braces introduce and finish initializer code on separate physical lines.
initializer_brace_layout :: proc(
    data: ^Analysis_Visitor_Data,
    compound: ^ast.Comp_Lit,
    indentation: int) -> bool {
    if indentation < 0 || compound.open.line == compound.close.line ||
        initializer_indentation(data.source, compound.close.offset) != indentation {
        return false
    }
    first := token_index_at_or_after(data.tokens, compound.open.offset + 1)
    first = next_composite_token(data.tokens, first, len(data.tokens))
    if first < 0 || data.tokens[first].pos.line <= compound.open.line {
        return false
    }
    close := token_index_at(data.tokens, compound.close.offset)
    for index := close - 1; index >= 0; index -= 1 {
        token := data.tokens[index]
        if initializer_code_token(token) {
            return token.pos.line < compound.close.line
        }
    }
    return false
}

// Copy neutral RHS evidence while retaining direct nested initializer identity.
initializer_field_evidence :: proc(
    data: ^Analysis_Visitor_Data,
    value: ^ast.Expr) -> Initializer_Field_Evidence {
    evidence: Initializer_Field_Evidence = {
        start_offset = value.pos.offset,
        end_offset = value.end.offset,
        simple = simple_initializer_value(value),
        aggregate_offset = -1,
        code_lines = initializer_rhs_lines(data, value),
    }
    if nested, ok := ast.unparen_expr(value).derived.(^ast.Comp_Lit); ok {
        evidence.aggregate_offset = nested.pos.offset
    }
    return evidence
}

// Collect aggregate values while keeping named-field layout admission independent.
collect_initializer_evidence :: proc(
    data: ^Analysis_Visitor_Data,
    compound: ^ast.Comp_Lit) {
    if len(compound.elems) == 0 {
        return
    }
    indentation := initializer_indentation(data.source, compound.open.offset)
    evidence: Initializer_Evidence = {
        start_offset = compound.pos.offset,
        open_offset = compound.open.offset,
        end_offset = compound.close.offset + 1,
        start_line = compound.open.line,
        end_line = compound.close.line,
        valid = initializer_brace_layout(data, compound, indentation),
        shell_lines = 1,
        fields = make([dynamic]Initializer_Field_Evidence, 0, data.allocator),
    }
    previous_line := compound.open.line
    named := true
    for element in compound.elems {
        value := element
        if field, ok := element.derived.(^ast.Field_Value); ok {
            evidence.valid = initializer_field_layout(
                data, field, indentation, previous_line) && evidence.valid
            value = field.value
        } else {
            named = false
        }
        previous_line = value.end.line
        append(&evidence.fields, initializer_field_evidence(data, value))
    }
    evidence.valid = !named || evidence.valid
    finish_initializer_evidence(data, compound, &evidence, named)
}

// Publish one neutral initializer record and at most one located layout finding.
finish_initializer_evidence :: proc(
    data: ^Analysis_Visitor_Data,
    compound: ^ast.Comp_Lit,
    evidence: ^Initializer_Evidence,
    named: bool) {
    if initializer_surrounding_code(
        data, compound.open.offset, compound.open.line, true) &&
        initializer_surrounding_code(
            data, compound.close.offset + 1, compound.close.line, false) {
        evidence.shell_lines = 2
    }
    append(data.initializers, evidence^)
    if named && !evidence.valid {
        append_initializer_finding(data.findings, {
            rule_id = "ODIN-NAMED-INITIALIZER-LAYOUT",
            line = compound.open.line,
            column = compound.open.column,
            message = "Named initializers require multiline braces, one field per line " +
                "indented four spaces, trailing commas, and an aligned closing brace.",
            certainty = "definite",
        })
    }
}

// Both initializer rules share the file arena's existing finding buffer.
append_initializer_finding :: proc(findings: ^[dynamic]Finding, finding: Finding) {
    append(findings, finding)
}

// Collect plain assignment equals separators from parser-retained operators.
collect_assignment_spacing :: proc(
    data: ^Analysis_Visitor_Data,
    assignment: ^ast.Assign_Stmt) {
    if assignment.op.kind != .Eq {
        return
    }
    index := token_index_at(data.tokens, assignment.op.pos.offset)
    append_separator_evidence(
        data,
        Token_Pair{
            first = index,
            last = index,
            found = true,
        },
        Separator_Options{
            kind = "equals",
            separator_context = "assignment",
            internal_required = false,
        })
}

// Initialize Odin's global tokenizer table before parallel test workers run.
@(init)
initialize_tokenizer :: proc "contextless" () {
    context = runtime.default_context()
    warmup_tokenizer: tokenizer.Tokenizer
    tokenizer.init(&warmup_tokenizer, "", "")
}

// Record one identifier declaration for policy evaluation by the Julia adapter.
append_symbol :: proc(
    data: ^Analysis_Visitor_Data,
    expression: ^ast.Expr,
    kind: string,
    options := Declaration_Symbol_Options{}) {
    name, named := identifier_name(expression)
    if !named || name == "_" {
        return
    }
    append(data.symbols, Declaration_Symbol {
        name = name,
        kind = kind,
        line = expression.pos.line,
        column = expression.pos.column,
        is_struct = options.is_struct,
        is_init = options.is_init,
        is_rodata = options.is_rodata,
    })
}

// Record every named field in a parameter or struct field list.
append_field_symbols :: proc(
    data: ^Analysis_Visitor_Data,
    fields: ^ast.Field_List,
    kind: string) {
    if fields == nil {
        return
    }
    for field in fields.list {
        for name in field.names {
            append_symbol(data, name, kind)
        }
    }
}

// Record one enum type and all of its named values.
append_enum_symbols :: proc(
    data: ^Analysis_Visitor_Data,
    name: ^ast.Expr,
    enum_type: ^ast.Enum_Type,
    options := Declaration_Symbol_Options{}) {
    append_symbol(data, name, "type", options)
    for enum_field in enum_type.fields {
        normalized_field := ast.unparen_expr(enum_field)
        if field_value, ok := normalized_field.derived.(^ast.Field_Value); ok {
            append_symbol(data, field_value.field, "enum_value")
        } else {
            append_symbol(data, enum_field, "enum_value")
        }
    }
}

// Record symbols declared by one value declaration.
append_value_declaration_symbols :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    is_rodata := has_attribute(declaration, "rodata")
    options: Declaration_Symbol_Options = {
        is_rodata = is_rodata,
    }
    for name, index in declaration.names {
        if index >= len(declaration.values) {
            kind := "constant" if !declaration.is_mutable else "variable"
            append_symbol(data, name, kind, options)
            continue
        }
        append_declared_value_symbol(
            data, declaration, name, declaration.values[index], options)
    }
}

// Record symbols for a value and any parser-backed nested members.
append_declared_value_symbol :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl,
    name, expression: ^ast.Expr,
    options: Declaration_Symbol_Options) {
    value := unwrap_helper_type(ast.unparen_expr(expression))
    #partial switch typed_value in value.derived {
    case ^ast.Proc_Lit:
        if typed_value.body == nil {
            return
        }
        append_symbol(data, name, "procedure", {
            is_rodata = options.is_rodata,
            is_init = has_attribute(declaration, "init"),
        })
        append_field_symbols(data, typed_value.type.params, "parameter")
    case ^ast.Proc_Group:
        append_symbol(data, name, "procedure", options)
    case ^ast.Struct_Type:
        append_symbol(data, name, "type", {
            is_struct = true,
            is_rodata = options.is_rodata,
        })
        append_field_symbols(data, typed_value.fields, "field")
    case ^ast.Enum_Type:
        append_enum_symbols(data, name, typed_value, options)
    case ^ast.Union_Type, ^ast.Distinct_Type, ^ast.Bit_Set_Type:
        append_symbol(data, name, "type", options)
    case:
        append_symbol(data, name,
            value_declaration_kind(declaration, value), options)
    }
}

// Unwrap `#type T` annotations down to the type expression they mark.
unwrap_helper_type :: proc(expression: ^ast.Expr) -> ^ast.Expr {
    current := expression
    for {
        helper, ok := current.derived.(^ast.Helper_Type)
        if !ok || helper.type == nil {
            return current
        }
        current = ast.unparen_expr(helper.type)
    }
}

// Classify a value declaration after structural type forms have been handled.
value_declaration_kind :: proc(
    declaration: ^ast.Value_Decl,
    value: ^ast.Expr) -> string {
    if declaration.is_mutable {
        return "variable"
    }
    if is_type_expression(value) || is_clear_type_forward(value) {
        return "type"
    }
    return "constant"
}

// Return whether an expression is a syntactic Odin type form rather than a value.
is_type_expression :: proc(expression: ^ast.Expr) -> bool {
    #partial switch _ in expression.derived {
    case ^ast.Proc_Type, ^ast.Pointer_Type, ^ast.Multi_Pointer_Type,
        ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Map_Type,
        ^ast.Matrix_Type, ^ast.Bit_Field_Type, ^ast.Typeid_Type,
        ^ast.Poly_Type:
        return true
    }
    return false
}

// Recognize mixed-case type forwards, including acronym suffixes, without treating all-caps constants as types.
is_clear_type_forward :: proc(expression: ^ast.Expr) -> bool {
    name, named := identifier_name(expression)
    if !named || len(name) < 2 || name[0] < 'A' || name[0] > 'Z' {
        return false
    }
    segment_start := false
    has_lowercase := false
    for character in name[1:] {
        if character == '_' {
            if segment_start {
                return false
            }
            segment_start = true
        } else if segment_start {
            if character < 'A' || character > 'Z' {
                return false
            }
            segment_start = false
        } else if character >= 'a' && character <= 'z' {
            has_lowercase = true
        } else if (character < '0' || character > '9') &&
            (character < 'A' || character > 'Z') {
            return false
        }
    }
    return !segment_start && has_lowercase
}

// Return whether a declaration has one identifier attribute.
has_attribute :: proc(declaration: ^ast.Value_Decl, expected: string) -> bool {
    for attribute in declaration.attributes {
        for element in attribute.elems {
            name, named := identifier_name(element)
            if named && name == expected {
                return true
            }
        }
    }
    return false
}

// Return one string-valued declaration attribute or an empty string.
attribute_string :: proc(
    declaration: ^ast.Value_Decl,
    expected: string,
    source: string) -> string {
    for attribute in declaration.attributes {
        for element in attribute.elems {
            field_value, valued := ast.unparen_expr(element).derived.(^ast.Field_Value)
            if !valued {
                continue
            }
            name, named := identifier_name(field_value.field)
            if named && name == expected {
                return strings.trim(expression_source(source, field_value.value), "\"")
            }
        }
    }
    return ""
}

// Append one type for every ABI slot represented by a field list.
append_abi_types :: proc(
    result: ^[dynamic]string,
    fields: ^ast.Field_List,
    source: string) {
    if fields == nil {
        return
    }
    for field in fields.list {
        type_name := expression_source(source, field.type)
        count := max(len(field.names), 1)
        for _ in 0 ..< count {
            append(result, type_name)
        }
    }
}

// Return the normalized source-level calling convention of a procedure.
procedure_calling_convention :: proc(procedure: ^ast.Proc_Lit) -> string {
    #partial switch convention in procedure.type.calling_convention {
    case string:
        return strings.trim(convention, "\"")
    case ast.Proc_Calling_Convention_Extra:
        return "c"
    }
    return "odin"
}

// Record foreign imports and exported procedures as normalized ABI signatures.
append_interop_signature :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    for value, index in declaration.values {
        procedure, is_procedure := ast.unparen_expr(value).derived.(^ast.Proc_Lit)
        if !is_procedure || index >= len(declaration.names) {
            continue
        }
        direction := "import" if procedure.body == nil else
            "export" if has_attribute(declaration, "export") else ""
        if direction == "" {
            continue
        }
        name, named := identifier_name(declaration.names[index])
        if !named {
            continue
        }
        symbol := attribute_string(declaration, "link_name", data.source)
        if symbol == "" {
            symbol = name
        }
        parameters := make([dynamic]string, 0, data.allocator)
        returns := make([dynamic]string, 0, data.allocator)
        append_abi_types(&parameters, procedure.type.params, data.source)
        append_abi_types(&returns, procedure.type.results, data.source)
        append(data.interop_signatures, Interop_Signature {
            symbol = symbol,
            direction = direction,
            calling_convention = procedure_calling_convention(procedure),
            parameter_types = parameters,
            return_types = returns,
            line = declaration.names[index].pos.line,
            column = declaration.names[index].pos.column,
        })
    }
}

// Report mutable package-scope values while excluding procedure-local declarations.
check_nonconst_global :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    if !declaration.is_mutable ||
        containing_procedure(data, declaration.pos.offset) != "" ||
        has_attribute(declaration, "rodata") {
        return
    }
    for name_expression in declaration.names {
        name, named := identifier_name(name_expression)
        if !named || name == "_" {
            continue
        }
        append(data.findings, Finding {
            rule_id = "ODIN-NONCONST-GLOBAL",
            line = name_expression.pos.line,
            column = name_expression.pos.column,
            message = fmt.aprintf(
                "Odin package global `%s` is mutable; use a constant or local.",
                name),
            subject = name,
            operation = "global",
            certainty = "definite",
        })
    }
}

// Return the number of declared inputs represented by an Odin parameter list.
parameter_count :: proc(parameters: ^ast.Field_List) -> int {
    if parameters == nil {
        return 0
    }
    count := 0
    for field in parameters.list {
        count += max(len(field.names), 1)
    }
    return count
}

// Return the number of declared results represented by an Odin result list.
return_count :: proc(results: ^ast.Field_List) -> int {
    if results == nil {
        return 0
    }
    count := 0
    for field in results.list {
        count += max(len(field.names), 1)
    }
    return count
}

// Increment complexity for the narrowest procedure containing a decision node.
record_decision :: proc(data: ^Analysis_Visitor_Data, node: ^ast.Node) {
    metric_index := -1
    metric_width := max(int)
    for metric, index in data.procedures {
        if node.pos.offset < metric.start_offset || node.end.offset > metric.end_offset {
            continue
        }
        width := metric.end_offset - metric.start_offset
        if width < metric_width {
            metric_index = index
            metric_width = width
        }
    }
    if metric_index >= 0 {
        data.procedures[metric_index].cyclomatic_complexity += 1
    }
}

// Return source text normalized for use as an allocation-policy target.
allocation_target :: proc(expression: ^ast.Expr, source: string) -> string {
    if expression == nil {
        return ""
    }
    target := expression_source(source, expression)
    if len(target) > 0 && target[0] == '&' {
        return strings.trim_space(target[1:])
    }
    return target
}

// Return the narrowest named procedure scope containing a source offset.
containing_procedure :: proc(data: ^Analysis_Visitor_Data, offset: int) -> string {
    result := ""
    result_width := max(int)
    for scope in data.procedure_scopes {
        if offset < scope.start_offset || offset > scope.end_offset {
            continue
        }
        width := scope.end_offset - scope.start_offset
        if width < result_width {
            result = scope.name
            result_width = width
        }
    }
    return result
}

// Return the exact source text covered by an AST expression.
expression_source :: proc(source: string, expression: ^ast.Expr) -> string {
    start := clamp(expression.pos.offset, 0, len(source))
    end := clamp(expression.end.offset, start, len(source))
    return strings.trim_space(source[start:end])
}

// Return the exact source text covered by an AST statement.
statement_source :: proc(source: string, statement: ^ast.Stmt) -> string {
    start := clamp(statement.pos.offset, 0, len(source))
    end := clamp(statement.end.offset, start, len(source))
    return strings.trim_space(source[start:end])
}

// Return the terminal identifier represented by an identifier or selector.
identifier_name :: proc(expression: ^ast.Expr) -> (string, bool) {
    normalized_expression := ast.unparen_expr(expression)
    if identifier, ok := normalized_expression.derived.(^ast.Ident); ok {
        return identifier.name, true
    }
    if implicit, ok := normalized_expression.derived.(^ast.Implicit); ok {
        return implicit.tok.text, true
    }
    if selector, ok := normalized_expression.derived.(^ast.Selector_Expr); ok {
        return selector.field.name, true
    }
    return "", false
}

// Find a named argument in a call expression.
named_argument :: proc(call: ^ast.Call_Expr, name: string) -> ^ast.Expr {
    for argument in call.args {
        field_value, ok := argument.derived.(^ast.Field_Value)
        if !ok {
            continue
        }
        field_name, named := identifier_name(field_value.field)
        if named && field_name == name {
            return field_value.value
        }
    }
    return nil
}

// Return whether an expression is the ambient heap allocator.
is_context_allocator :: proc(expression: ^ast.Expr) -> bool {
    selector, ok := ast.unparen_expr(expression).derived.(^ast.Selector_Expr)
    if !ok || selector.field.name != "allocator" {
        return false
    }
    owner, named := identifier_name(selector.expr)
    return named && owner == "context"
}

// Record one policy finding tied to a parser-exact allocator expression.
append_context_allocator_finding :: proc(
    data: ^Analysis_Visitor_Data,
    expression: ^ast.Expr,
    operation, target, message: string) {
    append(data.findings, Finding {
        rule_id = "ODIN-ALLOCATION-CONTEXT",
        line = expression.pos.line,
        column = expression.pos.column,
        message = message,
        subject = operation,
        operation = operation,
        procedure = containing_procedure(data, expression.pos.offset),
        target = target,
        allocator_source = expression_source(data.source, expression),
        certainty = "definite",
    })
}

// Reject allocator parameters whose defaults hide their selected lifetime.
check_context_allocator_defaults :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    for value in declaration.values {
        procedure, ok := value.derived.(^ast.Proc_Lit)
        if !ok || procedure.type == nil || procedure.type.params == nil {
            continue
        }
        for field in procedure.type.params.list {
            if field.default_value == nil {
                continue
            }
            for name in field.names {
                parameter, named := identifier_name(name)
                if named && is_context_allocator(field.default_value) {
                    append_context_allocator_finding(
                        data, field.default_value, "allocator-default", parameter,
                        "Allocator parameters must not default to context.allocator; " +
                            "require the caller to select the owner explicitly.")
                }
            }
        }
    }
}

// Track ambient allocator aliases until context restoration can be verified.
check_context_allocator_aliases :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    for value, index in declaration.values {
        if !is_context_allocator(value) || index >= len(declaration.names) {
            continue
        }
        target, named := identifier_name(declaration.names[index])
        if !named {
            continue
        }
        append(&data.context_allocator_aliases^, Context_Allocator_Alias {
            name = target,
            procedure = containing_procedure(data, value.pos.offset),
            expression = value,
        })
    }
}

// Permit a saved ambient allocator only when it is used solely to restore context.
finish_context_allocator_aliases :: proc(data: ^Analysis_Visitor_Data) {
    for &alias in data.context_allocator_aliases^ {
        reference_count := 0
        for reference in data.references^ {
            if reference.name == alias.name && reference.scope == alias.procedure {
                reference_count += 1
            }
        }
        if alias.restored && reference_count >= 1 && reference_count <= 2 {
            continue
        }
        append_context_allocator_finding(
            data, alias.expression, "allocator-alias", alias.name,
            "Do not retain context.allocator in an alias; use the actual owner allocator.")
    }
}

// Reject context allocator values passed through allocator-bearing calls.
check_context_allocator_arguments :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr) {
    callee, named := identifier_name(call.expr)
    if named && (callee == "make" || callee == "new") {
        return
    }
    for argument in call.args {
        value := argument
        if field_value, ok := argument.derived.(^ast.Field_Value); ok {
            value = field_value.value
        }
        if !is_context_allocator(value) {
            continue
        }
        append_context_allocator_finding(
            data, value, "allocator-pass", expression_source(data.source, call.expr),
            "Do not relay context.allocator through an allocator parameter; pass the " +
                "actual owner allocator or keep root allocation at its owner boundary.")
    }
}

// Reject context fallback and storage in allocator-named assignments.
check_context_allocator_assignments :: proc(
    data: ^Analysis_Visitor_Data,
    statement: ^ast.Assign_Stmt) {
    pair_count := min(len(statement.lhs), len(statement.rhs))
    for index in 0..<pair_count {
        lhs := statement.lhs[index]
        value := statement.rhs[index]
        if is_context_allocator(lhs) {
            mark_context_allocator_restored(data, value)
        } else if is_context_allocator(value) {
            check_context_allocator_assignment(data, lhs, value)
        }
    }
}

// Mark an alias restored only within the procedure that saved it.
mark_context_allocator_restored :: proc(
    data: ^Analysis_Visitor_Data, value: ^ast.Expr) {
    restored_name, restored := identifier_name(value)
    if !restored {
        return
    }
    procedure := containing_procedure(data, value.pos.offset)
    for &alias in data.context_allocator_aliases^ {
        if alias.name == restored_name && alias.procedure == procedure {
            alias.restored = true
        }
    }
}

// Classify a context allocator assigned to a non-context destination.
check_context_allocator_assignment :: proc(
    data: ^Analysis_Visitor_Data, lhs, value: ^ast.Expr) {
    target := expression_source(data.source, lhs)
    operation := "allocator-alias"
    if _, is_selector := ast.unparen_expr(lhs).derived.(^ast.Selector_Expr);
        is_selector {
        operation = "allocator-store"
    } else if name, named := identifier_name(lhs);
        named && has_allocator_name(name) {
        operation = "allocator-fallback"
        target = name
    }
    message := "Do not retain or relay context.allocator; select the actual owner allocator."
    if operation == "allocator-store" {
        message = "Do not store context.allocator in a field; store the actual owner allocator."
    } else if operation == "allocator-fallback" {
        message = "Do not replace missing or invalid owner allocator state with context.allocator."
    }
    append_context_allocator_finding(data, value, operation, target, message)
}

// Reject storing context.allocator in an allocator-named struct field.
check_context_allocator_compound :: proc(
    data: ^Analysis_Visitor_Data,
    compound: ^ast.Comp_Lit) {
    for element in compound.elems {
        field_value, ok := element.derived.(^ast.Field_Value)
        if !ok {
            continue
        }
        target, named := identifier_name(field_value.field)
        if !named || !is_context_allocator(field_value.value) {
            continue
        }
        append_context_allocator_finding(
            data, field_value.value, "allocator-store", target,
            "Do not store context.allocator in a field; store a real owner or domain.")
    }
}

// Match allocator spellings without allocating a normalized copy.
has_allocator_name :: proc(name: string) -> bool {
    return strings.contains(name, "allocator") ||
        strings.contains(name, "Allocator") ||
        strings.contains(name, "ALLOCATOR")
}

// Classify an explicit allocator expression into its allocation policy rule.
known_allocator_category :: proc(expression: ^ast.Expr) -> string {
    if identifier, ok := ast.unparen_expr(expression).derived.(^ast.Ident); ok {
        if strings.contains(identifier.name, "allocator") {
            return "ODIN-ALLOCATION-CUSTOM"
        }
    }
    if selector, ok := ast.unparen_expr(expression).derived.(^ast.Selector_Expr); ok {
        owner, owner_ok := identifier_name(selector.expr)
        if owner_ok && owner == "context" && selector.field.name == "allocator" {
            return "ODIN-ALLOCATION-CONTEXT"
        }
        if owner_ok && owner == "context" && selector.field.name == "temp_allocator" {
            return "ODIN-ALLOCATION-TEMPORARY"
        }
    }
    if call, ok := ast.unparen_expr(expression).derived.(^ast.Call_Expr); ok {
        if selector, selector_ok :=
            ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr);
            selector_ok {
            owner, owner_ok := identifier_name(selector.expr)
            if owner_ok && owner == "heap" && selector.field.name == "allocator" {
                return "ODIN-ALLOCATION-HEAP"
            }
        }
    }
    return "ODIN-ALLOCATION-UNKNOWN"
}

// Find an allocator passed positionally to a make or new call.
positional_allocator :: proc(call: ^ast.Call_Expr, operation: string) -> ^ast.Expr {
    if operation == "new" {
        if len(call.args) >= 2 {
            return call.args[1]
        }
        return nil
    }
    if operation != "make" {
        return nil
    }
    for index := len(call.args) - 1; index >= 1; index -= 1 {
        candidate := call.args[index]
        if known_allocator_category(candidate) != "ODIN-ALLOCATION-UNKNOWN" {
            return candidate
        }
        candidate_name, named := identifier_name(candidate)
        if named && strings.contains(candidate_name, "allocator") {
            return candidate
        }
    }
    return nil
}

// Record an allocation finding for the current call expression.
append_allocation_finding :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr,
    operation: string,
    rule_id: string,
    options: Allocation_Finding_Options = {}) {
    allocator_source := ""
    if options.allocator != nil {
        allocator_source = expression_source(data.source, options.allocator)
    }
    certainty := options.certainty if options.certainty != "" else "definite"
    append(data.findings, Finding {
        rule_id = rule_id,
        line = call.pos.line,
        column = call.pos.column,
        message = fmt.aprintf("%s may allocate memory.", operation),
        subject = operation,
        operation = operation,
        procedure = containing_procedure(data, call.pos.offset),
        target = options.target,
        allocator_source = allocator_source,
        certainty = certainty,
    })
}

// Report a recognized allocator initialization call.
check_allocator_initialization :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr) -> bool {
    selector, ok := ast.unparen_expr(call.expr).derived.(^ast.Selector_Expr)
    if !ok {
        return false
    }
    owner, named := identifier_name(selector.expr)
    operation := selector.field.name
    if !named || owner != "vmem" ||
        (operation != "arena_init_static" && operation != "arena_init_growing") {
        return false
    }
    append_allocation_finding(
        data,
        call,
        operation,
        "ODIN-ALLOCATION-ARENA",
        {
            target = allocation_target(
                call.args[0] if len(call.args) > 0 else nil,
                data.source),
        })
    return true
}

// Construct parser-backed metrics for one named procedure declaration.
procedure_metric :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl,
    value: ^ast.Expr,
    procedure: ^ast.Proc_Lit,
    name: string) -> Procedure_Metric {
    candidate, outside_lines := flat_switch_evidence(data, procedure)
    return Procedure_Metric {
        name = name,
        start_line = value.pos.line,
        end_line = value.end.line,
        parameter_count = parameter_count(procedure.type.params),
        return_count = return_count(procedure.type.results),
        cyclomatic_complexity = 1,
        documented = declaration.docs != nil,
        documentation = comment_group_source(data.source, declaration.docs),
        start_offset = value.pos.offset,
        end_offset = value.end.offset,
        flat_switch_candidate = candidate,
        flat_switch_outside_lines = outside_lines,
    }
}

// Construct a tokenized body record when a procedure has an implementation.
procedure_body :: proc(
    data: ^Analysis_Visitor_Data,
    procedure: ^ast.Proc_Lit,
    name: string) -> (Procedure_Body, bool) {
    if procedure.body == nil {
        return {}, false
    }
    return Procedure_Body {
        name = name,
        tokens = canonical_body_tokens(
            statement_source(data.source, procedure.body),
            data.allocator),
        start_line = procedure.body.pos.line,
        end_line = procedure.body.end.line,
    }, true
}

// Register source ranges for named procedure declarations.
register_procedure_scopes :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    for value, index in declaration.values {
        #partial switch procedure in value.derived {
        case ^ast.Proc_Lit:
            if procedure.body == nil || index >= len(declaration.names) {
                continue
            }
            name, named := identifier_name(declaration.names[index])
            if !named {
                continue
            }
            append(data.procedure_scopes, Procedure_Scope {
                name = name,
                start_offset = value.pos.offset,
                end_offset = value.end.offset,
            })
            append(data.procedures,
                procedure_metric(data, declaration, value, procedure, name))
            if body, has_body := procedure_body(data, procedure, name); has_body {
                append(data.procedure_bodies, body)
            }
        }
    }
}

// Return exact source text for one parser-attached comment group.
comment_group_source :: proc(source: string, group: ^ast.Comment_Group) -> string {
    if group == nil {
        return ""
    }
    start := clamp(group.pos.offset, 0, len(source))
    end := clamp(group.end.offset, start, len(source))
    return strings.trim_space(source[start:end])
}

// Return parser-tokenized procedure body text without comments or formatting.
canonical_body_tokens :: proc(
    source: string,
    allocator: runtime.Allocator) -> [dynamic]string {
    tokens := make([dynamic]string, 0, allocator)
    body_tokenizer: tokenizer.Tokenizer
    tokenizer.init(&body_tokenizer, source, "")
    for {
        token := tokenizer.scan(&body_tokenizer)
        #partial switch token.kind {
        case .Comment:
            continue
        case .EOF:
            return tokens
        case:
            append(&tokens, token.text)
        }
    }
}

// Report each named procedure declaration that lacks attached documentation.
check_procedure_documentation :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Value_Decl) {
    if declaration.docs != nil {
        return
    }
    for value, index in declaration.values {
        if procedure, is_procedure := value.derived.(^ast.Proc_Lit);
            is_procedure && procedure.body == nil {
            continue
        }
        #partial switch _ in value.derived {
        case ^ast.Proc_Lit, ^ast.Proc_Group:
            if index >= len(declaration.names) {
                continue
            }
            name, named := identifier_name(declaration.names[index])
            if !named {
                continue
            }
            append(data.findings, Finding {
                rule_id = "ODIN-DOC-MISSING",
                line = declaration.names[index].pos.line,
                column = declaration.names[index].pos.column,
                message = fmt.aprintf(
                    "Named Odin procedure `%s` requires a doc comment.",
                    name),
                subject = name,
                operation = "documentation",
                certainty = "definite",
            })
        }
    }
}

// Record a named import declaration for naming policy evaluation.
append_import_symbol :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Import_Decl) {
    if len(declaration.name.text) == 0 {
        return
    }
    append(data.symbols, Declaration_Symbol {
        name = declaration.name.text,
        kind = "import",
        line = declaration.name.pos.line,
        column = declaration.name.pos.column,
    })
}

// Record one parser-backed Odin package import.
append_import_edge :: proc(
    data: ^Analysis_Visitor_Data,
    declaration: ^ast.Import_Decl) {
    append(data.imports, Import_Edge {
        target = strings.trim(declaration.relpath.text, "\""),
        binding = declaration.name.text,
        is_using = declaration.is_using,
        line = declaration.relpath.pos.line,
        column = declaration.relpath.pos.column,
    })
}

// Record one parser-visible Odin identifier reference.
append_reference :: proc(data: ^Analysis_Visitor_Data, identifier: ^ast.Ident) {
    if identifier.name == "_" {
        return
    }
    append(data.references, Reference_Record {
        name = identifier.name,
        scope = containing_procedure(data, identifier.pos.offset),
        line = identifier.pos.line,
        column = identifier.pos.column,
    })
}

// Record one explicit Odin call with its narrowest lexical procedure scope.
append_call_edge :: proc(data: ^Analysis_Visitor_Data, call: ^ast.Call_Expr) {
    callee := expression_source(data.source, call.expr)
    if callee == "" {
        return
    }
    callee_expression := ast.unparen_expr(call.expr)
    // `(^T)(value)` conversions and `#directive(...)` forms are not call graph edges.
    if is_type_expression(callee_expression) {
        return
    }
    if _, directive := callee_expression.derived.(^ast.Basic_Directive); directive {
        return
    }
    _, direct := callee_expression.derived.(^ast.Ident)
    _, qualified := callee_expression.derived.(^ast.Selector_Expr)
    kind := "direct" if direct else "qualified" if qualified else "dynamic"
    append(data.call_edges, Call_Edge {
        caller = containing_procedure(data, call.pos.offset),
        callee = callee,
        kind = kind,
        line = call.pos.line,
        column = call.pos.column,
    })
}

// Classify one allocation-producing call and append its finding.
check_allocation_call :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr) {
    if check_allocator_initialization(data, call) {
        return
    }
    operation, named := identifier_name(call.expr)
    if !named {
        return
    }
    _, unqualified := ast.unparen_expr(call.expr).derived.(^ast.Ident)
    if !unqualified {
        return
    }
    if operation == "append" || operation == "reserve" || operation == "resize" {
        append_dynamic_growth_finding(data, call, operation)
        return
    }
    if operation != "make" && operation != "new" {
        return
    }

    append_constructing_allocation_finding(data, call, operation)
}

// Record a dynamic-container growth operation as a potential allocation.
append_dynamic_growth_finding :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr,
    operation: string) {
    append_allocation_finding(
        data,
        call,
        operation,
        "ODIN-ALLOCATION-DYNAMIC-GROWTH",
        {
            certainty = "potential",
            target = allocation_target(
                call.args[0] if len(call.args) > 0 else nil,
                data.source),
        })
}

// Record a make or new call using its explicit or implicit allocator.
append_constructing_allocation_finding :: proc(
    data: ^Analysis_Visitor_Data,
    call: ^ast.Call_Expr,
    operation: string) {
    allocator := named_argument(call, "allocator")
    if allocator == nil {
        allocator = positional_allocator(call, operation)
    }
    if allocator == nil {
        append_allocation_finding(
            data,
            call,
            operation,
            "ODIN-ALLOCATION-IMPLICIT",
            {
                target = allocation_target(
                    call.args[0] if len(call.args) > 0 else nil,
                    data.source),
            })
        return
    }
    append_allocation_finding(
        data,
        call,
        operation,
        known_allocator_category(allocator),
        {
            allocator = allocator,
            target = allocation_target(
                call.args[0] if len(call.args) > 0 else nil,
                data.source),
        })
}

// Locate the final do token before a parser-confirmed single-statement body.
control_do_position :: proc(
    data: ^Analysis_Visitor_Data,
    start: tokenizer.Pos,
    body_start: tokenizer.Pos) -> tokenizer.Pos {
    scanner: tokenizer.Tokenizer
    tokenizer.init(&scanner, data.source[start.offset:body_start.offset], data.path)
    position := start
    found := false
    for {
        token := tokenizer.scan(&scanner)
        if token.kind == .EOF {
            break
        }
        if token.kind == .Do {
            position = token.pos
            position.offset += start.offset
            if position.line == 1 {
                position.column += start.column - 1
            }
            position.line += start.line - 1
            found = true
        }
    }
    assert(found, "A parser-confirmed do body must have a preceding do token")
    return position
}

// Check one actual branch or loop body, excluding else-if links.
check_control_body :: proc(
    data: ^Analysis_Visitor_Data,
    statement: ^ast.Stmt,
    start: tokenizer.Pos) {
    if statement == nil {
        return
    }
    body, is_block := statement.derived.(^ast.Block_Stmt)
    if !is_block {
        return
    }
    rule := "ODIN-SINGLE-LINE-CONTROL-BODY"
    message := "Control body braces must occupy separate lines."
    position := body.open
    if body.uses_do {
        rule = "ODIN-DO-CONTROL-BODY"
        message = "Use a multiline braced control body instead of `do`."
        position = control_do_position(data, start, body.open)
    } else if body.open.line != body.close.line {
        return
    }
    append(data.findings, Finding {
        rule_id = rule,
        line = position.line,
        column = position.column,
        message = message,
    })
}

// Find inline case code through explicit blocks, without descending into statements.
first_inline_case_statement :: proc(statements: []^ast.Stmt, line: int) -> ^ast.Stmt {
    for statement in statements {
        if statement == nil {
            continue
        }
        #partial switch body in statement.derived {
        case ^ast.Empty_Stmt:
            continue
        case ^ast.Block_Stmt:
            if !body.uses_do {
                if nested := first_inline_case_statement(body.stmts, line);
                   nested != nil {
                    return nested
                }
                continue
            }
        }
        if statement.pos.line == line {
            return statement
        }
    }
    return nil
}

// Report only the first actual statement sharing the case terminator's line.
check_case_body_placement :: proc(
    data: ^Analysis_Visitor_Data, clause: ^ast.Case_Clause) {
    statement := first_inline_case_statement(clause.body, clause.terminator.pos.line)
    if statement == nil {
        return
    }
    append(data.findings, Finding {
        rule_id = "ODIN-CASE-BODY-PLACEMENT",
        line = statement.pos.line,
        column = statement.pos.column,
        message = "Case body code must start on a line after the case colon.",
    })
}

// Check conditional branches, loops, and switch cases without double visits.
check_control_bodies :: proc(data: ^Analysis_Visitor_Data, node: ^ast.Node) {
    #partial switch statement in node.derived {
    case ^ast.If_Stmt:
        check_control_body(data, statement.body, statement.if_pos)
        check_control_body(data, statement.else_stmt, statement.else_pos)
    case ^ast.For_Stmt:
        check_control_body(data, statement.body, statement.for_pos)
    case ^ast.Range_Stmt:
        check_control_body(data, statement.body, statement.for_pos)
    case ^ast.Case_Clause:
        check_case_body_placement(data, statement)
    }
}

// Identify procedure literals whose ancestry enters another procedure's body.
is_embedded_procedure :: proc(
    data: ^Analysis_Visitor_Data, node: ^ast.Node) -> bool {
    child := node
    parent := data.positional_index.parents[child]
    for parent != nil {
        if enclosing, ok := parent.derived.(^ast.Proc_Lit); ok {
            if cast(^ast.Node)enclosing.body == child {
                return true
            }
        }
        child = parent
        parent = data.positional_index.parents[parent]
    }
    return false
}

// Report procedure literals implemented inside another procedure body.
check_embedded_procedure :: proc(
    data: ^Analysis_Visitor_Data, node: ^ast.Node,
    procedure: ^ast.Proc_Lit) {
    if procedure.body == nil || !is_embedded_procedure(data, node) {
        return
    }
    append(data.findings, Finding {
        rule_id = "ODIN-EMBEDDED-PROCEDURE",
        line = node.pos.line,
        column = node.pos.column,
        message = "Move this procedure to package scope and pass needed state explicitly.",
    })
}

// Collect the evidence associated with one value declaration.
visit_value_declaration :: proc(
    data: ^Analysis_Visitor_Data, declaration: ^ast.Value_Decl) {
    register_procedure_scopes(data, declaration)
    collect_value_declaration_spacing(data, declaration)
    check_compound_literal_declaration(data, declaration)
    if !is_test_source(data.path) {
        check_context_allocator_defaults(data, declaration)
        check_context_allocator_aliases(data, declaration)
    }
    check_procedure_documentation(data, declaration)
    check_nonconst_global(data, declaration)
    append_value_declaration_symbols(data, declaration)
    append_interop_signature(data, declaration)
}

// Collect decision, assignment, and compound literal evidence.
visit_allocation_expressions :: proc(data: ^Analysis_Visitor_Data, node: ^ast.Node) {
    #partial switch _ in node.derived {
    case ^ast.If_Stmt, ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Case_Clause:
        record_decision(data, node)
    case ^ast.Assign_Stmt:
        if assignment, ok := node.derived.(^ast.Assign_Stmt); ok {
            collect_assignment_spacing(data, assignment)
            if !is_test_source(data.path) {
                check_context_allocator_assignments(data, assignment)
            }
        }
    case ^ast.Comp_Lit:
        if compound, ok := node.derived.(^ast.Comp_Lit); ok {
            collect_compound_literal_spacing(data, compound)
            collect_initializer_evidence(data, compound)
            collect_positional_initializer(data, compound)
            if !is_test_source(data.path) {
                check_context_allocator_compound(data, compound)
            }
        }
    }
}

// Inspect declarations, decisions, and calls during an analysis AST walk.
visit_allocations :: proc(visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
    if node == nil {
        return visitor
    }
    data := (^Analysis_Visitor_Data)(visitor.data)
    check_control_bodies(data, node)
    if declaration, is_declaration := node.derived.(^ast.Value_Decl); is_declaration {
        visit_value_declaration(data, declaration)
        return visitor
    }
    if import_declaration, is_import := node.derived.(^ast.Import_Decl); is_import {
        append_import_symbol(data, import_declaration)
        append_import_edge(data, import_declaration)
        return visitor
    }
    if field, is_field := node.derived.(^ast.Field); is_field {
        collect_field_spacing(data, field)
    }
    if procedure, is_procedure := node.derived.(^ast.Proc_Lit); is_procedure {
        check_embedded_procedure(data, node, procedure)
    }
    if identifier, is_identifier := node.derived.(^ast.Ident); is_identifier {
        append_reference(data, identifier)
        return visitor
    }
    visit_allocation_expressions(data, node)
    if call, is_call := node.derived.(^ast.Call_Expr); is_call {
        collect_call_argument_spacing(data, call)
        append_call_edge(data, call)
        check_allocation_call(data, call)
        if !is_test_source(data.path) {
            check_context_allocator_arguments(data, call)
        }
    }
    return visitor
}

// Finalize context allocator evidence only for production Odin sources.
finish_analysis_context_allocators :: proc(data: ^Analysis_Visitor_Data) {
    if !is_test_source(data.path) {
        finish_context_allocator_aliases(data)
    }
}

// Walk a parsed file to collect documentation and allocation findings.
check_allocations :: proc(
    file: ^ast.File, summary: ^File_Summary,
    allocator: runtime.Allocator,
    positional_index: ^Positional_Index) {
    procedure_scopes := make([dynamic]Procedure_Scope, 0, allocator)
    context_allocator_aliases := make(
        [dynamic]Context_Allocator_Alias, 0, allocator)
    data: Analysis_Visitor_Data = {
        path = file.fullpath,
        source = file.src,
        findings = &summary.findings,
        context_allocator_aliases = &context_allocator_aliases,
        separators = &summary.separators,
        initializers = &summary.initializers,
        tokens = tokenize_source(file.src, file.fullpath, allocator)[:],
        procedure_scopes = &procedure_scopes,
        procedures = &summary.procedures,
        symbols = &summary.symbols,
        imports = &summary.imports,
        references = &summary.references,
        call_edges = &summary.call_edges,
        procedure_bodies = &summary.procedure_bodies,
        interop_signatures = &summary.interop_signatures,
        allocator = allocator,
        positional_index = positional_index,
        positional_counts = &summary.positional_initializers,
        unresolved_initializers = &summary.unresolved_initializers,
    }
    data.separator_seen = make([]bool, len(data.tokens), allocator)
    visitor: ast.Visitor = {
        visit = visit_allocations,
        data = rawptr(&data),
    }
    ast.walk(&visitor, file)
    finish_analysis_context_allocators(&data)
}

// Exclude test sources from production context-allocator policy findings.
is_test_source :: proc(path: string) -> bool {
    return strings.ends_with(path, "_test.odin") ||
        strings.contains(path, "/src/test_helpers/")
}

// Record the latest token line within the active parenthesis frame.
update_parenthesis_frame :: proc(
    frames: ^[dynamic]Parenthesis_Frame,
    line: int) {
    if len(frames) > 0 {
        frames[len(frames) - 1].last_interior_line = line
    }
}

// Validate and close the active parenthesis frame.
close_parenthesis_frame :: proc(
    frames: ^[dynamic]Parenthesis_Frame,
    findings: ^[dynamic]Finding,
    line: int,
    column: int) {
    if len(frames) == 0 {
        return
    }
    frame := pop(frames)
    if frame.last_interior_line > 0 && frame.last_interior_line != line {
        append(findings, Finding {
            rule_id = "ODIN-CLOSING-PAREN-PLACEMENT",
            line = line,
            column = column,
            message = CLOSING_PAREN_MESSAGE,
        })
    }
    update_parenthesis_frame(frames, line)
}

// Report closing parentheses placed apart from the final interior token.
check_closing_parentheses :: proc(
    source: string,
    path: string,
    findings: ^[dynamic]Finding,
    allocator: runtime.Allocator) {
    odin_tokenizer: tokenizer.Tokenizer
    tokenizer.init(&odin_tokenizer, source, path)
    frames := make([dynamic]Parenthesis_Frame, 0, allocator)

    for {
        token := tokenizer.scan(&odin_tokenizer)
        #partial switch token.kind {
        case .Open_Paren:
            update_parenthesis_frame(&frames, token.pos.line)
            append(&frames, Parenthesis_Frame{})
        case .Close_Paren:
            close_parenthesis_frame(
                &frames, findings, token.pos.line, token.pos.column)
        case .Comment:
        case .EOF:
            return
        case:
            update_parenthesis_frame(&frames, token.pos.line)
        }
    }
}

// Walk a successfully parsed file and count its declared structs.
analyze_parsed_file :: proc(
    file: ^ast.File, summary: ^File_Summary, allocator: runtime.Allocator,
    register: ^Initializer_Register) {
    positional_index := index_positional_file(file, register, allocator)
    check_allocations(file, summary, allocator, &positional_index)
    for symbol in summary.symbols {
        if symbol.is_struct {
            summary.struct_count += 1
        }
    }
}

// Parse and analyze one Odin source file.
analyze_file :: proc(
    path: string, allocator: runtime.Allocator,
    register: ^Initializer_Register = nil) -> File_Summary {
    summary: File_Summary = {
        path = path,
        findings = make([dynamic]Finding, 0, allocator),
        separators = make([dynamic]Separator_Evidence, 0, allocator),
        initializers = make([dynamic]Initializer_Evidence, 0, allocator),
        unresolved_initializers = make(
            [dynamic]Unresolved_Initializer, 0, allocator),
        procedures = make([dynamic]Procedure_Metric, 0, allocator),
        symbols = make([dynamic]Declaration_Symbol, 0, allocator),
        imports = make([dynamic]Import_Edge, 0, allocator),
        references = make([dynamic]Reference_Record, 0, allocator),
        interop_signatures = make([dynamic]Interop_Signature, 0, allocator),
    }
    source, read_error := os.read_entire_file(path, allocator)
    if read_error != nil {
        summary.syntax_errors = 1
        return summary
    }
    check_closing_parentheses(string(source), path, &summary.findings, allocator)

    no_position: tokenizer.Pos = {}
    file := ast.new(ast.File, no_position, no_position)
    file.fullpath = path
    file.src = string(source)

    odin_parser := parser.default_parser()
    summary.parsed = parser.parse_file(&odin_parser, file)
    summary.syntax_errors = file.syntax_error_count
    summary.syntax_warnings = file.syntax_warning_count
    if summary.parsed && summary.syntax_errors == 0 {
        analyze_parsed_file(file, &summary, allocator, register)
    }
    return summary
}

// Register one declaration file or terminate with the prepass failure.
prepare_initializer_register_file :: proc(
    register: ^Initializer_Register, path: string,
    scratch: ^vmem.Arena, allocator: runtime.Allocator) {
    if !initializer_register_prepass_file(register, path, allocator) {
        if register.exhausted {
            fmt.eprintf(
                "Odin initializer declaration register exhausted its %d-byte limit while processing %s.\n",
                register.limit, path)
        } else {
            fmt.eprintf(
                "Odin initializer declaration prepass failed for %s.\n", path)
        }
        os.exit(2)
    }
    vmem.arena_free_all(scratch)
}

// Build the run-owned declaration register before emitting any response.
prepare_initializer_register :: proc(
    register: ^Initializer_Register, declarations, files: []string,
    scratch: ^vmem.Arena, allocator: runtime.Allocator) {
    for path in declarations {
        prepare_initializer_register_file(
            register, path, scratch, allocator)
    }
    for path in files {
        prepare_initializer_register_file(
            register, path, scratch, allocator)
    }
    initializer_register_link_imports(register)
}

// Emit summaries before resetting their file-lifetime storage.
emit_analysis_files :: proc(
    files: []string, scratch: ^vmem.Arena, allocator: runtime.Allocator,
    register: ^Initializer_Register) {
    write_analysis_json(
        "{\"schema_version\":\"" + SCHEMA_VERSION +
        "\",\"engine_version\":\"" + ENGINE_VERSION + "\",\"files\":[")
    for path, index in files {
        if index > 0 {
            write_analysis_json(",")
        }
        emit_file_summary(path, allocator, register)
        vmem.arena_free_all(scratch)
    }
    write_analysis_json("],\"initializer_register\":")
    evidence, marshal_error := json.marshal(initializer_register_evidence(register))
    if marshal_error != nil {
        fmt.eprintln("Odin analysis engine could not serialize register evidence.")
        os.exit(2)
    }
    write_analysis_json(string(evidence))
    write_analysis_json("}\n")
}

// Analyze command-line paths and emit the schema-versioned JSON response.
main :: proc() {
    if len(os.args) < 2 {
        fmt.eprintln("Usage: odin_engine <file.odin> [file.odin ...]")
        os.exit(2)
    }

    analysis_arena: vmem.Arena
    if arena_error := vmem.arena_init_static(&analysis_arena); arena_error != nil {
        fmt.eprintln("Odin analysis engine could not initialize its memory arena.")
        os.exit(2)
    }
    defer vmem.arena_destroy(&analysis_arena)
    analysis_allocator := vmem.arena_allocator(&analysis_arena)
    context.allocator = analysis_allocator
    register_arena: vmem.Arena
    register_limit := uint(INITIALIZER_REGISTER_LIMIT)
    if arena_error := vmem.arena_init_static(
        &register_arena, register_limit,
        min(register_limit, vmem.DEFAULT_ARENA_STATIC_COMMIT_SIZE));
        arena_error != nil {
        fmt.eprintln("Odin initializer declaration register could not initialize.")
        os.exit(2)
    }
    defer vmem.arena_destroy(&register_arena)
    register_allocator := vmem.arena_allocator(&register_arena)
    register: Initializer_Register
    initializer_register_init(
        &register, &register_arena, register_allocator, register_limit)
    declarations := analysis_declaration_files()
    prepare_initializer_register(
        &register, declarations, os.args[1:], &analysis_arena, analysis_allocator)
    emit_analysis_format(os.args[1:], &analysis_arena, analysis_allocator, &register)
}

// Resolve optional stock declaration paths without extending the command coordinator.
analysis_declaration_files :: proc() -> []string {
    declaration_paths := os.get_env(
        "ODIN_ENGINE_DECLARATIONS", context.temp_allocator)
    if declaration_paths != "" {
        return strings.split(declaration_paths, "\n", context.temp_allocator)
    }
    return nil
}

// Select the private wire format while preserving direct JSON callers.
emit_analysis_format :: proc(
    files: []string, scratch: ^vmem.Arena, allocator: runtime.Allocator,
    register: ^Initializer_Register) {
    format := os.get_env("ODIN_ENGINE_FORMAT", context.temp_allocator)
    if format == "binary" {
        emit_binary_files(files, scratch, allocator, register)
    } else if format == "" || format == "json" {
        emit_analysis_files(files, scratch, allocator, register)
    } else {
        fmt.eprintf("Unknown Odin analysis format: %s\n", format)
        os.exit(2)
    }
}

// Serialize every source-backed string before releasing the file's arena.
emit_file_summary :: proc(
    path: string, allocator: runtime.Allocator,
    register: ^Initializer_Register) {
    summary := analyze_file(path, allocator, register)
    encoded, marshal_error := json.marshal(summary)
    if marshal_error != nil {
        fmt.eprintln("Odin analysis engine could not serialize its response.")
        os.exit(2)
    }
    write_analysis_json(string(encoded))
}

// A failed output write must fail the native process, not return truncated success.
write_analysis_json :: proc(text: string) {
    write_analysis_bytes(transmute([]u8)text)
}

// Write bounded bytes without copying or silently accepting a short write.
write_analysis_bytes :: proc(bytes: []u8) {
    remaining := bytes
    for len(remaining) > 0 {
        written, error := os.write(os.stdout, remaining)
        if error != nil || written == 0 {
            fmt.eprintln("Odin analysis engine could not write its response.")
            os.exit(2)
        }
        remaining = remaining[written:]
    }
}
