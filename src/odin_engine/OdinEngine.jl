module OdinEngine

using JSON

using ..OdinJuliaAnalysis: Diagnostic
using ..OdinJuliaAnalysis: CallEdge
using ..OdinJuliaAnalysis: CloneCandidate
using ..OdinJuliaAnalysis: CloneOccurrence
using ..OdinJuliaAnalysis: DeclarationRecord
using ..OdinJuliaAnalysis: DependencyEdge
using ..OdinJuliaAnalysis: EffectiveSettings
using ..OdinJuliaAnalysis: Fail
using ..OdinJuliaAnalysis: FunctionAnalysis
using ..OdinJuliaAnalysis: Ignore
using ..OdinJuliaAnalysis: HorizontalSpacing
using ..OdinJuliaAnalysis: SeparatorSpacing
using ..OdinJuliaAnalysis: OdinSpacingSettings
using ..OdinJuliaAnalysis: ImportBinding
using ..OdinJuliaAnalysis: InteropSignature
using ..OdinJuliaAnalysis: OdinPositionalCounts
using ..OdinJuliaAnalysis: OdinInitializerRegisterEvidence
using ..OdinJuliaAnalysis: OdinUnresolvedInitializer
using ..OdinJuliaAnalysis: ReferenceRecord
using ..OdinJuliaAnalysis: configured_diagnostic
using ..OdinJuliaAnalysis: configured_initializer_diagnostic
using ..OdinJuliaAnalysis: diagnostic_with_response
using ..OdinJuliaAnalysis: executable_source_lines
using ..OdinJuliaAnalysis: is_odin_allocation_test_path
using ..OdinJuliaAnalysis: source_comment_lines
using ..OdinJuliaAnalysis: load_settings
using ..OdinJuliaAnalysis: valid_identifier_name

export check_syntax
export analyze
export analyze_metrics

const ANALYSIS_ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const ENGINE_SOURCE = joinpath(ANALYSIS_ROOT, "odin_engine")
const ENGINE_BUILD = joinpath(
    ANALYSIS_ROOT, ".build", Sys.iswindows() ? "odin-engine.exe" : "odin-engine")
const SCHEMA_VERSION = "3.21.0"
const POSITIONAL_STRUCT_RULE = "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS"

const OdinFinding = @NamedTuple begin
    rule_id::String
    line::Int
    column::Int
    message::String
    subject::String
    operation::String
    procedure::String
    target::String
    allocator_source::String
    certainty::String
end

const OdinInitializerRegister = @NamedTuple begin
    limit::Int
    high_water::Int
    declaration_count::Int
    parameter_count::Int
    field_count::Int
end

const OdinSeparatorEvidence = @NamedTuple begin
    kind::String
    separator_context::String
    line::Int
    column::Int
    offset::Int
    before_eligible::Bool
    before_spaces::Int
    before_ascii_spaces::Bool
    after_eligible::Bool
    after_spaces::Int
    after_ascii_spaces::Bool
    internal_required::Bool
    internal_adjacent::Bool
end

const OdinProcedureMetric = @NamedTuple begin
    name::String
    start_line::Int
    end_line::Int
    parameter_count::Int
    return_count::Int
    cyclomatic_complexity::Int
    documented::Bool
    documentation::String
    start_offset::Int
    end_offset::Int
    flat_switch_candidate::Bool
    flat_switch_outside_lines::Vector{Int}
end

const OdinInitializerField = @NamedTuple begin
    start_offset::Int
    end_offset::Int
    simple::Bool
    aggregate_offset::Int
    code_lines::Vector{Int}
end

const OdinInitializer = @NamedTuple begin
    start_offset::Int
    open_offset::Int
    end_offset::Int
    start_line::Int
    end_line::Int
    valid::Bool
    shell_lines::Int
    fields::Vector{OdinInitializerField}
end

const OdinDeclarationSymbol = @NamedTuple begin
    name::String
    kind::String
    line::Int
    column::Int
    is_struct::Bool
    is_init::Bool
    is_rodata::Bool
end

const OdinImport = @NamedTuple begin
    target::String
    binding::String
    is_using::Bool
    line::Int
    column::Int
end

const OdinReference = @NamedTuple begin
    name::String
    scope::String
    line::Int
    column::Int
end

const OdinCallEdge = @NamedTuple begin
    caller::String
    callee::String
    kind::String
    line::Int
    column::Int
end

const OdinProcedureBody = @NamedTuple begin
    name::String
    tokens::Vector{String}
    start_line::Int
    end_line::Int
end

const OdinInteropSignature = @NamedTuple begin
    symbol::String
    direction::String
    library::String
    calling_convention::String
    parameter_types::Vector{String}
    return_types::Vector{String}
    line::Int
    column::Int
end

