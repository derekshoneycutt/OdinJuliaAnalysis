module OdinJuliaAnalysis

export main
export AnalysisSettings, AnalysisThresholds, FindingResponse, Ignore, Report, Warn, Fail
export AllocationResponseOverride, AllocationSettings, AllocatorSourcePattern
export ReviewedAllocationPolicy
export KnownAllocatingProcedure, ReportSettings, RuleSetting, ScanProfile
export ReviewedDiagnosticPolicy, ReviewedInitializerPolicy
export OdinBuildSettings, OdinBuildTarget
export ReturnTupleSettings
export ParameterCountSettings
export FunctionMetricSettings, ResponseThresholds, ReviewedComplexity
export AnalysisExtension, AnalysisPhase
export AfterDiscovery, AfterLanguageAnalysis, AfterRepositoryAnalysis
export AnalysisContext, ExtensionResult, RuleDefinition
export OdinInitializerRegisterEvidence
export CallEdge, CallRoot, CloneCandidate, CloneGroup, CloneOccurrence, DeclarationRecord
export ResourceLifetimeSummary
export SecurityBoundaryPath
export TestCoverageEvidence, TestCoverageCounts, TestCoverageStatistics
export DependencyEdge, Diagnostic, ImportBinding
export IncludeEdge
export ReferenceRecord
export InteropSignature, InteropBridgePair
export FileStatistics, FunctionStatistics, StatisticsSelection, SourceStatisticsReport
export SourceTotals, MetricScope, SQLStatistics, SQLStatementStatistics
export analyze_source_statistics
export ArchitectureLayer, ArchitectureDependency, ArchitectureSettings
export extension_id, extension_api_version, extension_rules
export extension_phases, extension_dependencies, analyze_extension
export EXTENSION_API_VERSION
export NamingConvention, NamingSettings
export ReviewedNamingPolicy
export JetEntryPoint, JetSettings
export CallRootEntryPoint, CallRootSettings, ReviewedImportPolicy
export default_call_root_settings
export default_jet_settings, default_naming_settings
export default_odin_build_settings
export default_return_tuple_settings
export default_parameter_count_settings
export default_function_metric_settings
export default_architecture_settings
export DuplicateCodeSettings, ReviewedClonePolicy, default_duplicate_code_settings
export ResourceLifetimeContract, ResourceLifetimeSettings
export default_resource_lifetime_settings
export SecurityCallContract, SecuritySettings, default_security_settings
export CoverageSettings, default_coverage_settings
export DocumentationSettings, default_documentation_settings
export HorizontalSpacing, SeparatorSpacing, OdinSpacingSettings
export default_odin_spacing_settings
export SQLiteValue, SQLiteNull, SQLiteInteger, SQLiteReal, SQLiteText, SQLiteBlob
export SQLiteBind, SQLiteValidationStep, SQLiteFileStep, SQLiteFixtureStep
export SQLiteValidationCase, SQLiteRunnerSettings, SQLiteValidationSettings
export default_sqlite_validation_settings
export SQLSourceSpan, SQLToken, SQLLexicalIssue, SQLCapabilities, SQLSourceEvidence
export SQLStructure, SQLStatementRecord, SQLQueryRecord, SQLDeclarationRecord
export SQLProjectionRecord, SQLAliasRecord, SQLJoinRecord, SQLCTERecord
export SQLBindRecord, SQLCapabilityGap
export SQLiteValidationFailure, SQLiteProviderEvidence, SQLiteStepEvidence
export SQLiteCaseEvidence, SQLiteSourceCoverage, SQLiteValidationEvidence

using JSON
using JuliaSyntax
using SHA

include("configuration/sqlite_settings.jl")
include("configuration/settings_types.jl")
include("sql_engine/model.jl")
include("sql_validation/model.jl")
include("core/model.jl")
include("core/analysis_hierarchy.jl")
include("core/statistics.jl")
include("core/sql_statistics.jl")
include("sql_validation/request.jl")
include("sql_validation/process.jl")
include("sql_validation/result.jl")
include("sql_validation/validation.jl")
include("configuration/rule_registry.jl")
include("core/extension_api.jl")
include("configuration/settings_loader.jl")
include("analysis/architecture_engine.jl")
include("analysis/reachability_engine.jl")
include("analysis/duplicate_code.jl")
include("analysis/resource_lifetime.jl")
include("analysis/security_boundaries.jl")
include("analysis/test_coverage.jl")
include("analysis/unused_imports.jl")
include("analysis/interop_engine.jl")
include("analysis/naming_policies.jl")
include("analysis/reviewed_complexity.jl")
include("analysis/reviewed_diagnostics.jl")
include("core/discovery.jl")
include("hlsl_engine/HLSLEngine.jl")
include("analysis/common_rules.jl")
include("markdown_engine/MarkdownEngine.jl")
include("sql_engine/SQLEngine.jl")
include("julia_engine/JuliaEngine.jl")
include("jet_engine/JetEngine.jl")
include("odin_engine/OdinEngine.jl")
include("odin_engine/OdinBuildEngine.jl")
include("reporting/reporting.jl")
include("reporting/sql_reporting.jl")
include("reporting/markdown_report.jl")

const VERSION = v"0.1.0"
const ANALYSIS_ROOT = normpath(joinpath(@__DIR__, ".."))

mutable struct CheckOptionState
    root::String
    format::String
    color::Symbol
    progress::Symbol
    settings_path::String
    report_path::Union{Nothing, String}
    full_report_path::Union{Nothing, String}
end

mutable struct StatsOptionState
    path::String
    format::String
    function_name::Union{Nothing, String}
    line::Union{Nothing, Int}
end

struct SourceLineCounts
    blank::Int
    comment::Int
    code::Int
end

