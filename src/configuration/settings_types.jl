@enum FindingResponse begin
    Ignore = 0
    Report = 1
    Warn = 2
    Fail = 3
end

@enum AnalysisPhase begin
    AfterDiscovery
    AfterLanguageAnalysis
    AfterRepositoryAnalysis
end

abstract type AnalysisExtension end

struct RuleDefinition
    rule_id::String
    language::String
    standards_reference::String
    capability::String
    confidence::String
    default_activation::String
    immutable_activation::Bool
end

struct RuleSetting
    rule_id::String
    enabled::Bool
    response::FindingResponse
end

struct AnalysisThresholds
    line_warning::Int
    line_discouraged::Int
    line_hard::Int
    executable_lines_review::Int
    executable_lines_maximum::Int
    parameters_maximum::Int
    cyclomatic_warning::Int
    cyclomatic_error::Int
    cognitive_maximum::Int
end

struct ScanProfile
    name::Symbol
    enforcement_excludes::Vector{String}
end

struct ReviewedDiagnosticPolicy
    id::String
    rule_id::String
    path::String
    subject::String
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct an exact reviewed-diagnostic policy with bounded match defaults."""
function ReviewedDiagnosticPolicy(
    id::String,
    rule_id::String,
    path::String,
    subject::String,
    reason::String;
    response::FindingResponse=Ignore,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedDiagnosticPolicy(
        id, rule_id, path, subject, response,
        minimum_matches, maximum_matches, reason)
end

struct ReviewedInitializerPolicy
    id::String
    package::String
    declaration::String
    response::FindingResponse
    reason::String
end

struct ReportSettings
    color::Symbol
    warning_limit::Int
    report_limit::Int
    staging_maximum_response::FindingResponse
    reviewed_diagnostics::Vector{ReviewedDiagnosticPolicy}
    reviewed_initializer_types::Vector{ReviewedInitializerPolicy}
end

"""Construct report settings with normal enforcement for staging paths."""
function ReportSettings(
    color::Symbol,
    warning_limit::Int,
    report_limit::Int;
    staging_maximum_response::FindingResponse=Fail,
    reviewed_diagnostics::Vector{ReviewedDiagnosticPolicy}=
        ReviewedDiagnosticPolicy[],
    reviewed_initializer_types::Vector{ReviewedInitializerPolicy}=
        ReviewedInitializerPolicy[])
    return ReportSettings(
        color, warning_limit, report_limit, staging_maximum_response,
        reviewed_diagnostics, reviewed_initializer_types)
end

struct NamingConvention
    language::Symbol
    kind::Symbol
    casing::Symbol
    allow_leading_underscore::Bool
    allow_trailing_bang::Bool
    allow_constructor_names::Bool
    ignored_names::Vector{String}
    ignored_patterns::Vector{Regex}
end

struct ReviewedNamingPolicy
    id::String
    path::String
    language::Symbol
    kind::Symbol
    name::String
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct a reviewed naming policy with bounded match defaults."""
function ReviewedNamingPolicy(
    id::String,
    path::String,
    language::Symbol,
    kind::Symbol,
    name::String,
    reason::String;
    response::FindingResponse=Report,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedNamingPolicy(
        id,
        path,
        language,
        kind,
        name,
        response,
        minimum_matches,
        maximum_matches,
        reason)
end

"""Construct one configurable identifier naming convention."""
function NamingConvention(
    language::Symbol,
    kind::Symbol,
    casing::Symbol;
    allow_leading_underscore::Bool=false,
    allow_trailing_bang::Bool=false,
    allow_constructor_names::Bool=false,
    ignored_names::Vector{String}=String[],
    ignored_patterns::Vector{Regex}=Regex[])
    return NamingConvention(
        language,
        kind,
        casing,
        allow_leading_underscore,
        allow_trailing_bang,
        allow_constructor_names,
        ignored_names,
        ignored_patterns)
end

struct NamingSettings
    conventions::Vector{NamingConvention}
    reviewed_policies::Vector{ReviewedNamingPolicy}
end

struct JetEntryPoint
    id::String
    path::String
    callable::Function
    argument_types::Tuple
end

struct JetSettings
    entry_points::Vector{JetEntryPoint}
end

"""One callable entered from outside its own language's call graph.

Cross-language bridges call by symbol name at runtime, so no parser-visible edge
reaches the callable and the call graph alone reports its whole subtree as
unreachable."""
struct CallRootEntryPoint
    id::String
    language::Symbol
    name::String
    path::Union{Nothing, String}
    reason::String
end

"""Construct a name-qualified call root without a source-path selector."""
function CallRootEntryPoint(
    id::String, language::Symbol, name::String, reason::String)
    return CallRootEntryPoint(id, language, name, nothing, reason)
end

struct ReviewedImportPolicy
    id::String
    path::String
    language::Symbol
    binding::String
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct a reviewed import policy with one expected exact match."""
function ReviewedImportPolicy(
    id::String,
    path::String,
    language::Symbol,
    binding::String,
    reason::String;
    response::FindingResponse=Report,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedImportPolicy(
        id, path, language, binding, response,
        minimum_matches, maximum_matches, reason)
end

struct CallRootSettings
    entry_points::Vector{CallRootEntryPoint}
    reviewed_imports::Vector{ReviewedImportPolicy}
end

"""Construct call-root settings without reviewed import policies."""
CallRootSettings(entry_points) =
    CallRootSettings(entry_points, ReviewedImportPolicy[])

"""Return no configured cross-language call roots."""
default_call_root_settings() = CallRootSettings(CallRootEntryPoint[])

struct OdinBuildTarget
    id::String
    input::String
    output_name::String
    flags::Vector{String}
    include_julia_linker_flags::Bool
end

"""Construct an analytical Odin build target that omits Julia linker flags by default."""
function OdinBuildTarget(
    id::String,
    input::String,
    output_name::String,
    flags::Vector{String};
    include_julia_linker_flags::Bool=false)
    return OdinBuildTarget(id, input, output_name, flags, include_julia_linker_flags)
end

struct OdinBuildSettings
    targets::Vector{OdinBuildTarget}
end

struct ReturnTupleSettings
    julia_maximum::Int
    odin_maximum::Int
end

"""Return the default maximum of two tuple elements for both languages."""
default_return_tuple_settings() = ReturnTupleSettings(2, 2)

struct ParameterCountSettings
    julia_maximum::Int
    odin_warning::Int
    odin_maximum::Int
end

"""Return the default language-specific parameter count thresholds."""
default_parameter_count_settings() = ParameterCountSettings(8, 5, 8)

struct ResponseThresholds
    report::Int
    warn::Int
    fail::Int
end

struct ReviewedComplexity
    id::String
    path::String
    language::Symbol
    function_name::String
    metric::Symbol
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct a reviewed function metric policy with bounded match defaults."""
function ReviewedComplexity(
    id::String,
    path::String,
    language::Symbol,
    function_name::String,
    metric::Symbol,
    reason::String;
    response::FindingResponse=Report,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedComplexity(
        id,
        path,
        language,
        function_name,
        metric,
        response,
        minimum_matches,
        maximum_matches,
        reason)
end

struct FunctionMetricSettings
    julia_lines::ResponseThresholds
    odin_lines::ResponseThresholds
    julia_cyclomatic::ResponseThresholds
    odin_cyclomatic::ResponseThresholds
    reviewed::Vector{ReviewedComplexity}
    odin_line_count_mode::Symbol
    odin_flat_switch_enabled::Bool
    odin_flat_switch_max_outside_lines::Int
end

"""Construct metric policy with ordinary or initializer-reduced Odin enforcement."""
function FunctionMetricSettings(
    julia_lines, odin_lines, julia_cyclomatic, odin_cyclomatic,
    reviewed=ReviewedComplexity[];
    odin_line_count_mode::Symbol=:physical,
    odin_flat_switch_enabled::Bool=false,
    odin_flat_switch_max_outside_lines::Int=6)
    return FunctionMetricSettings(
        julia_lines,
        odin_lines,
        julia_cyclomatic,
        odin_cyclomatic,
        reviewed,
        odin_line_count_mode,
        odin_flat_switch_enabled,
        odin_flat_switch_max_outside_lines)
end

"""Preserve positional settings construction before flat-switch policy existed."""
FunctionMetricSettings(julia_lines, odin_lines, julia_cyclomatic, odin_cyclomatic,
    reviewed, odin_line_count_mode::Symbol) = FunctionMetricSettings(
        julia_lines, odin_lines, julia_cyclomatic, odin_cyclomatic, reviewed;
        odin_line_count_mode)

"""Return conservative function metric tiers with established review triggers."""
function default_function_metric_settings()
    return FunctionMetricSettings(
        ResponseThresholds(35, 45, 65),
        ResponseThresholds(35, 45, 65),
        ResponseThresholds(10, 13, 16),
        ResponseThresholds(10, 15, 18))
end

"""Return no analytical Odin builds for compatibility with unconfigured consumers."""
default_odin_build_settings() = OdinBuildSettings(OdinBuildTarget[])

"""Return the analyzer CLI as the package's default JET call root."""
function default_jet_settings()
    return JetSettings([
        JetEntryPoint(
            "analyzer-cli",
            "src/OdinJuliaAnalysis.jl",
            main,
            (Vector{String},)),
    ])
end

"""Construct naming settings without reviewed policy exceptions."""
NamingSettings(conventions::Vector{NamingConvention}) =
    NamingSettings(conventions, ReviewedNamingPolicy[])

"""Return the package's default Julia and Odin naming conventions."""
function default_naming_settings()
    return NamingSettings([
        NamingConvention(:julia, :module, :camel_case),
        NamingConvention(:julia, :type, :camel_case),
        NamingConvention(
            :julia,
            :function,
            :snake_case;
            allow_leading_underscore=true,
            allow_trailing_bang=true),
        NamingConvention(:julia, :constant, :camel_or_screaming),
        NamingConvention(
            :julia,
            :parameter,
            :snake_case;
            allow_leading_underscore=true),
        NamingConvention(
            :julia,
            :variable,
            :snake_case;
            allow_leading_underscore=true),
        NamingConvention(
            :julia,
            :field,
            :snake_case;
            allow_leading_underscore=true),
        NamingConvention(:odin, :import, :snake_case),
        NamingConvention(:odin, :type, :ada_case),
        NamingConvention(:odin, :enum_value, :ada_case),
        NamingConvention(:odin, :procedure, :snake_case),
        NamingConvention(:odin, :constant, :screaming_snake_case),
        NamingConvention(:odin, :parameter, :snake_case),
        NamingConvention(:odin, :variable, :snake_case),
        NamingConvention(:odin, :field, :snake_case),
    ])
end

struct KnownAllocatingProcedure
    subject::String
    operation::String
    certainty::Symbol
end

struct AllocatorSourcePattern
    source::String
    category::Symbol
end

"""Override one allocation category's response for matching filenames."""
struct AllocationResponseOverride
    filename_pattern::Regex
    category::Symbol
    response::FindingResponse
end

struct ReviewedAllocationPolicy
    id::String
    path::String
    procedure::String
    category::Symbol
    operation::Union{Nothing, String}
    target::Union{Nothing, String}
    allocator_source::Union{Nothing, String}
    certainty::Union{Nothing, Symbol}
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct a reviewed allocation policy with bounded match defaults."""
function ReviewedAllocationPolicy(
    id::String,
    path::String,
    procedure::String,
    category::Symbol,
    reason::String;
    operation::Union{Nothing, String}=nothing,
    target::Union{Nothing, String}=nothing,
    allocator_source::Union{Nothing, String}=nothing,
    certainty::Union{Nothing, Symbol}=nothing,
    response::FindingResponse=Report,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedAllocationPolicy(
        id,
        path,
        procedure,
        category,
        operation,
        target,
        allocator_source,
        certainty,
        response,
        minimum_matches,
        maximum_matches,
        reason)
end

struct AllocationSettings
    known_procedures::Vector{KnownAllocatingProcedure}
    source_patterns::Vector{AllocatorSourcePattern}
    response_overrides::Vector{AllocationResponseOverride}
    reviewed_policies::Vector{ReviewedAllocationPolicy}
end

"""Construct allocation settings without filename response overrides."""
function AllocationSettings(known_procedures, source_patterns, reviewed_policies)
    return AllocationSettings(
        known_procedures,
        source_patterns,
        AllocationResponseOverride[],
        reviewed_policies)
end

struct ArchitectureLayer
    name::String
    paths::Vector{String}
end

struct ArchitectureDependency
    source::String
    target::String
end

struct ArchitectureSettings
    layers::Vector{ArchitectureLayer}
    allowed_dependencies::Vector{ArchitectureDependency}
end

struct ReviewedClonePolicy
    id::String
    language::Symbol
    fingerprint::String
    response::FindingResponse
    minimum_matches::Int
    maximum_matches::Int
    reason::String
end

"""Construct an exact-clone review policy with bounded match defaults."""
function ReviewedClonePolicy(
    id::String,
    language::Symbol,
    fingerprint::String,
    reason::String;
    response::FindingResponse=Report,
    minimum_matches::Int=1,
    maximum_matches::Int=1)
    return ReviewedClonePolicy(
        id,
        language,
        fingerprint,
        response,
        minimum_matches,
        maximum_matches,
        reason)
end

struct DuplicateCodeSettings
    enabled::Bool
    minimum_tokens::Int
    minimum_executable_lines::Int
    minimum_occurrences::Int
    excluded_paths::Vector{String}
    reviewed_policies::Vector{ReviewedClonePolicy}
end

"""Return duplicate-code analysis disabled for compatibility and opt-in rollout."""
default_duplicate_code_settings() = DuplicateCodeSettings(
    false, 40, 6, 2, String[], ReviewedClonePolicy[])

struct ResourceLifetimeContract
    id::String
    category::Symbol
    operation::Union{Nothing, String}
    allocator_source::Union{Nothing, String}
    ownership::Symbol
    lifetime::Symbol
    release_operation::Union{Nothing, String}
    allows_escape::Bool
    reason::String
end

"""Construct a configured ownership and lifetime contract."""
function ResourceLifetimeContract(
    id::String,
    category::Symbol,
    ownership::Symbol,
    lifetime::Symbol,
    reason::String;
    operation::Union{Nothing, String}=nothing,
    allocator_source::Union{Nothing, String}=nothing,
    release_operation::Union{Nothing, String}=nothing,
    allows_escape::Bool=false)
    return ResourceLifetimeContract(
        id,
        category,
        operation,
        allocator_source,
        ownership,
        lifetime,
        release_operation,
        allows_escape,
        reason)
end

struct ResourceLifetimeSettings
    enabled::Bool
    contracts::Vector{ResourceLifetimeContract}
end

"""Return resource lifetime analysis disabled for opt-in rollout."""
default_resource_lifetime_settings() = ResourceLifetimeSettings(
    false, ResourceLifetimeContract[])

struct SecurityCallContract
    id::String
    language::Symbol
    declaration::String
    category::Symbol
    reason::String
end

struct SecuritySettings
    enabled::Bool
    sources::Vector{SecurityCallContract}
    sinks::Vector{SecurityCallContract}
    sanitizers::Vector{SecurityCallContract}
end

"""Return conservative security boundary analysis disabled by default."""
default_security_settings() = SecuritySettings(
    false,
    SecurityCallContract[],
    SecurityCallContract[],
    SecurityCallContract[])

struct CoverageSettings
    enabled::Bool
    tracefiles::Vector{String}
    high_risk_limit::Int
end

"""Return runtime coverage correlation disabled by default."""
default_coverage_settings() = CoverageSettings(false, String[], 20)

struct DocumentationSettings
    julia_template::Regex
    odin_template::Regex
end

"""Require nonempty Julia docstrings and Odin doc comments by default."""
default_documentation_settings() = DocumentationSettings(r"\S", r"\S")

"""Describe unrestricted horizontal whitespace or an exact ASCII-space count."""
struct HorizontalSpacing
    exact_spaces::Union{Nothing, Int}
    function HorizontalSpacing(exact_spaces::Union{Nothing, Integer})
        exact_spaces isa Bool && throw(ArgumentError(
            "spacing count must be an integer count, not Bool"))
        exact_spaces === nothing || exact_spaces >= 0 || throw(ArgumentError(
            "spacing count cannot be negative"))
        exact_spaces === nothing || exact_spaces <= typemax(Int) ||
            throw(ArgumentError("spacing count exceeds the supported range"))
        return new(exact_spaces === nothing ? nothing : Int(exact_spaces))
    end
end

"""Reject spacing values other than nonnegative integer counts or `nothing`."""
HorizontalSpacing(value) = throw(ArgumentError(
    "spacing count must be a nonnegative integer or nothing"))

"""Configure exact or unrestricted spacing independently on both sides."""
struct SeparatorSpacing
    before::HorizontalSpacing
    after::HorizontalSpacing
end

"""Configure the four independent Odin separator-spacing policies."""
struct OdinSpacingSettings
    declaration_colon::SeparatorSpacing
    equals::SeparatorSpacing
    inferred_declaration::SeparatorSpacing
    constant_declaration::SeparatorSpacing
end

"""Return Odin spacing policies with the repository's established binding style."""
function default_odin_spacing_settings()
    return OdinSpacingSettings(
        SeparatorSpacing(HorizontalSpacing(0), HorizontalSpacing(1)),
        SeparatorSpacing(HorizontalSpacing(1), HorizontalSpacing(1)),
        SeparatorSpacing(HorizontalSpacing(1), HorizontalSpacing(1)),
        SeparatorSpacing(HorizontalSpacing(1), HorizontalSpacing(1)))
end

struct AnalysisSettings
    profile::Symbol
    failure_threshold::FindingResponse
    thresholds::AnalysisThresholds
    profiles::Vector{ScanProfile}
    rules::Vector{RuleSetting}
    naming::NamingSettings
    jet::JetSettings
    odin_build::OdinBuildSettings
    return_tuples::ReturnTupleSettings
    parameter_counts::ParameterCountSettings
    function_metrics::FunctionMetricSettings
    architecture::ArchitectureSettings
    allocations::AllocationSettings
    report::ReportSettings
    extensions::Vector{AnalysisExtension}
    duplicate_code::DuplicateCodeSettings
    resource_lifetime::ResourceLifetimeSettings
    security::SecuritySettings
    coverage::CoverageSettings
    documentation::DocumentationSettings
    call_roots::CallRootSettings
    odin_spacing::OdinSpacingSettings
    sqlite_validation::SQLiteValidationSettings
end

struct EffectiveSettings
    profile::Symbol
    failure_threshold::FindingResponse
    thresholds::AnalysisThresholds
    enforcement_excludes::Vector{String}
    rules::Dict{String, RuleSetting}
    naming::NamingSettings
    jet::JetSettings
    odin_build::OdinBuildSettings
    return_tuples::ReturnTupleSettings
    parameter_counts::ParameterCountSettings
    function_metrics::FunctionMetricSettings
    architecture::ArchitectureSettings
    allocations::AllocationSettings
    report::ReportSettings
    extensions::Vector{AnalysisExtension}
    rule_registry::Dict{String, RuleDefinition}
    extension_rule_owners::Dict{String, String}
    duplicate_code::DuplicateCodeSettings
    resource_lifetime::ResourceLifetimeSettings
    security::SecuritySettings
    coverage::CoverageSettings
    documentation::DocumentationSettings
    call_roots::CallRootSettings
    odin_spacing::OdinSpacingSettings
    sqlite_validation::SQLiteValidationSettings
end

"""Construct settings from the pre-naming API using package naming defaults."""
function AnalysisSettings(
    profile,
    failure_threshold,
    thresholds,
    profiles,
    rules,
    allocations,
    report)
    return AnalysisSettings(
        profile,
        failure_threshold,
        thresholds,
        profiles,
        rules,
        default_naming_settings(),
        default_jet_settings(),
        default_odin_build_settings(),
        default_return_tuple_settings(),
        default_parameter_count_settings(),
        default_function_metric_settings(),
        default_architecture_settings(),
        allocations,
        report,
        AnalysisExtension[],
        default_duplicate_code_settings(),
        default_resource_lifetime_settings(),
        default_security_settings(),
        default_coverage_settings(),
        default_documentation_settings(),
        default_call_root_settings())
end

"""Construct settings from the pre-entry-point API using default JET settings."""
function AnalysisSettings(
    profile,
    failure_threshold,
    thresholds,
    profiles,
    rules,
    naming,
    allocations,
    report)
    return AnalysisSettings(
    profile,
    failure_threshold,
    thresholds,
    profiles,
    rules,
    naming,
    default_jet_settings(),
    default_odin_build_settings(),
    default_return_tuple_settings(),
    default_parameter_count_settings(),
    default_function_metric_settings(),
    default_architecture_settings(),
    allocations,
    report,
    AnalysisExtension[],
    default_duplicate_code_settings(),
    default_resource_lifetime_settings(),
    default_security_settings(),
    default_coverage_settings(),
    default_documentation_settings(),
    default_call_root_settings())
end

struct CompatibilitySettingsTail
    odin_build
    return_tuples
    parameter_counts
    function_metrics
    architecture
    allocations
    report
    extensions
    duplicate_code
    resource_lifetime
    security
    coverage
    documentation
    spacing
end

struct CompatibilityMetricTail
    odin_build
    return_tuples
    parameter_counts
    function_metrics
end

struct CompatibilityAnalysisTail
    duplicate_code
    resource_lifetime
    security
    coverage
    documentation
end

"""Decode the extension list from either compatible settings layout."""
function compatibility_extensions(trailing, has_architecture)
    index = has_architecture ? 8 : 7
    return length(trailing) >= index ? trailing[index] : AnalysisExtension[]
end

"""Decode documentation settings added after runtime coverage."""
function compatibility_documentation(trailing, index)
    return length(trailing) >= index ?
        trailing[index] : default_documentation_settings()
end

"""Return one compatible positional field or its current default."""
function compatibility_setting(trailing, minimum_length, index, default)
    return length(trailing) >= minimum_length ? trailing[index] : default
end

"""Decode metric settings added across historical constructor layouts."""
function compatibility_metric_tail(trailing)
    return CompatibilityMetricTail(
        compatibility_setting(trailing, 3, 1, default_odin_build_settings()),
        compatibility_setting(trailing, 4, 2, default_return_tuple_settings()),
        compatibility_setting(trailing, 5, 3, default_parameter_count_settings()),
        compatibility_setting(trailing, 6, 4, default_function_metric_settings()))
end

"""Decode analysis settings appended after extensions."""
function compatibility_analysis_tail(trailing, duplicate_code_index)
    lifetime_index = duplicate_code_index + 1
    security_index = lifetime_index + 1
    coverage_index = security_index + 1
    return CompatibilityAnalysisTail(
        compatibility_setting(trailing, duplicate_code_index,
            duplicate_code_index, default_duplicate_code_settings()),
        compatibility_setting(trailing, lifetime_index,
            lifetime_index, default_resource_lifetime_settings()),
        compatibility_setting(trailing, security_index,
            security_index, default_security_settings()),
        compatibility_setting(trailing, coverage_index,
            coverage_index, default_coverage_settings()),
        compatibility_documentation(trailing, coverage_index + 1))
end

"""Decode settings fields added across compatibility constructor versions."""
function compatibility_settings_tail(trailing)
    metrics = compatibility_metric_tail(trailing)
    has_architecture = length(trailing) >= 7 && trailing[5] isa ArchitectureSettings
    architecture = has_architecture ? trailing[5] : default_architecture_settings()
    duplicate_code_index = has_architecture ? 9 : 8
    analysis = compatibility_analysis_tail(trailing, duplicate_code_index)
    extensions = compatibility_extensions(trailing, has_architecture)
    policy_end = has_architecture ? 7 : min(length(trailing), 6)
    allocations, report = trailing[(policy_end - 1):policy_end]
    return CompatibilitySettingsTail(
        metrics.odin_build,
        metrics.return_tuples,
        metrics.parameter_counts,
        metrics.function_metrics,
        architecture,
        allocations,
        report,
        extensions,
        analysis.duplicate_code,
        analysis.resource_lifetime,
        analysis.security,
        analysis.coverage,
        analysis.documentation,
        default_odin_spacing_settings())
end

"""Construct settings from APIs predating build, tuple, or parameter policies."""
function AnalysisSettings(
    profile,
    failure_threshold,
    thresholds,
    profiles,
    rules,
    naming,
    jet,
    trailing...)
    has_sqlite = !isempty(trailing) && last(trailing) isa SQLiteValidationSettings
    sqlite = has_sqlite ? last(trailing) : default_sqlite_validation_settings()
    trailing = has_sqlite ? trailing[1:(end - 1)] : trailing
    has_spacing = !isempty(trailing) && last(trailing) isa OdinSpacingSettings
    spacing = has_spacing ? last(trailing) : default_odin_spacing_settings()
    layout = has_spacing ? trailing[1:(end - 1)] : trailing
    length(layout) in 2:14 || throw(MethodError(
        AnalysisSettings,
        (profile, failure_threshold, thresholds, profiles, rules, naming, jet,
            trailing...)))
    tail = compatibility_settings_tail(layout)
    return AnalysisSettings(
    profile,
    failure_threshold,
    thresholds,
    profiles,
    rules,
    naming,
    jet,
    tail.odin_build,
    tail.return_tuples,
    tail.parameter_counts,
    tail.function_metrics,
    tail.architecture,
    tail.allocations,
    tail.report,
    tail.extensions,
    tail.duplicate_code,
    tail.resource_lifetime,
    tail.security,
    tail.coverage,
    tail.documentation,
    length(layout) == 14 ? layout[14] : default_call_root_settings(),
    spacing,
    sqlite)
end

"""Construct effective settings from APIs predating tuple or parameter policies."""
function EffectiveSettings(
    profile,
    failure_threshold,
    thresholds,
    enforcement_excludes,
    rules,
    naming,
    jet,
    trailing...)
    has_sqlite = !isempty(trailing) && last(trailing) isa SQLiteValidationSettings
    sqlite = has_sqlite ? last(trailing) : default_sqlite_validation_settings()
    trailing = has_sqlite ? trailing[1:(end - 1)] : trailing
    has_spacing = !isempty(trailing) && last(trailing) isa OdinSpacingSettings
    spacing = has_spacing ? last(trailing) : default_odin_spacing_settings()
    layout = has_spacing ? trailing[1:(end - 1)] : trailing
    length(layout) in 3:6 || length(layout) in (10, 14, 15, 16) ||
        throw(MethodError(
        EffectiveSettings,
        (profile, failure_threshold, thresholds, enforcement_excludes, rules,
            naming, jet, trailing...)))
    prefix = (profile, failure_threshold, thresholds, enforcement_excludes,
        rules, naming, jet)
    return length(layout) <= 6 ?
        legacy_effective_settings(prefix, layout, spacing, sqlite) :
        extended_effective_settings(prefix, layout, spacing, sqlite)
end

"""Construct effective settings from the shortest historical layouts."""
function legacy_effective_settings(prefix, trailing, spacing, sqlite)
    odin_build = trailing[1]
    return_tuples = length(trailing) in (4, 6) ? trailing[2] :
        default_return_tuple_settings()
    parameter_counts = length(trailing) in (5, 6) ? trailing[3] :
        default_parameter_count_settings()
    function_metrics = length(trailing) == 6 ? trailing[4] :
        default_function_metric_settings()
    allocations, report = trailing[end - 1:end]
    return EffectiveSettings(prefix..., odin_build, return_tuples,
        parameter_counts, function_metrics,
        default_architecture_settings(),
        allocations, report, AnalysisExtension[], copy(RULE_REGISTRY),
        Dict{String, String}(),
        default_duplicate_code_settings(),
        default_resource_lifetime_settings(),
        default_security_settings(),
        default_coverage_settings(),
        default_documentation_settings(),
        default_call_root_settings(),
        spacing,
        sqlite)
end

"""Construct effective settings from later additive layouts."""
function extended_effective_settings(prefix, trailing, spacing, sqlite)
    defaults = length(trailing) == 10 ? (
        default_duplicate_code_settings(),
        default_resource_lifetime_settings(),
        default_security_settings(),
        default_coverage_settings(),
        default_documentation_settings(),
        default_call_root_settings(),
        spacing) : length(trailing) == 14 ? (
            default_documentation_settings(),
            default_call_root_settings(),
            spacing) : length(trailing) == 15 ? (
                default_call_root_settings(),
                spacing) : length(trailing) == 16 ? (spacing,) :
                (default_call_root_settings(), spacing)
    return EffectiveSettings(prefix..., trailing..., defaults..., sqlite)
end