const OdinFileSummary = @NamedTuple begin
    path::String
    parsed::Bool
    syntax_errors::Int
    syntax_warnings::Int
    struct_count::Int
    positional_initializers::@NamedTuple{
        structs::Int,
        non_structs::Int,
        unresolved::Int,
        explicit_type::Int,
        declared_type::Int,
        direct_call::Int,
        return_result::Int,
        nested_element::Int,
        named_field::Int,
        assignment_target::Int,
    }
    unresolved_initializers::Vector{@NamedTuple{
        line::Int,
        column::Int,
    }}
    findings::Vector{OdinFinding}
    separators::Vector{OdinSeparatorEvidence}
    initializers::Vector{OdinInitializer}
    procedures::Vector{OdinProcedureMetric}
    symbols::Vector{OdinDeclarationSymbol}
    imports::Vector{OdinImport}
    references::Vector{OdinReference}
    call_edges::Vector{OdinCallEdge}
    procedure_bodies::Vector{OdinProcedureBody}
    interop_signatures::Vector{OdinInteropSignature}
end

const OdinEngineResponse = @NamedTuple begin
    schema_version::String
    engine_version::String
    files::Vector{OdinFileSummary}
    initializer_register::OdinInitializerRegister
end

"""Return syntax diagnostics from parser-backed Odin analysis."""
function check_syntax(
    root::String,
    files::Vector{String},
    configuration::EffectiveSettings=load_settings())
    return analyze(root, files, configuration).diagnostics
end

"""Return Odin diagnostics and parser-backed procedure measurements."""
function analyze(
    root::String,
    files::Vector{String},
    configuration::EffectiveSettings=load_settings())
    isempty(files) && return empty_analysis()
    response = analyze_files(files)
    analysis = empty_analysis()
    analysis = merge(analysis, (;
        initializer_register=OdinInitializerRegisterEvidence(
            Int(response.initializer_register.limit),
            Int(response.initializer_register.high_water),
            Int(response.initializer_register.declaration_count),
            Int(response.initializer_register.parameter_count),
            Int(response.initializer_register.field_count))))
    for summary in response.files
        append_file_summary!(analysis, root, summary, configuration)
    end
    apply_reviewed_allocation_policies!(
        analysis.diagnostics,
        root,
        files,
        configuration)
    return analysis
end

"""Return parser-backed Odin metrics without applying analysis policy."""
function analyze_metrics(root::String, files::Vector{String})
    isempty(files) && return (
        parsed=true,
        functions=FunctionAnalysis[],
        struct_counts=Dict{String, Int}())
    response = analyze_files(files)
    functions = FunctionAnalysis[]
    struct_counts = Dict{String, Int}()
    for summary in response.files
        append!(functions, backend_functions(root, summary))
        struct_counts[repository_path(String(summary.path), root)] =
            Int(summary.struct_count)
    end
    return (
        parsed=all(summary -> summary.parsed && summary.syntax_errors == 0,
            response.files),
        functions,
        struct_counts)
end

"""Run the native parser for the requested Odin source files."""
function analyze_files(files; format::Symbol=odin_engine_format())
    format in (:json, :binary) ||
        throw(ArgumentError("unknown Odin analysis format: $format"))
    ensure_engine()
    declaration_files = stock_collection_declarations(files)
    environment = Dict("ODIN_ENGINE_FORMAT" => string(format))
    if !isempty(declaration_files)
        odin_root = readchomp(`odin root`)
        push!(environment,
            "ODIN_ENGINE_ODIN_ROOT" => odin_root,
            "ODIN_ENGINE_DECLARATIONS" => join(declaration_files, '\n'))
    end
    command = addenv(Cmd(vcat([ENGINE_BUILD], files)), environment)
    format == :binary && return decode_odin_engine_binary(read(command))
    return decode_odin_engine_response(read(command, String))
end

"""Select the private Odin wire format without changing public analyzer JSON."""
function odin_engine_format()
    value = get(ENV, "EUCLID_ODIN_ANALYSIS_FORMAT", "binary")
    value in ("json", "binary") ||
        throw(ArgumentError("unknown Odin analysis format: $value"))
    return Symbol(value)
end

"""Decode native JSON directly into the typed response and validate its schema."""
function decode_odin_engine_response(source::String)
    response = JSON.parse(source, OdinEngineResponse; unknown_fields=:ignore)
    validate_odin_engine_schema(response.schema_version)
    return response
end

"""Reject incompatible native schema versions independently of wire format."""
function validate_odin_engine_schema(schema_version::String)
    schema_version == SCHEMA_VERSION || error(
        "Odin engine schema mismatch: expected $SCHEMA_VERSION, " *
        "received $schema_version")
end

"""Return bounded stock collection sources needed by analyzed imports."""
function stock_collection_declarations(files)
    packages = Set{String}()
    for path in files
        isfile(path) || continue
        source = read(path, String)
        occursin(r"""["]vendor:sdl3["]""", source) &&
            push!(packages, "vendor/sdl3")
        occursin(r"""["]core:simd["]""", source) &&
            push!(packages, "core/simd")
    end
    isempty(packages) && return String[]
    odin_root = readchomp(`odin root`)
    declarations = String[]
    for package in sort!(collect(packages))
        directory = joinpath(odin_root, package)
        append!(declarations, filter(
            path -> endswith(path, ".odin") && isfile(path),
            readdir(directory; join=true)))
    end
    return sort!(declarations)