"""Write analyzer command-line usage information."""
function usage(io::IO)
    println(io, "Usage: julia analyze.jl COMMAND [PATH] [OPTIONS]")
    println(io)
    println(io, "Commands:")
    println(io, "    check [PATH]              Verify a repository (default PATH: current directory)")
    println(io, "    stats FILE                Measure one Julia, Odin, SQL or HLSL source file")
    println(io)
    println(io, "Check options:")
    println(io, "    --format=text|json         Select human or machine output")
    println(io, "    --color=auto|always|never  Control text report colors")
    println(io, "    --progress=auto|always|never")
    println(io, "                                Control progress written to stderr")
    println(io, "    --settings=PATH            Load settings from PATH")
    println(io, "    --report=PATH              Write a compact Markdown report")
    println(io, "    --full-report=PATH         Write a comprehensive Markdown report")
    println(io, "    -h, --help                 Show this help")
    println(io)
    println(io, "Stats options:")
    println(io, "    --function=NAME           Select exact functions (Julia/Odin only)")
    println(io, "    --line=LINE               Select the innermost function or SQL statement")
    println(io, "                                HLSL supports whole-file statistics only")
    println(io, "    --format=text|json        Select human or machine output")
    println(io, "    -h, --help                 Show this help")
    println(io)
    println(io, "Examples:")
    println(io, "    julia analyze.jl check .")
    println(io, "    julia analyze.jl check src --format=json")
    println(io, "    julia analyze.jl stats src/example.jl --line=42")
    println(io)
    println(io,
        "Exit codes: 0 success, 1 policy findings, 2 incomplete analysis or bad usage.")
end

"""Run the analyzer command requested by command-line arguments."""
function main(arguments::Vector{String})
    if isempty(arguments) || first(arguments) in ("-h", "--help")
        usage(stdout)
        return 0
    end

    command = first(arguments)
    if command == "stats"
        return run_stats_command(arguments[2:end])
    elseif command != "check"
        println(stderr, "OdinJuliaAnalysis: command not implemented: ", command)
        return 2
    end

    options = parse_check_options(arguments[2:end])
    options === nothing && return 2
    options === :help && return 0

    progress = progress_callback(options.progress)
    report_progress(progress, "Loading analysis settings")
    configuration = try
        load_settings(options.settings_path)
    catch error
        println(stderr, "OdinJuliaAnalysis: ", sprint(showerror, error))
        return 2
    end
    report = check_repository(options.root; configuration, progress)
    write_analysis_outputs(report, options, configuration)
    return report.exit_code
end

"""Measure and render statistics for one source file."""
function run_stats_command(arguments)
    options = parse_stats_options(arguments)
    options === nothing && return 2
    options === :help && return 0
    report = try
        analyze_source_statistics(
            options.path;
            function_name=options.function_name,
            line=options.line)
    catch error
        println(stderr, "OdinJuliaAnalysis: ", sprint(showerror, error))
        return 2
    end
    write_statistics_report(stdout, report, options.format)
    return report.sql !== nothing &&
        report.sql.structural_status == "incomplete" ? 2 : 0
end

"""Parse stats-command options and require exactly one source path."""
function parse_stats_options(arguments)
    options = StatsOptionState("", "text", nothing, nothing)
    for argument in arguments
        if argument in ("-h", "--help")
            usage(stdout)
            return :help
        end
        apply_stats_option!(options, argument) || return nothing
    end
    isempty(options.path) && return stats_option_error(
        "stats requires a source file")
    options.format in ("text", "json") || return stats_option_error(
        "unsupported format: $(options.format)")
    options.function_name === nothing || options.line === nothing ||
        return stats_option_error("function and line selectors are mutually exclusive")
    return options
end

"""Apply one stats option or positional source path."""
function apply_stats_option!(options, argument)
    if startswith(argument, "--format=")
        options.format = split(argument, "="; limit=2)[2]
    elseif startswith(argument, "--function=")
        options.function_name = split(argument, "="; limit=2)[2]
        isempty(options.function_name) && return stats_option_error(
            "function name must not be empty") !== nothing
    elseif startswith(argument, "--line=")
        value = split(argument, "="; limit=2)[2]
        options.line = tryparse(Int, value)
        options.line === nothing && return stats_option_error(
            "line must be an integer") !== nothing
    elseif startswith(argument, "-")
        return stats_option_error("unknown option: $argument") !== nothing
    elseif isempty(options.path)
        options.path = argument
    else
        return stats_option_error(
            "stats accepts exactly one source file") !== nothing
    end
    return true
end

"""Write one stats option error and return parser failure."""
function stats_option_error(message)
    println(stderr, "OdinJuliaAnalysis: $message")
    return nothing
end

"""Write configured terminal and Markdown analysis outputs."""
function write_analysis_outputs(report, options, configuration)
    write_report(
        stdout,
        report,
        options.format;
        color=options.color,
        warning_limit=configuration.report.warning_limit,
        report_limit=configuration.report.report_limit)
    options.report_path === nothing ||
        write_markdown_file(options.report_path, report; comprehensive=false)
    options.full_report_path === nothing ||
        write_markdown_file(options.full_report_path, report; comprehensive=true)
end

"""Write one Markdown report artifact at the requested path."""
function write_markdown_file(path, report; comprehensive::Bool)
    report_path = abspath(path)
    mkpath(dirname(report_path))
    open(report_path, "w") do io
        write_markdown_report(io, report; comprehensive=comprehensive)
    end
end

"""Parse check-command options into repository and output settings."""
function parse_check_options(arguments::Vector{String})
    options = CheckOptionState(
        ".", "text", :auto, :auto, DEFAULT_SETTINGS_PATH, nothing, nothing)
    for argument in arguments
        if argument in ("-h", "--help")
            usage(stdout)
            return :help
        end
        parse_check_option!(options, argument) || return nothing
    end
    if options.format ∉ ("text", "json")
        println(stderr, "OdinJuliaAnalysis: unsupported format: ", options.format)
        return nothing
    end
    return (;
        root=abspath(options.root),
        options.format,
        options.color,
        options.progress,
        options.settings_path,
        options.report_path,
        options.full_report_path)