end

"""Create mutable collections for one native Odin analysis response."""
function empty_analysis()
    return (
        diagnostics=Diagnostic[],
        functions=FunctionAnalysis[],
        dependencies=DependencyEdge[],
        declarations=DeclarationRecord[],
        import_bindings=ImportBinding[],
        references=ReferenceRecord[],
        call_edges=CallEdge[],
        clone_candidates=CloneCandidate[],
        resource_events=Diagnostic[],
        interop_signatures=InteropSignature[],
        struct_counts=Dict{String, Int}(),
        positional_initializers=Dict{String, OdinPositionalCounts}(),
        initializer_register=nothing)
end

"""Append all canonical facts from one native Odin file summary."""
function append_file_summary!(analysis, root, summary, configuration)
    source_path = repository_path(String(summary.path), root)
    analysis.struct_counts[source_path] = Int(summary.struct_count)
    counts = summary.positional_initializers
    analysis.positional_initializers[source_path] = OdinPositionalCounts(
        counts.structs, counts.non_structs, counts.unresolved,
        counts.explicit_type, counts.declared_type,
        counts.direct_call, counts.return_result, counts.nested_element,
        counts.named_field, counts.assignment_target,
        OdinUnresolvedInitializer[
            OdinUnresolvedInitializer(Int(item.line), Int(item.column))
            for item in summary.unresolved_initializers])
    append_summary_analysis!(
        analysis.diagnostics,
        analysis.resource_events,
        analysis.functions,
        root,
        summary,
        configuration)
    append!(analysis.declarations, declaration_records(source_path, summary))
    append_import_records!(analysis, root, source_path, summary.imports)
    append!(analysis.references, reference_records(source_path, summary.references))
    append!(analysis.call_edges, call_edge_records(source_path, summary.call_edges))
    append!(analysis.clone_candidates, clone_candidate_records(
        source_path, summary.procedure_bodies))
    append!(analysis.interop_signatures,
        interop_records(source_path, summary.interop_signatures))
end

"""Convert native parser-tokenized procedure bodies into clone candidates."""
function clone_candidate_records(source_path, bodies)
    return [CloneCandidate(
        CloneOccurrence(
            source_path, "odin", String(body.name),
            Int(body.start_line), Int(body.end_line)),
        join(String.(body.tokens), '\x1f'),
        length(body.tokens),
        max(Int(body.end_line) - Int(body.start_line) - 1, 0))
        for body in bodies]
end

"""Convert native explicit calls into canonical call graph edges."""
function call_edge_records(source_path, edges)
    return [CallEdge(
        source_path, "odin", isempty(item.caller) ? nothing : String(item.caller),
        String(item.callee), String(item.kind), Int(item.line), Int(item.column))
        for item in edges]
end

"""Derive the implicit package binding introduced by an Odin import target."""
function implicit_odin_binding(target)
    separator = findlast(':', target)
    package_path = separator === nothing ? target : target[nextind(target, separator):end]
    return splitpath(package_path)[end]
end

"""Append canonical dependency and binding records from native imports."""
function append_import_records!(analysis, root, source_path, imports)
    for item in imports
        target = String(item.target)
        binding = isempty(item.binding) ?
            implicit_odin_binding(target) : String(item.binding)
        Bool(item.is_using) || push!(analysis.import_bindings, ImportBinding(
            source_path, "odin", target, binding, "import",
            Int(item.line), Int(item.column)))
        target_path, resolution = resolve_odin_target(root, source_path, target)
        push!(analysis.dependencies, DependencyEdge(
            source_path, target, target_path, resolution, "odin", "import",
            Int(item.line), Int(item.column)))
    end
end

"""Convert native identifier references into canonical records."""
function reference_records(source_path, references)
    return [ReferenceRecord(
        source_path, "odin", String(item.name),
        isempty(item.scope) ? nothing : String(item.scope),
        Int(item.line), Int(item.column)) for item in references]
end

"""Convert native ABI signatures into canonical normalized records."""
function interop_records(source_path, signatures)
    return [InteropSignature(
        source_path, "odin", String(item.symbol), String(item.direction),
        isempty(item.library) ? nothing : String(item.library),
        String(item.calling_convention),
        normalize_odin_abi_types(item.parameter_types),
        normalize_odin_abi_types(item.return_types),
        Int(item.line), Int(item.column)) for item in signatures]
end

"""Normalize a native ABI type list."""
normalize_odin_abi_types(types) = [normalize_odin_abi_type(item) for item in types]

"""Normalize source-level Odin ABI type spelling."""
function normalize_odin_abi_type(type_name)
    text = replace(strip(String(type_name)), " " => "")
    mappings = Dict("rawptr" => "^void", "cstring" => "cstring")
    return get(mappings, text, text)