end

"""Apply one check-command option to mutable parser state."""
function parse_check_option!(options, argument)
    if startswith(argument, "--format=")
        options.format = split(argument, "="; limit=2)[2]
    elseif startswith(argument, "--color=") || startswith(argument, "--progress=")
        return parse_check_display_option!(options, argument)
    elseif startswith(argument, "--settings=") ||
        startswith(argument, "--report=") ||
        startswith(argument, "--full-report=")
        return parse_check_path_option!(options, argument)
    elseif startswith(argument, "-")
        println(stderr, "OdinJuliaAnalysis: unknown option: ", argument)
        return false
    else
        options.root = argument
    end
    return true
end

"""Apply one color or progress display-mode option."""
function parse_check_display_option!(options, argument)
    label = startswith(argument, "--color=") ? "color" : "progress"
    value = parse_display_mode(argument, label)
    value === nothing && return false
    label == "color" ? (options.color = value) : (options.progress = value)
    return true
end

"""Apply one settings or Markdown report path option."""
function parse_check_path_option!(options, argument)
    name, value = split(argument[3:end], "="; limit=2)
    isempty(value) && return empty_path_option(name)
    if name == "settings"
        options.settings_path = value
    elseif name == "report"
        options.report_path = value
    else
        options.full_report_path = value
    end
    return true
end

"""Parse one auto/always/never display mode option."""
function parse_display_mode(argument, label)
    value = split(argument, "="; limit=2)[2]
    if value ∉ ("auto", "always", "never")
        println(stderr, "OdinJuliaAnalysis: unsupported $label mode: ", value)
        return nothing
    end
    return Symbol(value)
end

"""Report an empty analyzer path option."""
function empty_path_option(label)
    println(stderr, "OdinJuliaAnalysis: $label path must not be empty")
    return false
end

"""Return a stderr progress callback for the requested display mode."""
function progress_callback(mode::Symbol)
    enabled = mode == :always || mode == :auto && get(stderr, :color, false)
    enabled || return nothing
    return message -> begin
        println(stderr, "    ", message)
        flush(stderr)
    end
end

"""Report one analysis milestone when progress output is enabled."""
report_progress(progress, message) = progress === nothing || progress(message)

"""Run julia-specific checks on an individual julia file."""
function analyze_julia_source_file!(relative_path, source, configuration, state)
    context, julia_diagnostics = JuliaEngine.checked_context(
        relative_path, source, configuration)
    append!(state.diagnostics, julia_diagnostics)
    if context === nothing
        isempty(julia_diagnostics) && JuliaEngine.file_context(relative_path, source)
        return
    end
    append!(state.diagnostics, JuliaEngine.check(context, configuration))
    append!(state.functions, JuliaEngine.analyze_functions(context))
    append!(state.dependencies, JuliaEngine.analyze_dependencies(context))
    append!(state.declarations, JuliaEngine.analyze_declarations(context))
    append!(state.import_bindings, JuliaEngine.analyze_import_bindings(context))
    append!(state.include_edges, JuliaEngine.analyze_includes(context))
    append!(state.references, JuliaEngine.analyze_references(context))
    append!(state.call_edges, JuliaEngine.analyze_calls(context))
    append!(state.clone_candidates, JuliaEngine.analyze_clone_candidates(context))
    append!(state.interop_signatures, JuliaEngine.analyze_interop(context))
    append!(state.julia_modules, JuliaEngine.analyze_modules(context))
    state.julia_file_facts[relative_path] = JuliaEngine.file_facts(context)
end

"""Run common and language-specific checks that operate on individual files."""
function analyze_source_files!(
    state,
    root,
    files,
    configuration)
    for path in files
        source = read(path, String)
        relative_path = replace(relpath(path, root), '\\' => '/')
        hlsl = source_language(path) == "hlsl" ?
            get!(state.hlsl_sources, relative_path) do
                HLSLEngine.analyze(source)
            end : nothing
        append!(state.diagnostics, check_common_rules(
            relative_path, source, configuration; hlsl))

        if endswith(path, ".jl")
            analyze_julia_source_file!(relative_path, source, configuration, state)
        elseif endswith(path, ".md")
            append!(
                state.diagnostics,
                MarkdownEngine.check(
                    relative_path,
                    source,
                    configuration;
                    filesystem_path=path))
        elseif endswith(path, ".sql")
            evidence = SQLEngine.analyze(source)
            state.sql_sources[relative_path] = evidence
            append!(state.diagnostics,
                SQLEngine.check(relative_path, evidence, configuration))
        end
    end
    record_hlsl_engine_status!(state)
    record_sql_engine_status!(state)
    validation = analyze_sqlite_validation(
        root, state.sql_sources, configuration.sqlite_validation)
    state.sqlite_validation[] = validation
    push!(state.engines, EngineStatus("sqlite-validation", validation.status,
        sqlite_validation_message(validation)))
end

"""Disclose lexical HLSL coverage and source-located failures without claiming parsing."""
function record_hlsl_engine_status!(state)
    failures = sort!(["$path:$(issue.line):$(issue.column): $(issue.message)"
        for (path, evidence) in state.hlsl_sources for issue in evidence.issues])
    status = isempty(state.hlsl_sources) ? "not-applicable" :
        isempty(failures) ? "complete" : "incomplete"
    message = isempty(failures) ?
        "Lexical accounting only; HLSL syntax and structural metrics are not analyzed." :
        join(failures, "\n")
    push!(state.engines, EngineStatus("hlsl-lexer", status, message))
end

"""Expose lexical and structural completion independently, including per-rule coverage."""
function record_sql_engine_status!(state)
    if isempty(state.sql_sources)
        push!(state.engines, EngineStatus("sql-lexer", "not-applicable", nothing))
        push!(state.engines, EngineStatus("sql", "not-applicable", nothing))
        record_sql_rule_status!(state)
        return
    end
    failed = sort!([path for (path, evidence) in state.sql_sources
        if !isempty(evidence.issues)])
    message = isempty(failed) ? nothing : join([
        "$path: $(first(state.sql_sources[path].issues).message)" for path in failed], "\n")
    push!(state.engines, EngineStatus(
        "sql-lexer", isempty(failed) ? "complete" : "incomplete", message))
    gaps = String[]
    for (path, evidence) in state.sql_sources, gap in evidence.structure.gaps
        line, column = SQLEngine.source_location(evidence, gap.span)
        push!(gaps, "$path:$line:$column: $(gap.message)")
    end
    complete = isempty(failed) && isempty(gaps)
    push!(state.engines, EngineStatus("sql", complete ? "complete" : "incomplete",
        complete ? nothing : join(vcat(message === nothing ? String[] : [message],
            sort!(gaps)), "\n")))
    record_sql_rule_status!(state)
end

"""Keep a completed lexical rule evaluated when deeper query structure is unsupported."""
function record_sql_rule_status!(state)
    for rule in SQLEngine.SQL_RULE_IDS
        status = isempty(state.sql_sources) ? "not-applicable" :
            all(evidence -> get(evidence.structure.rules, rule, :incomplete) ==
                :evaluated,
                values(state.sql_sources)) ? "complete" : "incomplete"
        push!(state.engines, EngineStatus("sql-rule:$rule", status,
            status == "incomplete" ? "Required SQL evidence is incomplete." : nothing))
    end
end

"""Run configured JET entry points and record engine completion."""
function run_jet_analysis!(diagnostics, engines, root, configuration, progress)
    entry_count = length(configuration.jet.entry_points)
    entry_label = entry_count == 1 ? "entry point" : "entry points"
    report_progress(progress, "Running JET on $entry_count configured $entry_label")
    try
        append!(diagnostics, JetEngine.analyze(root, configuration))
        push!(engines, EngineStatus("jet", "complete", nothing))
    catch error
        push!(engines, EngineStatus("jet", "failed", sprint(showerror, error)))
    end
end

"""Run native Odin source analysis and merge its diagnostics and metrics."""
function run_odin_analysis!(
    state,
    root,
    files,
    configuration,
    progress)
    odin_files = filter(path -> endswith(path, ".odin"), files)
    report_progress(progress, "Running Odin analysis on $(length(odin_files)) files")
    try
        odin_analysis = OdinEngine.analyze(root, odin_files, configuration)
        append!(state.diagnostics, odin_analysis.diagnostics)
        append!(state.functions, odin_analysis.functions)
        append!(state.dependencies, odin_analysis.dependencies)
        append!(state.declarations, odin_analysis.declarations)
        append!(state.import_bindings, odin_analysis.import_bindings)
        append!(state.references, odin_analysis.references)
        append!(state.call_edges, odin_analysis.call_edges)
        append!(state.clone_candidates, odin_analysis.clone_candidates)
        append!(state.resource_events, odin_analysis.resource_events)
        append!(state.interop_signatures, odin_analysis.interop_signatures)
        merge!(state.struct_counts, odin_analysis.struct_counts)
        merge!(state.positional_initializers, odin_analysis.positional_initializers)
        state.initializer_register[] = odin_analysis.initializer_register
        push!(state.engines, EngineStatus("odin", "complete", nothing))
    catch error
        push!(state.engines, EngineStatus("odin", "failed", sprint(showerror, error)))
    end
end

"""Run configured dependency architecture policy and record completion."""
function run_architecture_analysis!(state, configuration)
    if isempty(configuration.architecture.layers)
        push!(state.engines, EngineStatus("architecture", "not-applicable", nothing))
        return
    end
    try
        append!(state.diagnostics, analyze_architecture(
            state.dependencies, configuration))
        push!(state.engines, EngineStatus("architecture", "complete", nothing))
    catch error
        push!(state.engines, EngineStatus(
            "architecture", "failed", sprint(showerror, error)))
    end
end

"""Run analytical Odin builds and merge their findings and build records."""
function run_odin_build_analysis!(
    diagnostics,
    odin_builds,
    engines,
    root,
    configuration,
    progress)
    build_count = length(configuration.odin_build.targets)
    build_label = build_count == 1 ? "build" : "builds"
    report_progress(progress, "Running $build_count analytical Odin $build_label")
    try
        build_analysis = OdinBuildEngine.analyze(root, configuration)
        append!(diagnostics, build_analysis.diagnostics)
        append!(odin_builds, build_analysis.builds)
        push!(engines, EngineStatus("odin-build", "complete", nothing))
    catch error
        push!(engines, EngineStatus("odin-build", "failed", sprint(showerror, error)))
    end
end