end

"""Promote native parser symbols into canonical declaration records."""
function declaration_records(source_path, summary)
    declarations = DeclarationRecord[]
    for symbol in summary.symbols
        name = String(symbol.name)
        scope = declaration_scope(symbol, summary)
        qualified_name = scope === nothing ? name : "$scope.$name"
        push!(declarations, DeclarationRecord(
            source_path,
            "odin",
            name,
            qualified_name,
            String(symbol.kind),
            scope,
            Int(symbol.line),
            Int(symbol.column),
            Bool(symbol.is_init),
            Bool(symbol.is_rodata)))
    end
    return declarations
end

"""Return the narrowest parser-measured procedure containing a declaration."""
function declaration_scope(symbol, summary)
    top_level_procedure(symbol, summary) && return nothing
    line = Int(symbol.line)
    enclosing = filter(
        metric -> Int(metric.start_line) <= line <= Int(metric.end_line),
        summary.procedures)
    isempty(enclosing) && return nothing
    metric = first(sort!(enclosing; by=item ->
        Int(item.end_line) - Int(item.start_line)))
    return String(metric.name)
end

"""Classify one parser-backed Odin package import against repository directories."""
function resolve_odin_target(root, source_path, target)
    occursin(':', target) && return nothing, "external"
    candidate = normpath(joinpath(root, dirname(source_path), target))
    relative_path = repository_path(candidate, root)
    parts = splitpath(relative_path)
    repository_owned = isdir(candidate) && !isabspath(relative_path) &&
        !isempty(parts) && first(parts) != ".."
    return repository_owned ? (relative_path, "repository") : (nothing, "unresolved")
end

"""Convert one native Odin file summary into configured diagnostics and metrics."""
function append_summary_analysis!(
    diagnostics,
    resource_events,
    functions,
    root,
    summary,
    configuration)
    if !summary.parsed || summary.syntax_errors != 0
        diagnostic = configured_diagnostic(
            configuration,
            syntax_diagnostic(root, summary))
        diagnostic === nothing || push!(diagnostics, diagnostic)
    end
    for finding in summary.findings
        raw_diagnostic = backend_diagnostic(root, summary, finding, configuration)
        append_backend_finding!(
            diagnostics, resource_events, configuration, raw_diagnostic)
    end
    append!(diagnostics, naming_diagnostics(root, summary, configuration))
    append!(diagnostics, return_tuple_diagnostics(root, summary, configuration))
    append!(diagnostics, parameter_count_diagnostics(root, summary, configuration))
    append!(diagnostics, declaration_order_diagnostics(root, summary, configuration))
    append!(diagnostics, documentation_diagnostics(root, summary, configuration))
    append!(diagnostics, spacing_diagnostics(root, summary, configuration))
    append!(functions, backend_functions(root, summary))
end

"""Append one configured backend finding unless allocation tracking is exempt."""
function append_backend_finding!(
    diagnostics, resource_events, configuration, raw_diagnostic)
    allocation = startswith(raw_diagnostic.rule_id, "ODIN-ALLOCATION-")
    allocation && is_odin_allocation_test_path(raw_diagnostic.path) && return
    allocation && push!(resource_events, raw_diagnostic)
    diagnostic = if allocation
        configured_allocation_diagnostic(configuration, raw_diagnostic)
    elseif raw_diagnostic.rule_id == POSITIONAL_STRUCT_RULE
        configured_initializer_diagnostic(configuration, raw_diagnostic)
    else
        configured_diagnostic(configuration, raw_diagnostic)
    end
    diagnostic === nothing || push!(diagnostics, diagnostic)
end

"""Apply configured policy to parser-confirmed separator spacing evidence."""
function spacing_diagnostics(root, summary, configuration)
    diagnostics = Diagnostic[]
    path = repository_path(String(summary.path), root)
    evidence = sort!(collect(summary.separators); by=item -> Int(item.offset))
    for separator in evidence
        rule_id, policy = separator_rule_and_policy(
            String(separator.kind), configuration.odin_spacing)
        message = separator_spacing_message(separator, policy)
        message === nothing && continue
        diagnostic = Diagnostic(
            rule_id, Ignore, path, Int(separator.line), Int(separator.column),
            message, nothing, nothing, "odin-ast-spacing",
            String(separator.separator_context), String(separator.kind), nothing,
            "definite")
        configured = configured_diagnostic(configuration, diagnostic)
        configured === nothing || push!(diagnostics, configured)
    end
    return diagnostics
end