"""Apply cross-engine policy and construct the canonical analysis report."""
function assemble_analysis_report(
    root,
    files,
    files_by_language,
    state,
    configuration)
    append!(state.diagnostics,
        function_metric_diagnostics(state.functions, configuration))
    apply_reviewed_complexity!(state.diagnostics, root, files, configuration)
    apply_constructor_naming_convention!(
        state.diagnostics, state.declarations, configuration)
    apply_reviewed_naming_policies!(state.diagnostics, root, files, configuration)
    cap_staging_responses!(state.diagnostics, configuration.report)
    files_analysis = analyze_files(
        root, files, state.struct_counts, state.diagnostics, state.sql_sources,
        state.hlsl_sources, state.positional_initializers;
        julia_file_facts=state.julia_file_facts)
    statistics = calculate_repository_statistics(files_analysis, state.functions)
    nested_files = run_repository_extension_phase!(
        state, root, files, configuration, files_analysis, statistics)
    append!(state.engines, extension_engine_statuses(
        configuration.extensions, state.extension_results))
    apply_reviewed_diagnostic_policies!(
        state.diagnostics, root, files, configuration)
    cap_staging_responses!(state.diagnostics, configuration.report)
    sort!(state.diagnostics; by=diagnostic_sort_key)
    ignored = remove_ignored_diagnostics!(state.diagnostics)
    exit_code = analysis_exit_code(state.diagnostics, state.engines, configuration)
    rule_summaries = summarize_rule_runs(
        configuration, files_by_language, state.diagnostics,
        ignored.counts, state.engines, state.call_roots;
        odin_allocation_files=count(
            path -> source_language(path) == "odin" &&
                !is_odin_allocation_test_path(path),
            files))
    report_state = merge(state, (;
        root, files, files_by_language, files_analysis, statistics,
        test_coverage_statistics=state.test_coverage_statistics[],
        ignored, rule_summaries, exit_code, configuration, nested_files))
    return canonical_analysis_report(report_state)
end

"""Run extensions against completed repository-analysis inventories."""
function run_repository_extension_phase!(
    state,
    root,
    files,
    configuration,
    files_analysis,
    statistics)
    return run_extension_phase!(
        state.extension_results,
        state.diagnostics,
        configuration,
        root,
        files,
        AfterRepositoryAnalysis;
        files=files_analysis,
        functions=state.functions,
        dependencies=state.dependencies,
        declarations=state.declarations,
        import_bindings=state.import_bindings,
        references=state.references,
        call_edges=state.call_edges,
        call_roots=state.call_roots,
        clone_candidates=state.clone_candidates,
        clone_groups=state.clone_groups,
        resource_lifetimes=state.resource_lifetimes,
        security_paths=state.security_paths,
        test_coverage=state.test_coverage,
        test_coverage_statistics=state.test_coverage_statistics[],
        interop_signatures=state.interop_signatures,
        interop_pairs=state.interop_pairs,
        statistics)
end

"""Construct the canonical report from fully analyzed repository state."""
function canonical_analysis_report(state)
    nested_files = haskey(state, :nested_files) && state.nested_files !== nothing ?
        state.nested_files : canonical_analysis_files(state)
    override_counts = initializer_override_counts(state)
    return AnalysisReport(
        "4.12.0",
        string(VERSION),
        state.root,
        string(state.configuration.profile),
        state.configuration.thresholds,
        state.configuration.parameter_counts,
        state.configuration.function_metrics,
        length(state.files),
        state.files_by_language,
        nested_files,
        state.dependencies,
        state.call_roots,
        state.test_coverage_statistics,
        state.statistics,
        state.diagnostics,
        state.ignored.diagnostics,
        state.ignored.counts,
        state.engines,
        state.odin_builds,
        state.extension_results,
        state.rule_summaries,
        state.exit_code,
        state.initializer_register[],
        override_counts,
        state.sqlite_validation[])
end

"""Count exact initializer type overrides after diagnostic filtering."""
function initializer_override_counts(state)
    ids = Set(policy.id for policy in
        state.configuration.report.reviewed_initializer_types)
    diagnostics = Iterators.flatten((state.diagnostics, state.ignored.diagnostics))
    counts = Dict{String, Int}("Report" => 0, "Ignore" => 0)
    for diagnostic in diagnostics
        diagnostic.rule_id == "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS" || continue
        diagnostic.reviewed_policy_id in ids || continue
        counts[string(diagnostic.response)] += 1
    end
    return counts
end

"""Nest all source-owned evidence for the canonical report."""
function canonical_analysis_files(state)
    return nest_analysis_files(
        state.files_analysis,
        state.functions;
        declarations=state.declarations,
        import_bindings=state.import_bindings,
        references=state.references,
        call_edges=state.call_edges,
        clone_candidates=state.clone_candidates,
        clone_groups=state.clone_groups,
        resource_lifetimes=state.resource_lifetimes,
        security_paths=state.security_paths,
        test_coverage=state.test_coverage,
        interop_signatures=state.interop_signatures,
        interop_pairs=state.interop_pairs)
end

"""Remove ignored diagnostics and return their records and rule counts."""
function remove_ignored_diagnostics!(diagnostics)
    ignored = filter(diagnostic -> diagnostic.response == Ignore, diagnostics)
    counts = Dict{String, Int}()
    for diagnostic in ignored
        counts[diagnostic.rule_id] = get(counts, diagnostic.rule_id, 0) + 1
    end
    filter!(diagnostic -> diagnostic.response != Ignore, diagnostics)
    return (diagnostics=ignored, counts)
end

"""Return the analyzer exit code for engine and policy outcomes."""
function analysis_exit_code(diagnostics, engines, configuration)
    any(engine -> engine.status in ("failed", "incomplete"), engines) && return 2
    policy_failure = any(
        diagnostic -> meets_threshold(diagnostic, configuration.failure_threshold),
        diagnostics)
    return policy_failure ? 1 : 0
end