"""Select the rule and independent spacing policy for one native separator kind."""
function separator_rule_and_policy(kind::String, settings::OdinSpacingSettings)
    kind == "colon" && return (
        "ODIN-DECLARATION-COLON-SPACING", settings.declaration_colon)
    kind == "equals" && return ("ODIN-EQUALS-SPACING", settings.equals)
    kind == "inferred" && return (
        "ODIN-INFERRED-DECLARATION-SPACING", settings.inferred_declaration)
    kind == "constant" && return (
        "ODIN-CONSTANT-DECLARATION-SPACING", settings.constant_declaration)
    throw(ArgumentError("unknown native Odin separator kind: $kind"))
end

"""Return one combined diagnostic message for side and composite-token violations."""
function separator_spacing_message(separator, policy::SeparatorSpacing)
    issues = String[]
    append_spacing_side_issue!(
        issues, "before", policy.before,
        Bool(separator.before_eligible), Int(separator.before_spaces),
        Bool(separator.before_ascii_spaces))
    append_spacing_side_issue!(
        issues, "after", policy.after,
        Bool(separator.after_eligible), Int(separator.after_spaces),
        Bool(separator.after_ascii_spaces))
    if Bool(separator.internal_required) && !Bool(separator.internal_adjacent)
        push!(issues, "operator punctuation must be adjacent")
    end
    isempty(issues) && return nothing
    return "Odin $(separator.separator_context) separator `$(separator.kind)` " *
        "has invalid spacing: $(join(issues, "; "))."
end

"""Append a spacing issue only when an eligible side violates its exact policy."""
function append_spacing_side_issue!(
    issues,
    side::String,
    spacing::HorizontalSpacing,
    eligible::Bool,
    actual_spaces::Int,
    actual_ascii_spaces::Bool)
    eligible || return
    expected = spacing.exact_spaces
    expected === nothing && return
    actual_ascii_spaces && actual_spaces == expected && return
    expected_text = "$expected ASCII space(s)"
    actual_text = actual_ascii_spaces ? "$actual_spaces ASCII space(s)" :
        "$actual_spaces ASCII space(s) plus other horizontal whitespace"
    push!(issues, "$side expects $expected_text, found $actual_text")
end

"""Report attached Odin doc comments that do not match the configured template."""
function documentation_diagnostics(root, summary, configuration)
    diagnostics = Diagnostic[]
    template = configuration.documentation.odin_template
    for metric in summary.procedures
        Bool(metric.documented) || continue
        text = normalized_odin_documentation(String(metric.documentation))
        occursin(template, text) && continue
        name = String(metric.name)
        diagnostic = Diagnostic(
            "ODIN-DOC-MISSING",
            Ignore,
            repository_path(String(summary.path), root),
            Int(metric.start_line),
            1,
            "Odin procedure `$(name)` requires a doc comment matching " *
                "the configured template.",
            nothing,
            nothing,
            "odin-ast",
            name,
            "documentation",
            nothing,
            "stable")
        configured = configured_diagnostic(configuration, diagnostic)
        configured === nothing || push!(diagnostics, configured)
    end
    return diagnostics
end

"""Strip Odin line and block comment delimiters from documentation text."""
function normalized_odin_documentation(documentation)
    text = replace(documentation, r"(?m)^\s*//+\s?" => "")
    text = replace(text, r"(?s)^\s*/\*+\s?" => "")
    text = replace(text, r"(?s)\s*\*/\s*$" => "")
    return strip(replace(text, r"(?m)^\s*\*\s?" => ""))
end

"""Report package constants and structs declared after a procedure."""
function declaration_order_diagnostics(root, summary, configuration)
    diagnostics = Diagnostic[]
    procedure_section = false
    for symbol in sort(summary.symbols; by=item -> (item.line, item.column))
        kind = String(symbol.kind)
        top_level = kind == "procedure" ? top_level_procedure(symbol, summary) :
            !inside_procedure(symbol, summary)
        top_level || continue
        if kind == "procedure"
            procedure_section = true
        elseif procedure_section && (kind == "constant" || Bool(symbol.is_struct))
            name = String(symbol.name)
            declaration_kind = Bool(symbol.is_struct) ? "struct" : "constant"
            diagnostic = Diagnostic(
                "ODIN-DECLARATION-ORDER",
                Ignore,
                repository_path(String(summary.path), root),
                Int(symbol.line),
                Int(symbol.column),
                "Odin $(declaration_kind) declarations must appear before procedures.",
                nothing,
                nothing,
                "odin-ast",
                name,
                "declaration-order",
                nothing,
                "stable")
            configured = configured_diagnostic(configuration, diagnostic)
            configured === nothing || push!(diagnostics, configured)
        end
    end
    return diagnostics
end

"""Return whether a symbol is inside any parser-reported procedure body."""
function inside_procedure(symbol, summary)
    line = Int(symbol.line)
    return any(metric -> Int(metric.start_line) <= line <= Int(metric.end_line),
        summary.procedures)
end

"""Return whether a procedure symbol identifies a package-level procedure."""
function top_level_procedure(symbol, summary)
    name = String(symbol.name)
    line = Int(symbol.line)
    metric = findfirst(item ->
        String(item.name) == name && Int(item.start_line) == line,
        summary.procedures)
    metric === nothing && return false
    return !any(enclosing ->
        Int(enclosing.start_line) < line <= Int(enclosing.end_line),
        summary.procedures)
end

"""Convert neutral Odin parameter counts into one configured severity tier."""
function parameter_count_diagnostics(root, summary, configuration)
    diagnostics = Diagnostic[]
    warning = configuration.parameter_counts.odin_warning
    maximum = configuration.parameter_counts.odin_maximum
    for metric in summary.procedures
        count = Int(metric.parameter_count)
        count <= warning && continue
        rule_id, allowed = count > maximum ?
            ("ODIN-PARAMETERS-FAIL", maximum) :
            ("ODIN-PARAMETERS-WARN", warning)
        name = String(metric.name)
        diagnostic = Diagnostic(
            rule_id,
            Ignore,
            repository_path(String(summary.path), root),
            Int(metric.start_line),
            1,
            "Odin procedure `$(name)` has $(count) parameters; " *
                "maximum for this tier is $(allowed).",
            count,
            allowed,
            "odin-ast",
            name,
            "parameters",
            nothing,
            "stable")
        configured = configured_diagnostic(configuration, diagnostic)
        configured === nothing || push!(diagnostics, configured)
    end
    return diagnostics
end

"""Convert neutral Odin result counts into configured tuple-return findings."""
function return_tuple_diagnostics(root, summary, configuration)
    diagnostics = Diagnostic[]
    maximum = configuration.return_tuples.odin_maximum
    for metric in summary.procedures
        count = Int(metric.return_count)
        count <= maximum && continue
        name = String(metric.name)
        diagnostic = Diagnostic(
            "ODIN-RETURN-TUPLE",
            Ignore,
            repository_path(String(summary.path), root),
            Int(metric.start_line),
            1,
            "Odin procedure `$(name)` returns $(count) values; maximum is $(maximum).",
            count,
            maximum,
            "odin-ast",
            name,
            "return",
            nothing,
            "stable")
        configured = configured_diagnostic(configuration, diagnostic)
        configured === nothing || push!(diagnostics, configured)
    end
    return diagnostics
end

"""Convert neutral Odin declaration symbols into configured naming findings."""
function naming_diagnostics(root, summary, configuration)
    conventions = Dict(
        convention.kind => convention
        for convention in configuration.naming.conventions
        if convention.language == :odin)
    diagnostics = Diagnostic[]
    for symbol in summary.symbols
        kind = Symbol(String(symbol.kind))
        convention = get(conventions, kind, nothing)
        convention === nothing && continue
        name = String(symbol.name)
        valid_identifier_name(name, convention) && continue
        kind_name = replace(string(kind), '_' => ' ')
        diagnostic = Diagnostic(
            "ODIN-NAMING",
            Ignore,
            repository_path(String(summary.path), root),
            Int(symbol.line),
            Int(symbol.column),
            "Odin $(kind_name) `$(name)` must use $(convention.casing).",
            nothing,
            nothing,
            "odin-ast",
            name,
            string(kind),
            nothing,
            "stable")
        configured = configured_diagnostic(configuration, diagnostic)
        configured === nothing || push!(diagnostics, configured)
    end
    return diagnostics
end

"""Convert backend procedure measurements into canonical function records."""
function backend_functions(root, summary)
    path = repository_path(String(summary.path), root)
    lines = split(read(String(summary.path), String), '\n'; keepempty=true)
    reductions = initializer_reductions(summary.initializers)
    return [FunctionAnalysis(
        path,
        "odin",
        String(metric.name);
        start_line=Int(metric.start_line),
        end_line=Int(metric.end_line),
        executable_lines=procedure_executable_lines(
            path, lines, Int(metric.start_line), Int(metric.end_line)),
        initializer_reduced_lines = procedure_initializer_lines(
            path, lines, metric, reductions),
        parameter_count=Int(metric.parameter_count),
        cyclomatic_complexity=Int(metric.cyclomatic_complexity),
        cognitive_complexity=nothing,
        documented=Bool(metric.documented),
        flat_switch_candidate=metric.flat_switch_candidate,
        flat_switch_outside_lines=length(metric.flat_switch_outside_lines))
        for metric in summary.procedures]
end

"""Retain computational RHS lines while absorbing nested declarative shells."""
function initializer_computation_lines(initializer, reductions)
    retained = BitSet()
    for field in initializer.fields
        field.simple && continue
        aggregate = get(reductions, field.aggregate_offset, nothing)
        if aggregate !== nothing
            union!(retained, aggregate.computation)
        else
            union!(retained, reduce_initializer_span(
                BitSet(field.code_lines),
                field.start_offset, field.end_offset, reductions))
        end
    end
    return retained
end