"""Create mutable result collections for one repository analysis run."""
function repository_analysis_state()
    return (
        diagnostics=Diagnostic[],
        functions=FunctionAnalysis[],
        dependencies=DependencyEdge[],
        declarations=DeclarationRecord[],
        import_bindings=ImportBinding[],
        include_edges=IncludeEdge[],
        references=ReferenceRecord[],
        call_edges=CallEdge[],
        call_roots=CallRoot[],
        clone_candidates=CloneCandidate[],
        clone_groups=CloneGroup[],
        resource_events=Diagnostic[],
        resource_lifetimes=ResourceLifetimeSummary[],
        security_paths=SecurityBoundaryPath[],
        test_coverage=TestCoverageEvidence[],
        test_coverage_statistics=Ref{Union{Nothing, TestCoverageStatistics}}(nothing),
        interop_signatures=InteropSignature[],
        interop_pairs=InteropBridgePair[],
        struct_counts=Dict{String, Int}(),
        positional_initializers=Dict{String, OdinPositionalCounts}(),
        initializer_register=Ref{
            Union{Nothing, OdinInitializerRegisterEvidence}}(nothing),
        sql_sources=Dict{String, SQLSourceEvidence}(),
        hlsl_sources=Dict{String, HLSLEngine.SourceEvidence}(),
        julia_file_facts=Dict{String, JuliaEngine.JuliaFileFacts}(),
        julia_modules=JuliaEngine.JuliaModuleDefinition[],
        sqlite_validation=Ref(empty_sqlite_validation()),
        extension_results=ExtensionResult[],
        odin_builds=OdinBuildAnalysis[],
        engines=EngineStatus[
            EngineStatus("common", "complete", nothing),
            EngineStatus("julia", "complete", nothing),
            EngineStatus("markdown", "complete", nothing),
        ])
end

"""Run built-in and extension analysis through the language-analysis phase."""
function run_language_analysis!(state, root, files, configuration, progress)
    run_extension_phase!(state.extension_results, state.diagnostics, configuration,
        root, files, AfterDiscovery)
    analyze_source_files!(state, root, files, configuration)
    run_jet_analysis!(state.diagnostics, state.engines, root, configuration, progress)
    run_odin_analysis!(state, root, files, configuration, progress)
    append!(state.diagnostics, analyze_unused_imports(
        state.import_bindings, state.references, state.include_edges,
        state.declarations, root, files, configuration))
    append!(state.interop_pairs, pair_interop_signatures(state.interop_signatures))
    JuliaEngine.resolve_dependencies!(
        state.dependencies, root, files; definitions=state.julia_modules)
    run_architecture_analysis!(state, configuration)
    run_call_graph_analysis!(state, configuration)
    run_duplicate_code_analysis!(state, configuration)
    run_resource_lifetime_analysis!(state, configuration)
    run_security_analysis!(state, configuration)
    run_test_coverage_analysis!(state, root, configuration)
    language_files = analyze_files(
        root, files, state.struct_counts, state.diagnostics, state.sql_sources,
        state.hlsl_sources; julia_file_facts=state.julia_file_facts)
    language_statistics = calculate_repository_statistics(
        language_files, state.functions)
    run_language_extension_phase!(
        state, root, files, configuration, language_files, language_statistics)
end

"""Run extensions against completed language-analysis inventories."""
function run_language_extension_phase!(
    state,
    root,
    files,
    configuration,
    language_files,
    language_statistics)
    run_extension_phase!(state.extension_results, state.diagnostics,
        configuration, root, files, AfterLanguageAnalysis;
        files=language_files,
        functions=state.functions,
        dependencies=state.dependencies,
        declarations=state.declarations,
        import_bindings=state.import_bindings,
        references=state.references,
        call_edges=state.call_edges,
        call_roots=state.call_roots,
        clone_candidates=state.clone_candidates,
        clone_groups=state.clone_groups,
        resource_lifetimes=state.resource_lifetimes,
        security_paths=state.security_paths,
        test_coverage=state.test_coverage,
        test_coverage_statistics=state.test_coverage_statistics[],
        interop_signatures=state.interop_signatures,
        interop_pairs=state.interop_pairs,
        statistics=language_statistics)
end

"""Resolve configured call roots and reachability diagnostics."""
function run_call_graph_analysis!(state, configuration)
    append!(state.call_roots, collect_call_roots(
        state.declarations, state.interop_signatures, configuration))
    append!(state.diagnostics, analyze_reachability(
        state.declarations, state.call_edges, state.references,
        state.call_roots, configuration))
    push!(state.engines, EngineStatus(
        "call-graph", isempty(state.call_roots) ? "not-applicable" : "complete", nothing))
end

"""Collect exact clone groups and duplicate-code diagnostics."""
function run_duplicate_code_analysis!(state, configuration)
    clone_groups, clone_diagnostics = analyze_duplicate_code(
        state.clone_candidates, configuration)
    append!(state.clone_groups, clone_groups)
    append!(state.diagnostics, clone_diagnostics)
    push!(state.engines, EngineStatus(
        "duplicate-code", configuration.duplicate_code.enabled ?
            "complete" : "not-applicable", nothing))
end

"""Resolve allocation events against configured lifetime contracts."""
function run_resource_lifetime_analysis!(state, configuration)
    resource_lifetimes, lifetime_status = analyze_resource_lifetimes(
        state.resource_events, configuration)
    append!(state.resource_lifetimes, resource_lifetimes)
    lifetime_message = lifetime_status == "incomplete" ?
        "One or more allocation events lack a unique lifetime contract." : nothing
    push!(state.engines, EngineStatus(
        "resource-lifetime", lifetime_status, lifetime_message))
end

"""Analyze configured source-to-sink security boundaries."""
function run_security_analysis!(state, configuration)
    security_analysis = analyze_security_boundaries(state.call_edges, configuration)
    append!(state.security_paths, security_analysis.paths)
    append!(state.diagnostics, security_analysis.diagnostics)
    security_message = security_analysis.status == "incomplete" ?
        "Dynamic calls prevent complete configured boundary analysis." : nothing
    push!(state.engines, EngineStatus(
        "security", security_analysis.status, security_message))
end

"""Correlate configured runtime coverage with static test reachability."""
function run_test_coverage_analysis!(state, root, configuration)
    if !configuration.coverage.enabled
        push!(state.engines, EngineStatus("test-coverage", "not-applicable", nothing))
        return
    end
    try
        analysis = analyze_test_coverage(
            root,
            state.functions,
            state.call_edges,
            state.call_roots,
            configuration)
        append!(state.test_coverage, analysis.evidence)
        state.test_coverage_statistics[] = analysis.statistics
        push!(state.engines, EngineStatus("test-coverage", "complete", nothing))
    catch error
        push!(state.engines, EngineStatus(
            "test-coverage", "failed", sprint(showerror, error)))
    end
end

"""Analyze a repository and return its canonical analysis report."""
function check_repository(
    root::String;
    configuration::EffectiveSettings=load_settings(),
    progress=nothing)
    report_progress(progress, "Discovering source files")
    excludes = exclusions_for_root(root, configuration.enforcement_excludes)
    files = discover_sources(root, excludes)
    files_by_language = count_files_by_language(files)
    report_progress(progress, "Checking $(length(files)) source files")
    state = repository_analysis_state()
    run_language_analysis!(state, root, files, configuration, progress)
    run_odin_build_analysis!(
        state.diagnostics,
        state.odin_builds,
        state.engines,
        root,
        configuration,
        progress)
    report_progress(progress, "Assembling the canonical report")
    return assemble_analysis_report(
        root, files, files_by_language, state, configuration)
end

"""Return line, function, and struct totals for every discovered source file."""
function analyze_files(
    root, files, struct_counts, diagnostics,
    sql_sources=Dict{String, SQLSourceEvidence}(),
    hlsl_sources=Dict{String, HLSLEngine.SourceEvidence}(),
    positional_initializers=Dict{String, OdinPositionalCounts}();
    julia_file_facts=nothing)
    return map(files) do path
        source = read(path, String)
        relative_path = replace(relpath(path, root), '\\' => '/')
        language = source_language(path)
        sql = language == "sql" ?
            get!(sql_sources, relative_path) do
                SQLEngine.analyze(source)
            end : nothing
        hlsl = language == "hlsl" ?
            get!(hlsl_sources, relative_path) do
                HLSLEngine.analyze(source)
            end : nothing
        parsed = source_parsed(relative_path, language, diagnostics)
        julia_facts = language == "julia" && parsed ?
            cached_julia_file_facts(relative_path, source, julia_file_facts) : nothing
        struct_count = julia_facts === nothing ? get(struct_counts, relative_path, 0) :
            julia_facts.struct_count
        analyze_file(
            relative_path, path, source, language, parsed, struct_count;
            sql, hlsl,
            positional_initializers=get(positional_initializers, relative_path, nothing),
            julia_documentation_lines=julia_facts === nothing ? nothing :
                julia_facts.documentation_lines)
    end
end

"""Reuse repository Julia facts or compute both statistics from one standalone parse."""
function cached_julia_file_facts(path, source, facts)
    facts !== nothing && haskey(facts, path) && return facts[path]
    return JuliaEngine.file_facts(JuliaEngine.file_context(path, source))
end

"""Return line and declaration totals for one source file."""
function analyze_file(
    path, filesystem_path, source, language, parsed, struct_count;
    sql::Union{Nothing, SQLSourceEvidence}=nothing,
    hlsl::Union{Nothing, HLSLEngine.SourceEvidence}=nothing,
    positional_initializers::Union{Nothing, OdinPositionalCounts}=nothing,
    julia_documentation_lines=nothing)
    if language == "hlsl"
        evidence = hlsl === nothing ? HLSLEngine.analyze(source) : hlsl
        return lexical_file_analysis(path, language, evidence, false)
    end
    if language == "sql"
        evidence = sql === nothing ? SQLEngine.analyze(source) : sql
        return lexical_file_analysis(path, language, evidence,
            evidence.capabilities.query_structure == :complete; sql=evidence)
    end
    lines = split(source, '\n'; keepempty=true)
    physical_lines = isempty(source) ? 0 :
        length(lines) - (isempty(last(lines)) ? 1 : 0)
    content_lines = @view lines[1:physical_lines]
    line_counts = file_line_counts(
        filesystem_path, source, lines, content_lines,
        physical_lines, language, parsed; julia_documentation_lines)
    return FileAnalysis(
        path,
        language;
        physical_lines,
        source_lines=physical_lines - line_counts.blank,
        code_lines=line_counts.code,
        comment_lines=line_counts.comment,
        blank_lines=line_counts.blank,
        struct_count,
        parsed,
        positional_initializers)
end

"""Build file totals from lexical line classifications."""
function lexical_file_analysis(path, language, evidence, parsed; sql=nothing)
    return FileAnalysis(path, language;
        physical_lines=length(evidence.line_kinds),
        source_lines=count(!=(:blank), evidence.line_kinds),
        code_lines=count(==(:code), evidence.line_kinds),
        comment_lines=count(==(:comment), evidence.line_kinds),
        blank_lines=count(==(:blank), evidence.line_kinds),
        struct_count=nothing, parsed, sql)
end

"""Return the analyzer language name for one supported source path."""
function source_language(path)
    endswith(path, ".jl") && return "julia"
    endswith(path, ".odin") && return "odin"
    endswith(path, ".sql") && return "sql"
    splitext(path)[2] in (".hlsl", ".hlsli") && return "hlsl"
    return "markdown"
end

"""Return whether one source file has no syntax diagnostic."""
function source_parsed(path, language, diagnostics)
    language in ("sql", "hlsl") && return false
    syntax_rule = language == "julia" ? "JULIA-SYNTAX" :
        language == "odin" ? "ODIN-SYNTAX" : nothing
    syntax_rule === nothing && return true
    return !any(item -> item.path == path && item.rule_id == syntax_rule, diagnostics)
end