"""Build inside-out reductions independently of the selected rule responses."""
function initializer_reductions(initializers)
    reductions = Dict{Int, @NamedTuple{
        initializer::OdinInitializer, retained::BitSet, computation::BitSet}}()
    for initializer in sort(filter(item -> item.valid, initializers);
            by=item -> item.end_offset - item.start_offset)
        computation = initializer_computation_lines(initializer, reductions)
        retained = copy(computation)
        push!(retained, initializer.start_line)
        initializer.shell_lines == 2 && push!(retained, initializer.end_line)
        reductions[initializer.start_offset] = (; initializer, retained, computation)
    end
    return reductions
end

"""Find outermost eligible literals wholly contained in one expression span."""
function outer_initializer_reductions(start_offset, end_offset, reductions)
    candidates = sort([item for item in values(reductions)
        if start_offset <= item.initializer.start_offset &&
            item.initializer.end_offset <= end_offset];
        by=item -> (item.initializer.start_offset, -item.initializer.end_offset))
    outer = eltype(candidates)[]
    boundary = -1
    for item in candidates
        item.initializer.start_offset < boundary && continue
        push!(outer, item)
        boundary = item.initializer.end_offset
    end
    return outer
end

"""Replace eligible literal spans without erasing shared-line contributions."""
function reduce_initializer_span(retained, start_offset, end_offset, reductions)
    outer = outer_initializer_reductions(start_offset, end_offset, reductions)
    for item in outer
        literal = item.initializer
        setdiff!(retained, literal.start_line:literal.end_line)
    end
    for item in outer
        union!(retained, item.retained)
    end
    return retained
end

"""Count reduced procedure lines while preserving the ordinary body boundaries."""
function procedure_initializer_lines(path, lines, metric, reductions)
    metric.start_line == metric.end_line && return 1
    comments = source_comment_lines(path, lines)
    retained = BitSet(line for line in (metric.start_line + 1):(metric.end_line - 1)
        if !isempty(strip(lines[line])) && line ∉ comments)
    original = copy(retained)
    reduce_initializer_span(retained, metric.start_offset, metric.end_offset, reductions)
    intersect!(retained, original)
    return length(retained)
end

"""Count executable lines inside an Odin procedure body."""
function procedure_executable_lines(path, lines, start_line, end_line)
    start_line == end_line && return 1
    start_line += 1
    end_line -= 1
    start_line > end_line && return 0
    return executable_source_lines(path, lines, start_line, end_line)
end

"""Convert an Odin backend finding into a configured diagnostic."""
function backend_diagnostic(root, summary, finding, configuration)
    allocator_source = optional_string(finding, :allocator_source)
    rule_id = configured_allocation_rule(
        String(finding.rule_id),
        allocator_source,
        configuration)
    target = optional_string(finding, :target)
    if rule_id == POSITIONAL_STRUCT_RULE && target !== nothing
        target = repository_path(String(target), root)
    end
    return Diagnostic(
        rule_id,
        Ignore,
        repository_path(String(summary.path), root),
        Int(finding.line),
        Int(finding.column),
        String(finding.message),
        nothing,
        nothing,
        "odin-ast",
        optional_string(finding, :subject),
        optional_string(finding, :operation),
        allocator_source,
        optional_string(finding, :certainty),
        optional_string(finding, :procedure),
        target,
        nothing,
        nothing)
end

"""Apply the baseline and first matching filename override to an allocation."""
function configured_allocation_diagnostic(configuration, diagnostic)
    configured = configured_diagnostic(configuration, diagnostic)
    configured === nothing && return nothing
    response = allocation_response_override(
        configuration,
        configured,
        configured.response)
    return diagnostic_with_response(configured, response)
end

"""Return the first filename/category allocation response override or the baseline."""
function allocation_response_override(configuration, diagnostic, baseline)
    category = allocation_category(diagnostic.rule_id)
    filename = basename(diagnostic.path)
    for override in configuration.allocations.response_overrides
        override.category == category || continue
        occursin(override.filename_pattern, filename) || continue
        return override.response
    end
    return baseline
end

"""Apply reviewed allocation policies and report policy drift."""
function apply_reviewed_allocation_policies!(
    diagnostics::Vector{Diagnostic},
    root::String,
    files::Vector{String},
    configuration::EffectiveSettings)
    scanned_paths = Set(repository_path(path, root) for path in files)
    policies = filter(
        policy -> policy.path in scanned_paths &&
            !is_odin_allocation_test_path(policy.path),
        configuration.allocations.reviewed_policies)
    isempty(policies) && return diagnostics

    match_counts = zeros(Int, length(policies))
    drift = Diagnostic[]
    for index in eachindex(diagnostics)
        diagnostic = diagnostics[index]
        startswith(diagnostic.rule_id, "ODIN-ALLOCATION-") || continue
        diagnostic.rule_id == "ODIN-ALLOCATION-POLICY-DRIFT" && continue
        policy_indices = findall(
            policy -> policy_matches(policy, diagnostic, root),
            policies)
        for policy_index in policy_indices
            match_counts[policy_index] += 1
        end
        if length(policy_indices) == 1
            diagnostics[index] = apply_policy(
                diagnostic,
                policies[only(policy_indices)])
        elseif length(policy_indices) > 1
            policy_ids = join((policies[item].id for item in policy_indices), ", ")
            push!(drift, policy_drift_diagnostic(
                diagnostic.path,
                diagnostic.line,
                diagnostic.column,
                "Allocation matches multiple reviewed policies: $policy_ids."))
        end
    end

    append_allocation_policy_count_drift!(drift, policies, match_counts)
    append!(diagnostics, drift)
    return diagnostics