"""Classify physical source lines as blank, comment, or code."""
function file_line_counts(
    path, source, lines, content_lines, physical_lines, language, parsed;
    julia_documentation_lines=nothing)
    blank_lines = count(line -> isempty(strip(line)), content_lines)
    comment_line_numbers = source_comment_lines(path, lines)
    language == "julia" && parsed && union!(
        comment_line_numbers,
        julia_documentation_lines === nothing ?
            JuliaEngine.documentation_comment_lines(source) : julia_documentation_lines)
    comment_lines = count(
        line_number -> line_number in comment_line_numbers,
        1:physical_lines)
    return SourceLineCounts(
        blank_lines,
        comment_lines,
        physical_lines - blank_lines - comment_lines)
end

"""Resolve configured exclusions that apply to an analysis root."""
function exclusions_for_root(root::String, configured_excludes::Vector{String})
    absolute_root = abspath(root)
    excludes = String[]
    for excluded in configured_excludes
        parts = splitpath(normpath(excluded))
        tail = parts[2:end]
        relative = !isempty(parts) && first(parts) == basename(absolute_root) ?
            (isempty(tail) ? "." : joinpath(tail...)) : normpath(excluded)
        push!(excludes, relative)
    end
    return excludes
end

"""Count discovered source files by supported language."""
function count_files_by_language(files::Vector{String})
    counts = Dict("julia" => 0, "odin" => 0, "markdown" => 0, "sql" => 0, "hlsl" => 0)
    for path in files
        language = source_language(path)
        counts[language] += 1
    end
    return counts
end

"""Summarize rule applicability, execution status, and finding counts."""
function summarize_rule_runs(
    configuration,
    files_by_language,
    diagnostics,
    ignored_counts,
    engines,
    call_roots=CallRoot[];
    odin_allocation_files=files_by_language["odin"])
    engine_statuses = Dict(engine.name => engine.status for engine in engines)
    summaries = RuleRunSummary[]
    for rule_id in sort!(collect(keys(configuration.rules)))
        setting = configuration.rules[rule_id]
        definition = configuration.rule_registry[rule_id]
        files_checked = rule_files_checked(
            rule_id, definition, configuration, files_by_language, call_roots;
            odin_allocation_files)
        owner = get(configuration.extension_rule_owners, rule_id, nothing)
        status = rule_run_status(
            setting, definition, engine_statuses, files_checked, owner)
        visible = count(item -> item.rule_id == rule_id, diagnostics)
        findings = visible + get(ignored_counts, rule_id, 0)
        push!(summaries, RuleRunSummary(
            rule_id,
            setting.response,
            status,
            status == "evaluated" ? files_checked : 0,
            findings))
    end
    return summaries
end

"""Return the number of files or configured targets applicable to one rule."""
function rule_files_checked(
    rule_id, definition, configuration, files_by_language, call_roots;
    odin_allocation_files=files_by_language["odin"])
    rule_is_not_applicable(rule_id, configuration, call_roots) && return 0
    rule_id == "ODIN-BUILD-FAILED" && return length(configuration.odin_build.targets)
    startswith(rule_id, "JULIA-JET-") && return length(configuration.jet.entry_points)
    startswith(rule_id, "ODIN-ALLOCATION-") && return odin_allocation_files
    return definition.language == "common" ?
        sum(values(files_by_language)) : files_by_language[definition.language]
end

"""Return whether configuration disables the analysis required by one rule."""
function rule_is_not_applicable(rule_id, configuration, call_roots)
    startswith(rule_id, "ARCHITECTURE-") &&
        return isempty(configuration.architecture.layers)
    rule_id in ("DUPLICATE-CODE-POLICY-DRIFT", "JULIA-DUPLICATE-CODE",
        "ODIN-DUPLICATE-CODE") && return !configuration.duplicate_code.enabled
    rule_id == "JULIA-UNREACHABLE-FUNCTION" &&
        return !any(root -> root.language == "julia", call_roots)
    rule_id == "ODIN-UNREACHABLE-PROCEDURE" &&
        return !any(root -> root.language == "odin", call_roots)
    return false
end

"""Return the execution status for one configured analysis rule."""
function rule_run_status(
    setting,
    definition,
    engine_statuses,
    files_checked,
    extension_owner=nothing)
    setting.enabled || return "disabled"
    files_checked == 0 && return "not-applicable"
    engine_name = rule_engine_name(setting.rule_id, definition, extension_owner)
    engine_status = get(engine_statuses, engine_name, "failed")
    engine_status in ("failed", "incomplete") && return "failed"
    engine_status == "not-applicable" && return "not-applicable"
    return "evaluated"
end

"""Return the engine responsible for evaluating one rule."""
function rule_engine_name(rule_id, definition, extension_owner)
    extension_owner !== nothing && return "extension:$extension_owner"
    definition.language == "sql" && return "sql-rule:$rule_id"
    startswith(rule_id, "ARCHITECTURE-") && return "architecture"
    rule_id in ("CALL-GRAPH-UNRESOLVED-EDGE",
        "JULIA-UNREACHABLE-FUNCTION", "ODIN-UNREACHABLE-PROCEDURE") &&
        return "call-graph"
    rule_id in ("DUPLICATE-CODE-POLICY-DRIFT",
        "JULIA-DUPLICATE-CODE", "ODIN-DUPLICATE-CODE") && return "duplicate-code"
    rule_id == "ODIN-BUILD-FAILED" && return "odin-build"
    startswith(rule_id, "JULIA-JET-") && return "jet"
    return definition.language == "common" ? "common" : definition.language
end

# Cache the command specializations without running native checks during package loading.
if ccall(:jl_generating_output, Cint, ()) != 0
    precompile(main, (Vector{String},))
    precompile(Tuple{
        typeof(Core.kwcall),
        NamedTuple{(:configuration,), Tuple{EffectiveSettings}},
        typeof(check_repository),
        String})
    precompile(Tuple{
        typeof(Core.kwcall),
        NamedTuple{(:color, :warning_limit, :report_limit), Tuple{Symbol, Int, Int}},
        typeof(write_report),
        IOStream,
        AnalysisReport,
        String})
end

end