end

"""Append drift diagnostics for reviewed allocation policy match counts."""
function append_allocation_policy_count_drift!(drift, policies, match_counts)
    for (policy, count) in zip(policies, match_counts)
        if count < policy.minimum_matches || count > policy.maximum_matches
            message = "Reviewed allocation policy $(policy.id) expected " *
                "$(policy.minimum_matches)-$(policy.maximum_matches) matches, " *
                "found $count."
            push!(drift, policy_drift_diagnostic(policy.path, 1, 1, message))
        end
    end
end

"""Return a path relative to the repository being analyzed."""
repository_path(path::String, root::String) =
    replace(relpath(abspath(path), abspath(root)), '\\' => '/')

"""Return whether a diagnostic satisfies every policy constraint."""
function policy_matches(policy, diagnostic::Diagnostic, root::String)
    repository_path(joinpath(root, diagnostic.path), root) == policy.path || return false
    diagnostic.procedure == policy.procedure || return false
    allocation_category(diagnostic.rule_id) == policy.category || return false
    optional_match(policy.operation, diagnostic.operation) || return false
    optional_match(policy.target, diagnostic.allocation_target) || return false
    optional_match(policy.allocator_source, diagnostic.allocator_source) || return false
    policy.certainty === nothing ||
        diagnostic.certainty == string(policy.certainty) || return false
    return true
end

"""Match an optional expected value against an actual value."""
optional_match(expected, actual) = expected === nothing || expected == actual

"""Extract the allocation category from an allocation rule identifier."""
function allocation_category(rule_id::String)
    suffix = replace(rule_id, "ODIN-ALLOCATION-" => "")
    return Symbol(lowercase(replace(suffix, '-' => '_')))
end

"""Attach a reviewed allocation policy decision to a diagnostic."""
function apply_policy(diagnostic::Diagnostic, policy)
    return Diagnostic(
        diagnostic.rule_id,
        policy.response,
        diagnostic.path,
        diagnostic.line,
        diagnostic.column,
        diagnostic.message,
        diagnostic.measured,
        diagnostic.allowed,
        diagnostic.source,
        diagnostic.subject,
        diagnostic.operation,
        diagnostic.allocator_source,
        diagnostic.certainty,
        diagnostic.procedure,
        diagnostic.allocation_target,
        policy.id,
        policy.reason)
end

"""Create a diagnostic describing reviewed allocation policy drift."""
function policy_drift_diagnostic(path, line, column, message)
    return Diagnostic(
        "ODIN-ALLOCATION-POLICY-DRIFT",
        Fail,
        path,
        line,
        column,
        message,
        nothing,
        nothing,
        "reviewed-allocation-policy")
end

"""Return a nonempty string property or `nothing`."""
function optional_string(object, property::Symbol)
    hasproperty(object, property) || return nothing
    value = String(getproperty(object, property))
    return isempty(value) ? nothing : value
end

"""Resolve an allocation finding to its configured category rule."""
function configured_allocation_rule(
    rule_id::String,
    allocator_source,
    configuration)
    rule_id == "ODIN-ALLOCATION-UNKNOWN" || return rule_id
    allocator_source === nothing && return rule_id
    pattern = findfirst(
        item -> item.source == allocator_source,
        configuration.allocations.source_patterns)
    pattern === nothing && return rule_id
    category = configuration.allocations.source_patterns[pattern].category
    return "ODIN-ALLOCATION-$(uppercase(replace(string(category), '_' => '-')))"
end

"""Build the Odin analyzer backend when its binary is absent or stale."""
function ensure_engine()
    source_files = filter(
        path -> endswith(path, ".odin"),
        readdir(ENGINE_SOURCE; join=true))
    newest_source = maximum(mtime, source_files)
    if isfile(ENGINE_BUILD) && mtime(ENGINE_BUILD) >= newest_source
        return
    end

    mkpath(dirname(ENGINE_BUILD))
    run(`odin build $ENGINE_SOURCE -out:$ENGINE_BUILD`)
end

"""Convert Odin parser failure output into a syntax diagnostic."""
function syntax_diagnostic(root, summary)
    return Diagnostic(
        "ODIN-SYNTAX",
        Ignore,
        repository_path(String(summary.path), root),
        1,
        1,
        "Odin parser reported $(summary.syntax_errors) syntax error(s).",
        Int(summary.syntax_errors),
        0,
        "odin-ast")
end

include("binary.jl")

end