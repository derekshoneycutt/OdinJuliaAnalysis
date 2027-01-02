const INITIALIZER_LAYOUT_RULE = "ODIN-NAMED-INITIALIZER-LAYOUT"
const POSITIONAL_STRUCT_RULE = "ODIN-STRUCT-INITIALIZER-NAMED-FIELDS"

"""Analyze a statement inside an ordinary indented procedure fixture."""
function initializer_fixture(root, body;
    newline="\n", configuration=OdinJuliaAnalysis.load_settings())
    path = joinpath(root, "initializer_test.odin")
    indented = join(("    " * line for line in split(body, '\n')), '\n')
    source = "package fixture\n// Exercise initializer policy.\nexample :: proc() {\n" *
        indented * "\n}\n"
    write(path, replace(source, "\n" => newline))
    analysis = OdinJuliaAnalysis.OdinEngine.analyze(root, [path], configuration)
    @test !any(item -> item.rule_id == "ODIN-SYNTAX", analysis.diagnostics)
    return (; path, analysis, item=only(analysis.functions))
end

@testset "Confirmed-only positional struct initializers" begin
    source = """
    package fixture
    Point :: struct {x, y: int}
    Coordinates :: [2]int
    Alias :: distinct Point
    Other :: Coordinates
    Cycle_A :: Cycle_B
    Cycle_B :: Cycle_A
    when true {
        Conditional :: struct {x, y: int}
    }
    example :: proc() {
        explicit := Point{1, 2}
        typed: Alias = ({1, 2})
        array: Other = {1, 2}
        rows: [2][2]int = {{1, 2}, {3, 4}}
        points: []Point = {{1, 2}, {3, 4}}
        inline := Point{x = 1, y = 2}
        empty := Point{}
        unknown := imported.Point{1, 2}
        cyclic: Cycle_A = {1, 2}
        conditional: Conditional = {1, 2}
        call({1, 2})
    }
    """
    mktempdir() do root
        path = joinpath(root, "main.odin")
        write(path, source)
        settings = OdinJuliaAnalysis.load_settings()
        @test settings.rules[POSITIONAL_STRUCT_RULE].response == Report
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path], settings)
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (4, 5, 4)
        @test (counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result, counts.nested_element,
            counts.named_field, counts.assignment_target) ==
            (1, 1, 0, 0, 2, 0, 0)
        @test sum((counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result,
            counts.nested_element, counts.named_field,
            counts.assignment_target)) == counts.structs
        register = result.initializer_register
        @test register.limit == 16 * 1024 * 1024
        @test 0 < register.high_water <= register.limit
        @test register.declaration_count > 0
        @test register.parameter_count >= 0
        @test register.field_count >= 0
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test length(findings) == counts.structs
        @test all(item -> item.response == Report && item.certainty == "definite",
            findings)
        lines = split(source, '\n')
        @test all(item -> lines[item.line][item.column] == '{', findings)
        @test OdinJuliaAnalysis.analysis_exit_code(findings, [], settings) == 0
        disabled = with_rules(settings, Dict(POSITIONAL_STRUCT_RULE =>
            RuleSetting(POSITIONAL_STRUCT_RULE, false, Fail)))
        without = OdinJuliaAnalysis.OdinEngine.analyze(root, [path], disabled)
        @test !any(item -> item.rule_id == POSITIONAL_STRUCT_RULE, without.diagnostics)
        @test map(item -> item.initializer_reduced_lines, without.functions) ==
            map(item -> item.initializer_reduced_lines, result.functions)
        report = OdinJuliaAnalysis.check_repository(root; configuration=disabled)
        @test only(report.files).positional_initializers.structs == counts.structs
        encoded = JSON.parse(JSON.json(report))
        @test encoded.files[1].positional_initializers.unresolved == 4
        @test encoded.initializer_register.limit == register.limit
    end
end

@testset "Unresolved positional initializer report locations" begin
    base = with_odin_build_targets(with_jet_entries(
        OdinJuliaAnalysis.load_settings(), JetEntryPoint[]), OdinBuildTarget[])
    mktempdir() do root
        path = joinpath(root, "main.odin")
        write(path, """
        package fixture
        example :: proc() {
            first := external.Point{1, 2}
            second := external.Point{3, 4}
        }
        """)
        report = OdinJuliaAnalysis.check_repository(
            root; configuration=base)
        file = only(report.files)
        locations = file.positional_initializers.unresolved_initializers
        @test [(item.line, item.column) for item in locations] == [(3, 28), (4, 29)]
        output = IOBuffer()
        OdinJuliaAnalysis.write_markdown_report(output, report)
        markdown = String(take!(output))
        @test occursin("### Unresolved Initializer Sites", markdown)
        @test occursin(
            "[main.odin:3:28](../../main.odin#L3)", markdown)
        @test occursin(
            "[main.odin:4:29](../../main.odin#L4)", markdown)
    end
end

@testset "Reviewed positional initializer type responses" begin
    mktempdir() do root
        model = joinpath(root, "model")
        other = joinpath(root, "other")
        api = joinpath(root, "api")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, other, api, caller))
        model_source = joinpath(model, "types.odin")
        other_source = joinpath(other, "types.odin")
        api_source = joinpath(api, "types.odin")
        caller_source = joinpath(caller, "main.odin")
        write(model_source, "package model\nPoint :: struct {x, y: int}\n")
        write(other_source, "package other\nPoint :: struct {x, y: int}\n")
        write(api_source, """
        package api
        import data "../model"
        Alias :: data.Point
        use :: proc(value: Alias) {}
        """)
        write(caller_source, """
        package caller
        import api "../api"
        import other "../other"
        example :: proc() {
            api.use({1, 2})
            other_value: other.Point = {3, 4}
        }
        """)
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "fixture-point-report", "model", "Point", Report,
            "The fixture intentionally reviews this compact model value.")
        configured = with_initializer_policies(base, [policy])
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [caller_source, api_source, model_source, other_source], configured)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test count(item -> item.response == Fail, findings) == 1
        @test count(item -> item.response == Report, findings) == 1
        reviewed = only(filter(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings))
        @test reviewed.reviewed_policy_id == policy.id
        @test reviewed.reviewed_policy_reason == policy.reason
        @test OdinJuliaAnalysis.analysis_exit_code([reviewed], [], configured) == 0
        counts = result.positional_initializers["caller/main.odin"]
        @test counts.declared_type == 1
        @test counts.direct_call == 1

        ignored_policy = ReviewedInitializerPolicy(
            "fixture-point-ignore", "model", "Point", Ignore,
            "The fixture intentionally suppresses this model value.")
        ignored = with_initializer_policies(base, [ignored_policy])
        ignored_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [caller_source, api_source, model_source, other_source], ignored)
        ignored_model = only(filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            item.allocation_target == "model", ignored_result.diagnostics))
        @test ignored_model.response == Ignore
        @test sum(item.structs for item in
            values(ignored_result.positional_initializers)) == 2

        disabled = with_rules(configured, Dict(POSITIONAL_STRUCT_RULE =>
            RuleSetting(POSITIONAL_STRUCT_RULE, false, Fail)))
        disabled_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [caller_source, api_source, model_source, other_source], disabled)
        @test !any(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            disabled_result.diagnostics)

        report = OdinJuliaAnalysis.check_repository(
            root; configuration=ignored)
        @test report.initializer_override_counts["Ignore"] == 1
        @test report.initializer_override_counts["Report"] == 0
        reported = OdinJuliaAnalysis.check_repository(
            root; configuration=configured)
        @test reported.initializer_override_counts["Ignore"] == 0
        @test reported.initializer_override_counts["Report"] == 1
    end
end

@testset "Return result type proofs" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        declaration = joinpath(model, "model.odin")
        source = joinpath(caller, "returns.odin")
        write(declaration, "package model\nPoint :: struct {x, y: int}\n")
        write(source, """
        package caller
        import data "../model"
        Alias :: data.Point
        single :: proc() -> Alias {
            return {1, 2}
        }
        mixed_first :: proc() -> (Alias, bool) {
            return {3, 4}, true
        }
        mixed_second :: proc() -> (bool, Alias) {
            return true, {5, 6}
        }
        grouped :: proc() -> (first, second: Alias) {
            return {7, 8}, {9, 10}
        }
        coordinates :: proc() -> ([2]int, bool) {
            return {11, 12}, true
        }
        points :: proc() -> [2]Alias {
            return {{13, 14}, {15, 16}}
        }
        nested :: proc() -> [2]Alias {
            inner :: proc() -> [2]int {
                return {17, 18}
            }
            return {{19, 20}, {21, 22}}
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration])
        counts = result.positional_initializers["caller/returns.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (9, 4, 0)
        @test (counts.return_result, counts.nested_element) == (5, 4)
        @test sum((counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result,
            counts.nested_element, counts.named_field,
            counts.assignment_target)) == counts.structs
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [5, 8, 11, 14, 14, 20, 20, 26, 26]
        @test all(item -> item.allocation_target == "model" &&
            item.subject == "Point", findings)
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "returned-model-point", "model", "Point", Ignore,
            "The return fixture reviews this compact model value.")
        reviewed = with_initializer_policies(base, [policy])
        suppressed = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration], reviewed)
        ignored_findings = filter(
            item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            suppressed.diagnostics)
        @test length(ignored_findings) == 9
        @test all(item -> item.response == Ignore, ignored_findings)
        @test sum(item.structs for item in
            values(suppressed.positional_initializers)) == 9
    end
end

@testset "Ambiguous and independent return findings stay honest" begin
    mktempdir() do root
        path = joinpath(root, "returns.odin")
        write(path, """
        package fixture
        Point :: struct {x, y: int}
        mismatch :: proc() -> (Point, Point, bool) {
            return {1, 2}, pair()
        }
        pair :: proc() -> (Point, bool) {
            return {3, 4}, true
        }
        triple :: proc() -> (Point, Point, bool) {
            return {5, 6}, {7, 8}, true
        }
        """)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (3, 0, 1)
        initializer_findings = filter(
            item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in initializer_findings]) == [7, 10, 10]
        @test counts.return_result == 3
        tuple_findings = filter(
            item -> item.rule_id == "ODIN-RETURN-TUPLE",
            result.diagnostics)
        @test length(tuple_findings) == 2
        @test Set([item.subject for item in tuple_findings]) ==
            Set(["mismatch", "triple"])
    end
end

@testset "Direct named struct fields prove nested initializer types" begin
    mktempdir() do root
        model = joinpath(root, "model")
        decoy = joinpath(root, "decoy")
        api = joinpath(root, "api")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, decoy, api, caller))
        model_source = joinpath(model, "model.odin")
        decoy_source = joinpath(decoy, "decoy.odin")
        api_source = joinpath(api, "api.odin")
        source = joinpath(caller, "fields.odin")
        write(model_source, """
        package model
        Point :: struct {x, y: int}
        """)
        write(decoy_source, """
        package decoy
        Point :: struct {x, y: int}
        """)
        write(api_source, """
        package api
        import shape "../model"
        Embedded :: struct {inner: shape.Point}
        Action :: enum {One}
        Container :: struct {
            bounds, alternate: shape.Point,
            points: [2]shape.Point,
            values: [2]int,
            actions: bit_set[Action],
            using embedded: Embedded,
        }
        """)
        write(source, """
        package caller
        import api "../api"
        import model "../model"
        import shape "../decoy"
        example :: proc() {
            value: api.Container = {
                bounds = {1, 2},
                points = {{3, 4}, {5, 6}},
                values = {7, 8},
                actions = {.One},
                embedded = {},
            }
            rows: [1]api.Container = {{
                bounds = {11, 12},
                points = {{13, 14}, {15, 16}},
            }}
            inline: struct {point: shape.Point} = {
                point = {17, 18},
            }
            named: api.Container = {
                bounds = model.Point{x = 1, y = 2},
            }
            _ = value
            _ = rows
            _ = inline
            _ = named
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, api_source, model_source, decoy_source])
        counts = result.positional_initializers["caller/fields.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (7, 5, 0)
        @test (counts.nested_element, counts.named_field) == (4, 3)
        @test sum((counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result,
            counts.nested_element, counts.named_field,
            counts.assignment_target)) == counts.structs
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [7, 8, 8, 14, 15, 15, 18]
        @test all(item -> item.allocation_target == "model" &&
            item.subject == "Point", findings[1:6])
        @test findings[7].allocation_target == "decoy"
        @test findings[7].subject == "Point"
        @test result.initializer_register.field_count >= 6
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "nested-model-point", "model", "Point", Ignore,
            "The field fixture reviews this compact model value.")
        reviewed = with_initializer_policies(base, [policy])
        suppressed = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, api_source, model_source, decoy_source], reviewed)
        suppressed_findings = filter(
            item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            suppressed.diagnostics)
        @test count(item -> item.response == Ignore, suppressed_findings) == 6
        @test all(item -> item.response == Fail, suppressed_findings[7:end])
        promoted = joinpath(caller, "promoted.odin")
        write(promoted, """
        package caller
        import api "../api"
        example :: proc() {
            value: api.Container = {inner = {1, 2}}
        }
        """)
        promoted_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [promoted, api_source, model_source, decoy_source])
        promoted_counts = promoted_result.positional_initializers["caller/promoted.odin"]
        @test (promoted_counts.structs, promoted_counts.unresolved) == (0, 1)
    end
end

@testset "Assignment destinations prove positional initializer types" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        declaration = joinpath(model, "model.odin")
        source = joinpath(caller, "assignments.odin")
        write(declaration, """
        package model
        Point :: struct {x, y: int}
        Action :: enum {One}
        Item :: struct {
            value: Point,
            values: [2]int,
        }
        Root :: struct {
            direct: Point,
            items: [2]Item,
            pointer: ^Point,
            actions: bit_set[Action],
        }
        """)
        write(source, """
        package caller
        import model "../model"
        fresh :: proc() -> model.Root { return {} }
        assign :: proc(
            root: ^model.Root, pointer: ^model.Point, index: int) {
            root^.direct = ({1, 2})
            root^.items[index].value = {3, 4}
            pointer^ = {5, 6}
            root^.items[index].values = {7, 8}
            root^.pointer^ = {9, 10}
            first, second: model.Point
            first, second = {11, 12}, {13, 14}
            inferred := model.Root{}
            inferred.direct = {15, 16}
            root^ = {
                direct = {17, 18},
                items = {{value = {19, 20}}, {value = {21, 22}}},
                actions = {.One},
            }
            derived := fresh()
            derived.direct = {23, 24}
            shadow: model.Point
            shadow = {25, 26}
            {
                shadow := fresh()
                shadow.direct = {27, 28}
            }
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration])
        counts = result.positional_initializers["caller/assignments.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (13, 3, 0)
        @test (counts.assignment_target, counts.named_field,
            counts.nested_element) == (10, 3, 0)
        @test sum((counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result,
            counts.nested_element, counts.named_field,
            counts.assignment_target)) == counts.structs
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [6, 7, 8, 10, 12, 12, 14, 16, 17, 17, 21, 23, 26]
        @test all(item -> item.allocation_target == "model" &&
            item.subject == "Point", findings)
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "assigned-model-point", "model", "Point", Report,
            "The assignment fixture reviews this compact model value.")
        reviewed = with_initializer_policies(base, [policy])
        suppressed = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration], reviewed)
        assigned = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            suppressed.diagnostics)
        @test all(item -> item.response == Report, assigned)
        @test all(item -> item.reviewed_policy_id == policy.id, assigned)
    end
end

@testset "Obvious assignment roots and implicit pointer selection" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        declaration = joinpath(model, "model.odin")
        source = joinpath(caller, "obvious_roots.odin")
        write(declaration, """
        package model
        Point :: struct {x, y: int}
        Item :: struct {point: Point, values: [2]int}
        Root :: struct {
            point: Point,
            items: [2]Item,
            pointer: ^Point,
        }
        """)
        write(source, """
        package caller
        import model "../model"
        arbitrary :: proc() -> model.Root { return {} }
        assign :: proc(input: ^model.Root, index: int) {
            fresh := new(model.Root)
            fresh.point = {1, 2}
            fresh.items[index].point = {3, 4}
            fresh^ = {
                point = {5, 6},
                items = {{point = {7, 8}}, {}},
            }
            copy := input
            alias := copy
            alias.point = {9, 10}
            alias.items[index].values = {11, 12}
            alias.pointer^ = {15, 16}
            copy = new(model.Root)
            copy.point = {17, 18}
            derived := arbitrary()
            derived.point = {19, 20}
            {
                copy := arbitrary()
                copy.point = {21, 22}
            }
        }
        shadowed :: proc() {
            new :: proc(value: typeid) -> ^model.Root { return nil }
            copied := new(model.Root)
            copied.point = {23, 24}
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration])
        counts = result.positional_initializers["caller/obvious_roots.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (10, 2, 0)
        @test (counts.assignment_target, counts.named_field) == (8, 2)
        @test sum((counts.explicit_type, counts.declared_type,
            counts.direct_call, counts.return_result,
            counts.nested_element, counts.named_field,
            counts.assignment_target)) == counts.structs
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [6, 7, 9, 10, 14, 16, 18, 20, 23, 29]
        @test all(item -> item.allocation_target == "model", findings)
        @test all(item -> item.subject == "Point", findings)
        reviewed = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "obvious-root-point", "model", "Point", Report,
            "The obvious-root fixture reviews the copied model point.")
        configured = with_initializer_policies(reviewed, [policy])
        suppressed = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration], configured)
        assigned = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            item.subject == "Point", suppressed.diagnostics)
        @test all(item -> item.response == Report, assigned)
        @test all(item -> item.reviewed_policy_id == policy.id, assigned)
        package_shadow = joinpath(caller, "new_shadow.odin")
        write(package_shadow, """
        package caller
        import model "../model"
        new :: proc(value: typeid) -> ^model.Root { return nil }
        """)
        shadowed_new = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration, package_shadow])
        shadowed_findings = filter(
            item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
                endswith(item.path, "obvious_roots.odin"),
            shadowed_new.diagnostics)
        @test sort([item.line for item in shadowed_findings]) ==
            [14, 16, 18, 20, 23, 29]
    end
end

@testset "Inferred address-of paths preserve exact pointee types" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        declaration = joinpath(model, "model.odin")
        source = joinpath(caller, "addressed.odin")
        write(declaration, """
        package model
        Point :: struct {x, y: int}
        Item :: struct {
            point: Point,
            values: [2]int,
        }
        Root :: struct {
            items: [2]Item,
            output: ^Root,
        }
        """)
        write(source, """
        package caller
        import model "../model"
        assign :: proc(root: ^model.Root, index: int, points: map[int]^model.Point) {
            item := &root.items[index]
            point := &item.point
            copied := point
            point^ = {1, 2}
            copied^ = {3, 4}
            item.point = {5, 6}
            values := &item.values
            values^ = {7, 8}
            direct := &root.items[index].point
            direct^ = {9, 10}
            nested := &root.output.items[index].point
            nested^ = {11, 12}
            {
                point := points[index]
                point^ = {13, 14}
            }
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration])
        counts = result.positional_initializers["caller/addressed.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (5, 1, 1)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test [item.line for item in findings] == [7, 8, 9, 13, 15]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
    end
end

@testset "Positional type lookup skips shadows and out-of-scope declarations" begin
    mktempdir() do root
        path = joinpath(root, "shadow_test.odin")
        write(path, """
        package fixture
        Point :: struct {x, y: int}
        example :: proc(Point: typeid) {
            value := Point{1, 2}
        }
        other :: proc() {
            Local :: struct {x, y: int}
            value := Local{1, 2}
        }
        outside :: proc() {
            value := Local{1, 2}
        }
        """)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (1, 0, 2)
        # A later file must not inherit declarations from the previous file's arena.
        second = joinpath(root, "second_test.odin")
        write(second, "package fixture\nother :: proc() { value := Local{1, 2} }\n")
        summaries = OdinJuliaAnalysis.OdinEngine.analyze_files([path, second, path]).files
        @test summaries[1] == summaries[3]
        @test summaries[2].positional_initializers.unresolved == 1
        @test summaries[2].positional_initializers.structs == 0
    end
end

@testset "Qualified initializer lookups use lexical scopes" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        declaration = joinpath(model, "model.odin")
        source = joinpath(caller, "main.odin")
        shadow_source = joinpath(caller, "shadow.odin")
        write(declaration, """
        package model
        Point :: struct {x, y: int}
        Coordinates :: [2]int
        take_point :: proc(value: Point) {}
        take_coordinates :: proc(value: Coordinates) {}
        """)
        write(source, """
        package caller
        import shape "../model"
        Callback_Service :: struct {
            take: proc(value: shape.Coordinates),
        }
        sibling :: proc() {
            shape := 1
            _ = shape
        }
        block_scope :: proc() {
            {
                shape := 2
                _ = shape
            }
            point: shape.Point = {1, 2}
            coordinates: shape.Coordinates = {3, 4}
            explicit := shape.Point{5, 6}
            shape.take_point({7, 8})
            shape.take_coordinates({9, 10})
        }
        callback :: proc(shape: Callback_Service) {
            shape.take({11, 12})
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [source, declaration])
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (3, 3, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test [item.line for item in findings] == [15, 17, 18]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
        write(shadow_source, """
        package caller
        import shape "../model"
        parameter :: proc(shape: typeid) {
            point: shape.Point = {1, 2}
        }
        result :: proc() -> (shape: typeid) {
            point: shape.Point = {3, 4}
        }
        range_shadow :: proc() {
            for shape in 0..<1 {
                point: shape.Point = {5, 6}
            }
        }
        unroll_shadow :: proc() {
            #unroll for shape in 0..<1 {
                point: shape.Point = {7, 8}
            }
        }
        local :: proc() {
            shape: rawptr
            shape.take({9, 10})
        }
        """)
        shadow_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, shadow_source, declaration])
        shadow_counts =
            shadow_result.positional_initializers["caller/shadow.odin"]
        @test (shadow_counts.structs, shadow_counts.non_structs,
            shadow_counts.unresolved) == (0, 0, 5)
    end
end

@testset "Compilable struct and array literals with identical spelling" begin
    mktempdir() do root
        path = joinpath(root, "pairs.odin")
        write(path, """
        package fixture
        Point :: struct {x, y: int}
        Coordinates :: distinct [2]int
        Matrix :: matrix[2, 2]f32
        accept :: proc(value: Point) {}
        accept_matrix :: proc(value: matrix[2, 2]f32) {}
        example :: proc() {
            point: Point = {1, 2}
            array: Coordinates = {1, 2}
            values: Matrix = {1, 2, 3, 4}
            accept({1, 2})
            accept_matrix({1, 2, 3, 4})
        }
        """)
        @test success(`odin check $root -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (2, 3, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test sort([item.line for item in findings]) == [8, 11]
    end
end

@testset "Direct call argument type proofs" begin
    mktempdir() do root
        caller = joinpath(root, "caller")
        api = joinpath(root, "api")
        model = joinpath(root, "model")
        other = joinpath(root, "other")
        foreach(mkpath, (caller, api, model, other))
        types = joinpath(model, "types.odin")
        unrelated = joinpath(other, "types.odin")
        declarations = joinpath(api, "api.odin")
        source = joinpath(caller, "main.odin")
        write(types, "package model\nPoint :: struct {x, y: int}\n")
        write(unrelated, "package other\nPoint :: distinct [2]int\n")
        write(declarations, """
        package api
        import data "../model"
        Vector :: distinct [2]int
        use :: proc(first: data.Point, second: Vector) {}
        with_number :: proc(number: int, value: data.Point) {}
        nested :: proc(points: [2]data.Point) {}
        foreign import libc "system:c"
        foreign libc {
            external :: proc(value: data.Point) ---
        }
        """)
        write(source, """
        package caller
        import api "../api"
        import data "../other"
        import model "../model"
        local_use :: proc(value: data.Point) {}
        example :: proc() {
            api.use({1, 2}, {3, 4})
            api.use(second = {5, 6}, first = {7, 8})
            api.nested({{9, 10}, {11, 12}})
            api.external({13, 14})
            local_use({15, 16})
            inner :: proc(value: data.Point) {}
            inner({17, 18})
            api.with_number(1, {19, 20})
            api.with_number(value = {21, 22}, number = 1)
            api.with_number(1, value = {23, 24})
            inner_struct :: proc(value: model.Point) {}
            inner_struct({25, 26})
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declarations, types, unrelated])
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [7, 8, 9, 9, 10, 14, 15, 16, 18]
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (9, 5, 0)
    end
end

@testset "Ambiguous and indirect calls remain unresolved" begin
    mktempdir() do root
        path = joinpath(root, "calls.odin")
        write(path, """
        package fixture
        Point :: struct {x, y: int}
        take :: proc(value: Point) {}
        generic :: proc(value: \$T) {}
        group :: proc {take}
        example :: proc(indirect: proc(value: Point)) {
            indirect({1, 2})
            generic({3, 4})
            group({5, 6})
            missing({7, 8})
            take(unknown = {9, 10})
            take(value = {11, 12}, value = {13, 14})
            take({15, 16}, value = {17, 18})
        }
        """)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = result.positional_initializers["calls.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (0, 0, 9)
    end
end

@testset "Generic call sibling type proofs" begin
    mktempdir() do root
        model = joinpath(root, "model")
        api = joinpath(root, "api")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, api, caller))
        types = joinpath(model, "types.odin")
        declarations = joinpath(api, "api.odin")
        source = joinpath(caller, "main.odin")
        write(types, """
        package model
        Point :: struct {x, y: int}
        """)
        write(declarations, """
        package api
        import geometry "../model"
        compare :: proc(value, expected: \$T) {}
        make_point :: proc() -> geometry.Point {
            return {
                x = 1,
                y = 2,
            }
        }
        make_vector :: proc() -> [2]int {
            return {1, 2}
        }
        generic_point :: proc(value: \$T) -> geometry.Point {
            return {
                x = 1,
                y = 2,
            }
        }
        constrained :: proc(value, expected: \$T) where T != rawptr {}
        """)
        write(source, """
        package caller
        import checks "core:testing"
        import helpers "../api"
        import data "../model"
        Point_Alias :: data.Point
        example :: proc(t: ^checks.T) {
            point: Point_Alias
            vector: [2]int
            helpers.compare(point, {1, 2})
            helpers.compare(expected = {3, 4}, value = point)
            helpers.compare(vector, {5, 6})
            checks.expect_value(t, point, {7, 8})
            checks.expect_value(t, value = vector, expected = {9, 10})
            checks.expect_value(t, helpers.make_point(), {11, 12})
            checks.expect_value(t, helpers.make_vector(), {13, 14})
            checks.expect_value(t, helpers.generic_point(1), {17, 18})
            local :: proc(value, expected: \$T) {}
            local(point, {19, 20})
            local(vector, {21, 22})
            helpers.constrained(point, {23, 24})
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declarations, types])
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [9, 10, 12, 14, 16, 18]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (6, 4, 1)
        @test counts.direct_call == 6
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "generic-model-point", "model", "Point", Ignore,
            "The generic fixture reviews the canonical model point.")
        reviewed = with_initializer_policies(base, [policy])
        suppressed = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declarations, types], reviewed)
        ignored = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            suppressed.diagnostics)
        @test length(ignored) == 6
        @test all(item -> item.response == Ignore &&
            item.reviewed_policy_id == policy.id, ignored)
    end
end

@testset "Call results preserve ordered fixed and polymorphic slots" begin
    mktempdir() do root
        model = joinpath(root, "model")
        api = joinpath(root, "api")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, api, caller))
        types = joinpath(model, "types.odin")
        declarations = joinpath(api, "api.odin")
        source = joinpath(caller, "main.odin")
        write(types, """
        package model
        Point :: struct {x, y: int}
        """)
        write(declarations, """
        package api
        import geometry "../model"
        produce :: proc() -> (point: geometry.Point, values: [2]int, ok: bool) {
            return {1, 2}, {3, 4}, true
        }
        echo :: proc(value: \$T) -> (result: T, ok: bool) {
            return value, true
        }
        make :: proc(\$T: typeid) -> T {
            value: T
            return value
        }
        """)
        write(source, """
        package caller
        import helpers "../api"
        import geometry "../model"
        example :: proc() {
            point, values, _ := helpers.produce()
            point = {5, 6}
            values = {7, 8}
            inferred, _ := helpers.echo(point)
            inferred = {9, 10}
            explicit := helpers.make(geometry.Point)
            explicit = {11, 12}
            delta := values - values
            delta = {13, 14}
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declarations, types])
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (3, 2, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test [item.line for item in findings] == [6, 9, 11]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
    end
end

@testset "Expression contexts prove defaults operators and keyed elements" begin
    mktempdir() do root
        path = joinpath(root, "contexts.odin")
        write(path, """
        package fixture
        Point :: struct {x, y: int}
        Color :: distinct [4]u8
        Role :: enum {Primary, Secondary}
        Flags :: bit_set[Role]
        Container :: struct {flags: Flags}
        with_defaults :: proc(
            point: Point = {1, 2},
            colors: [Role]Color = {
                .Primary = {3, 4, 5, 6},
                .Secondary = {7, 8, 9, 10},
            },
        ) {}
        operate :: proc(point: Point, values: [2]int, container: Container) {
            result := point
            result = {11, 12}
            combined := values + values
            combined = {15, 16}
            active := container.flags
            active += {.Primary}
            active = ~{.Secondary}
            active = active | {.Primary}
        }
        """)
        @test success(`odin check $path -file -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (2, 6, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test [item.line for item in findings] == [8, 16]
    end
end

@testset "Stock collections and comparison expression contexts" begin
    mktempdir() do root
        path = joinpath(root, "stock.odin")
        write(path, """
        package fixture
        import simd "core:simd"
        import sdl "vendor:sdl3"
        import "core:testing"
        Role :: enum {Primary, Secondary}
        Flags :: bit_set[Role]
        Vertex :: struct {position: [2]f32, color: [4]u8}
        Payload :: struct {position: [2]f32}
        choose :: proc(active: Flags) -> bool {
            return active == {.Primary}
        }
        exercise :: proc(t: ^testing.T, pass: ^sdl.GPURenderPass) {
            simd_value: simd.f32x4 = {1, 2, 3, 4}
            sdl.SetGPUScissor(pass, {1, 2, 3, 4})
            flags: Flags = {.Primary} if true else {.Secondary}
            vertices: [1]Vertex
            testing.expect_value(t, vertices[0].position, {1, 2})
            value: any = Payload{position = {1, 2}}
            payload, ok := value.(Payload)
            testing.expect_value(t, payload.position, {3, 4})
            _ = simd_value
            _ = flags
            _ = ok
        }
        """)
        @test success(`odin check $path -file -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [path])
        counts = only(values(result.positional_initializers))
        @test (counts.structs, counts.non_structs, counts.unresolved) == (1, 7, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test [item.line for item in findings] == [14]
    end
end

@testset "Registered anonymous struct fields retain their nested types" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, caller))
        types = joinpath(model, "types.odin")
        source = joinpath(caller, "main.odin")
        write(types, """
        package model
        Position :: struct {node, offset: uintptr}
        Request :: struct {
            data: struct {
                selection: struct {
                    anchor, focus: Position,
                },
            },
        }
        """)
        write(source, """
        package caller
        import bindings "../model"
        example :: proc(request: ^bindings.Request) {
            request^.data.selection = {
                anchor = {1, 2},
                focus = {3, 4},
            }
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, types])
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (2, 0, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test [item.line for item in findings] == [5, 6]
    end
end

@testset "Typed procedure field call arguments" begin
    mktempdir() do root
        model = joinpath(root, "model")
        api = joinpath(root, "api")
        service = joinpath(root, "service")
        caller = joinpath(root, "caller")
        foreach(mkpath, (model, api, service, caller))
        model_source = joinpath(model, "types.odin")
        api_source = joinpath(api, "handlers.odin")
        service_source = joinpath(service, "service.odin")
        caller_source = joinpath(caller, "main.odin")
        shadow_source = joinpath(caller, "shadow.odin")
        write(model_source, """
        package model
        Point :: struct {x, y: int}
        """)
        write(api_source, """
        package api
        import geometry "../model"
        Handler :: #type proc(user_data: rawptr, request: geometry.Point)
        Coordinate_Handler :: #type proc(user_data: rawptr, request: [2]int)
        Handler_Alias :: Handler
        """)
        write(service_source, """
        package service
        import request_model "../model"
        import handlers "../api"
        Nested :: struct {
            callback: handlers.Handler_Alias,
        }
        Service :: struct {
            named: handlers.Handler,
            inline: proc(user_data: rawptr, request: request_model.Point),
            coordinates: handlers.Coordinate_Handler,
            nested: Nested,
        }
        direct :: proc(request: request_model.Point) {}
        """)
        write(caller_source, """
        package caller
        import model "../model"
        import facade "../service"
        Local_Handler :: #type proc(request: model.Point)
        Local_Service :: struct {
            named: Local_Handler,
            inline: proc(request: model.Point),
        }
        example :: proc(service: facade.Service, pointer: ^facade.Service) {
            service.named(nil, {1, 2})
            service.inline(request = {3, 4}, user_data = nil)
            service.nested.callback(nil, {5, 6})
            pointer.named(nil, {7, 8})
            service.coordinates(nil, {9, 10})
        }
        local :: proc(service: Local_Service) {
            service.named({11, 12})
            service.inline({13, 14})
        }
        direct :: proc() {
            facade.direct({15, 16})
        }
        """)
        write(shadow_source, """
        package caller
        import facade "../service"
        Service_Alias :: facade.Service
        shadow :: proc(service: Service_Alias) {
            facade := service
            facade.named(nil, {17, 18})
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [
                caller_source, shadow_source, service_source, api_source,
                model_source,
            ])
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "main.odin"), result.diagnostics)
        @test sort([item.line for item in findings]) ==
            [10, 11, 12, 13, 17, 18, 21]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
        counts = result.positional_initializers["caller/main.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (7, 1, 0)
        @test counts.direct_call == 7
        shadow_findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "shadow.odin"), result.diagnostics)
        @test [item.line for item in shadow_findings] == [6]
        base = with_rules(OdinJuliaAnalysis.load_settings(), Dict(
            POSITIONAL_STRUCT_RULE =>
                RuleSetting(POSITIONAL_STRUCT_RULE, true, Fail)))
        policy = ReviewedInitializerPolicy(
            "callback-model-point", "model", "Point", Ignore,
            "The callback fixture reviews the declared request model.")
        reviewed = with_initializer_policies(base, [policy])
        reviewed_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [
                caller_source, shadow_source, service_source, api_source,
                model_source,
            ], reviewed)
        reviewed_findings = filter(item ->
            item.rule_id == POSITIONAL_STRUCT_RULE, reviewed_result.diagnostics)
        @test length(reviewed_findings) == 8
        @test all(item -> item.response == Ignore &&
            item.reviewed_policy_id == policy.id, reviewed_findings)
    end
end

@testset "Cross-file positional type proofs" begin
    mktempdir() do root
        caller = joinpath(root, "caller")
        model = joinpath(root, "model")
        mkpath(caller)
        mkpath(model)
        declaration = joinpath(caller, "types.odin")
        source = joinpath(caller, "example.odin")
        dependency = joinpath(model, "model.odin")
        write(declaration, """
        package caller
        import geometry "../model"
        Local :: struct {x, y: int}
        Alias :: geometry.Point
        Coordinates :: distinct [2]int
        Points :: [2]geometry.Point
        """)
        write(dependency, """
        package model
        Point :: struct {x, y: int}
        Vector :: distinct [2]int
        """)
        write(source, """
        package caller
        import geometry "../model"
        example :: proc() {
            a: Local = {1, 2}
            b := Alias{3, 4}
            c: geometry.Point = {5, 6}
            d: Coordinates = {7, 8}
            e := geometry.Vector{9, 10}
            f: [2]geometry.Point = {{11, 12}, {13, 14}}
            g: Points = {{15, 16}, {17, 18}}
            _ = a; _ = b; _ = c; _ = d; _ = e; _ = f; _ = g
        }
        """)
        @test success(`odin check $caller -no-entry-point`)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [source, declaration, dependency])
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "example.odin"), result.diagnostics)
        @test sort([item.line for item in findings]) == [4, 5, 6, 9, 9, 10, 10]
        counts = result.positional_initializers["caller/example.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (7, 4, 0)
    end
end

@testset "Initializer register exhaustion is a process error" begin
    mktempdir() do root
        engine = joinpath(root, Sys.iswindows() ? "limited-engine.exe" : "limited-engine")
        source = joinpath(root, "large.odin")
        write(source, "package fixture\n" *
            join(("Type_$i :: struct {value: int}\n" for i in 1:100), ""))
        run(`odin build $(OdinJuliaAnalysis.OdinEngine.ENGINE_SOURCE)
            -out:$engine -define:INITIALIZER_REGISTER_LIMIT=4096
            -vet -strict-style -disallow-do -warnings-as-errors`)
        stderr = IOBuffer()
        process = run(pipeline(ignorestatus(`$engine $source`);
            stdout=devnull, stderr))
        @test process.exitcode != 0
        @test occursin("register exhausted its 4096-byte limit",
            String(take!(stderr)))
        field_source = joinpath(root, "fields.odin")
        write(field_source, "package fixture\nLarge :: struct {\n" *
            join(("    field_$i: int,\n" for i in 1:100), "") * "}\n")
        field_stderr = IOBuffer()
        field_process = run(pipeline(ignorestatus(`$engine $field_source`);
            stdout=devnull, stderr=field_stderr))
        @test field_process.exitcode != 0
        @test occursin("register exhausted its 4096-byte limit",
            String(take!(field_stderr)))
    end
end

@testset "Cross-file ambiguity and build conditions do not prove types" begin
    mktempdir() do root
        usage = joinpath(root, "usage.odin")
        unconditional = joinpath(root, "types.odin")
        conditional = joinpath(root, "conditional.odin")
        architecture = joinpath(root, "platform_arm64.odin")
        write(usage, """
        package fixture
        example :: proc() {
            a: Point = {1, 2}
            b: Platform = {3, 4}
            c: missing.Point = {5, 6}
            d: Architecture = {7, 8}
        }
        """)
        write(unconditional, "package fixture\nPoint :: struct {x, y: int}\n")
        write(architecture, "package fixture\nArchitecture :: struct {x, y: int}\n")
        write(conditional, """
        #+build linux
        package fixture
        Platform :: struct {x, y: int}
        Point :: struct {x, y: int}
        """)
        result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [usage, unconditional, conditional, architecture])
        counts = result.positional_initializers["usage.odin"]
        @test (counts.structs, counts.non_structs, counts.unresolved) == (0, 0, 4)
        @test !any(item -> item.rule_id == POSITIONAL_STRUCT_RULE &&
            endswith(item.path, "usage.odin"), result.diagnostics)
    end
end

@testset "Conditional files retain same-file confirmations only" begin
    mktempdir() do root
        declaration = joinpath(root, "conditional_test.odin")
        usage = joinpath(root, "usage.odin")
        write(declaration, """
        #+test
        package fixture
        Point :: struct {x, y: int}
        example :: proc() { a: Point = {1, 2} }
        """)
        write(usage, """
        package fixture
        other :: proc() { a: Point = {3, 4} }
        """)
        result = OdinJuliaAnalysis.OdinEngine.analyze(root, [declaration, usage])
        first = result.positional_initializers["conditional_test.odin"]
        second = result.positional_initializers["usage.odin"]
        @test (first.structs, first.unresolved) == (1, 0)
        @test (second.structs, second.unresolved) == (0, 1)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            result.diagnostics)
        @test [(item.path, item.line) for item in findings] ==
            [("conditional_test.odin", 4)]
    end
end

@testset "Test files use same-package test declarations" begin
    mktempdir() do root
        model = joinpath(root, "model")
        caller = joinpath(root, "caller")
        mkpath(model)
        mkpath(caller)
        model_source = joinpath(model, "model.odin")
        alias_source = joinpath(caller, "aliases_test.odin")
        test_source = joinpath(caller, "usage_test.odin")
        production = joinpath(caller, "production.odin")
        write(model_source, """
        package model
        Point :: struct {x, y: int}
        Coordinates :: [2]int
        """)
        write(alias_source, """
        #+test
        package caller
        import shape "../model"
        Producer :: shape.Point
        Coordinates :: shape.Coordinates
        """)
        write(test_source, """
        #+test
        package caller
        import "core:testing"
        accept_point :: proc(value: Producer) {}
        accept_coordinates :: proc(value: Coordinates) {}
        @(test)
        test_declarations :: proc(t: ^testing.T) {}
        use :: proc() {
            point: Producer = {1, 2}
            coordinates: Coordinates = {3, 4}
            accept_point({5, 6})
            accept_coordinates({7, 8})
        }
        """)
        write(production, """
        package caller
        production :: proc() {
            point: Producer = {9, 10}
        }
        """)
        @test success(`odin test $caller`)
        production_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [production, alias_source, test_source, model_source])
        production_counts =
            production_result.positional_initializers["caller/production.odin"]
        @test (production_counts.structs, production_counts.unresolved) == (0, 1)
        test_counts =
            production_result.positional_initializers["caller/usage_test.odin"]
        @test (test_counts.structs, test_counts.non_structs,
            test_counts.unresolved) == (2, 2, 0)
        findings = filter(item -> item.rule_id == POSITIONAL_STRUCT_RULE,
            production_result.diagnostics)
        @test [(item.path, item.line) for item in findings] ==
            [("caller/usage_test.odin", 9), ("caller/usage_test.odin", 11)]
        @test all(item -> item.subject == "Point" &&
            item.allocation_target == "model", findings)
        conditional = joinpath(caller, "conditional_test.odin")
        write(conditional, """
        #+test
        package caller
        when ODIN_OS == .Unknown {
            Other :: struct {x, y: int}
        }
        """)
        unknown = joinpath(caller, "unknown_test.odin")
        write(unknown, """
        #+test
        package caller
        use_other :: proc() { value: Other = {1, 2} }
        """)
        conditional_result = OdinJuliaAnalysis.OdinEngine.analyze(
            root, [conditional, unknown, model_source])
        unknown_counts =
            conditional_result.positional_initializers["caller/unknown_test.odin"]
        @test (unknown_counts.structs, unknown_counts.unresolved) == (0, 1)
    end
end

"""Select fixture thresholds and counting mode without changing other policy."""
function initializer_metrics(mode; reviewed=ReviewedComplexity[])
    thresholds = ResponseThresholds(1, 3, 5)
    return FunctionMetricSettings(
        thresholds, thresholds, ResponseThresholds(10, 13, 16),
        ResponseThresholds(10, 15, 18), reviewed;
        odin_line_count_mode=mode)
end

@testset "Odin initializer counting examples and expression boundaries" begin
    cases = [
        (
            "calling_something(1, {\n" *
            "    fu = bar,\n    fu2 = 123,\n    poo = another_call(),\n" *
            "    blech =\n        (this || that) &&\n        (anotherthis || anotherthat),\n" *
            "}, another_datum)", 8, 5),
        (
            "mydata: My_Struct = {\n    x = 123123.234,\n    y = 548.234,\n" *
            "    z = 3485.2394824,\n    meta = \"something\",\n}", 6, 1),
        ("value := Thing{\n    x = -1,\n    y = (.Ready),\n" *
            "    z = settings.width,\n}", 5, 1),
        ("value := Thing{\n    x = call(),\n}", 3, 2),
        ("value := Thing{\n    x =\n        call(),\n}", 4, 2),
        ("value := Thing{\n    x = call(\n        argument),\n}", 4, 3),
        ("value := Thing{\n    x = values[0],\n    y = f32(1),\n" *
            "    z = a + b,\n}", 5, 4),
        ("value := Thing{\n    child = Inner{\n        x = 1,\n    },\n" *
            "    flag = true,\n}", 6, 1),
        ("value := Thing{\n    child = Inner{\n        x = call(),\n    },\n" *
            "    flag = true,\n}", 6, 2),
        ("value := Thing{\n    child = build(Inner{\n        x = 1,\n    }),\n}", 5, 2),
        ("call(Thing{\n    x = 1,\n})", 3, 1),
        ("call(Thing{\n    x = 1,\n}, other)", 3, 2),
        ("(Thing{\n    x = 1,\n})", 3, 1),
        ("value := Thing{\n    x = 1,\n}.field", 3, 2),
        ("call(Thing{\n    x = 1,\n}, Thing{\n    y = 2,\n})", 5, 2),
        ("value := Thing{x = 1}", 1, 1),
        ("value := Thing{}", 1, 1),
        ("value := [2]int{\n    1,\n    2,\n}", 4, 1),
        ("value := []f64{\n    -1,\n    (.Ready),\n    settings.width,\n}", 5, 1),
        ("value := []f64{\n    1,\n    calculate_value(),\n" *
            "    (left + right) *\n        scale,\n}", 6, 4),
        ("value := Thing{\n    1,\n    call(),\n}", 4, 2),
        ("value := [3][3]f64{\n    {1, 0, 0},\n    {0, 1, 0},\n" *
            "    {0, 0, 1},\n}", 5, 1),
        ("value := []Point{\n    {\n        x = 1,\n        y = 2,\n    },\n" *
            "    {\n        x = 3,\n        y = compute_y(),\n    },\n}", 10, 2),
        ("value := Thing{\n    values = []int{\n        1,\n        call(),\n    },\n}",
            6, 2),
        ("call([]int{\n    1,\n    2,\n}, other)", 4, 2),
        ("value := []int{\n    build(Inner{\n        x = 1,\n    }),\n}", 5, 2),
        ("value := []int{\n    values[0],\n    int(1),\n    a + b,\n}", 5, 4),
        ("value := Thing{\n    // field comment\n\n    x = 1, // trailing\n" *
            "    /* block comment */\n}", 3, 1),
        ("value := Thing{\n    x =\n        // RHS comment\n        call(),\n}", 4, 2),
    ]
    mktempdir() do root
        for (body, ordinary, reduced) in cases, newline in ("\n", "\r\n")
            @testset "$body ($newline)" begin
                fixture = initializer_fixture(root, body; newline)
                @test fixture.item.executable_lines == ordinary
                @test fixture.item.initializer_reduced_lines == reduced
                @test reduced <= ordinary
                ordinary > reduced && @test !any(
                    item -> item.rule_id == INITIALIZER_LAYOUT_RULE,
                    fixture.analysis.diagnostics)
            end

        end
    end
end

@testset "Odin initializer layout responses and count independence" begin
    base = OdinJuliaAnalysis.load_settings()
    @test base.rules[INITIALIZER_LAYOUT_RULE].response == Report
    @test base.function_metrics.odin_line_count_mode == :physical
    mktempdir() do root
        for response in (Ignore, Report, Warn, Fail)
            configuration = with_rules(base, Dict(INITIALIZER_LAYOUT_RULE =>
                RuleSetting(INITIALIZER_LAYOUT_RULE, true, response)))
            fixture = initializer_fixture(root, "value := Thing{x = 1}"; configuration)
            findings = filter(item -> item.rule_id == INITIALIZER_LAYOUT_RULE,
                fixture.analysis.diagnostics)
            @test length(findings) == 1
            @test only(findings).response == response
            @test only(findings).line == 4
            @test OdinJuliaAnalysis.analysis_exit_code(findings, [], configuration) ==
                (response == Fail ? 1 : 0)
        end
        configuration = with_rules(base, Dict(INITIALIZER_LAYOUT_RULE =>
            RuleSetting(INITIALIZER_LAYOUT_RULE, false, Fail)))
        valid = initializer_fixture(root, "value := Thing{\n    x = 1,\n}";
            configuration)
        @test valid.item.initializer_reduced_lines == 1
        @test !any(item -> item.rule_id == INITIALIZER_LAYOUT_RULE,
            valid.analysis.diagnostics)
        invalid = initializer_fixture(root, "value := Thing{\n x = 1,\n}"; configuration)
        @test invalid.item.initializer_reduced_lines == 3
        @test !any(item -> item.rule_id == INITIALIZER_LAYOUT_RULE,
            invalid.analysis.diagnostics)
    end
end

@testset "Odin enforcement thresholds, reports, and ordinary statistics" begin
    base = OdinJuliaAnalysis.load_settings()
    @test_throws ArgumentError OdinJuliaAnalysis.validate_function_metric_settings(
        initializer_metrics(:invalid))
    mktempdir() do root
        fixture = initializer_fixture(root,
            "value := Thing{\n    x = call(),\n    y = 1,\n    z = 2,\n}")
        physical = initializer_metrics(:physical)
        reduced = initializer_metrics(:fancy_initializers)
        aggregate = initializer_metrics(:aggregate_initializers)
        OdinJuliaAnalysis.validate_function_metric_settings(aggregate)
        @test OdinJuliaAnalysis.function_enforcement_lines(fixture.item, aggregate) == 2
        @test fixture.item.executable_lines == 5
        @test fixture.item.initializer_reduced_lines == 2
        diagnostics = OdinJuliaAnalysis.function_metric_diagnostics(
            [fixture.item], with_function_metrics(base, physical))
        @test only(diagnostics).rule_id == "ODIN-FUNCTION-LINES-WARN"
        diagnostics = OdinJuliaAnalysis.function_metric_diagnostics(
            [fixture.item], with_function_metrics(base, reduced))
        @test only(diagnostics).rule_id == "ODIN-FUNCTION-LINES-REPORT"
        @test only(diagnostics).measured == 2
        @test only(diagnostics).operation == "executable_lines"
        @test occursin("2 enforcement lines (5 ordinary code lines)",
            only(diagnostics).message)
        @test OdinJuliaAnalysis.function_status(
            fixture.item, base.thresholds, base.parameter_counts, reduced) == "review"
        selected = FunctionMetricSettings(
            ResponseThresholds(2, 3, 4), ResponseThresholds(2, 3, 4),
            reduced.julia_cyclomatic, reduced.odin_cyclomatic;
            odin_line_count_mode=:fancy_initializers)
        @test isempty(OdinJuliaAnalysis.function_metric_diagnostics(
            [fixture.item], with_function_metrics(base, selected)))
        @test OdinJuliaAnalysis.function_status(
            fixture.item, base.thresholds, base.parameter_counts, selected) ==
            "within thresholds"
        @test OdinJuliaAnalysis.function_status(
            fixture.item, base.thresholds, base.parameter_counts,
            FunctionMetricSettings(selected.julia_lines, selected.odin_lines,
                selected.julia_cyclomatic, selected.odin_cyclomatic)) == "exceeds maximum"
        nested = OdinJuliaAnalysis.nested_function(
            fixture.item, OdinJuliaAnalysis.AnalysisEvidence())
        @test nested.initializer_reduced_lines == 2
        @test nested.executable_lines == 5
        encoded = JSON.parse(JSON.json(nested))
        @test encoded.executable_lines == 5
        @test encoded.initializer_reduced_lines == 2
        stats = analyze_source_statistics(fixture.path)
        @test only(stats.functions).executable_lines == 5
        @test stats.file.average_executable_lines == 5
        @test !haskey(
            JSON.parse(JSON.json(stats)).functions[1], :initializer_reduced_lines)
        review = ReviewedComplexity(
            "initializer-lines", basename(fixture.path), :odin, "example",
            :executable_lines, "Fixture reduction must preserve review matching.")
        reviewed = with_function_metrics(base,
            initializer_metrics(:fancy_initializers; reviewed=[review]))
        OdinJuliaAnalysis.apply_reviewed_complexity!(
            diagnostics, root, [fixture.path], reviewed)
        @test only(diagnostics).reviewed_policy_id == "initializer-lines"
        stale = with_function_metrics(base, FunctionMetricSettings(
            selected.julia_lines, selected.odin_lines, selected.julia_cyclomatic,
            selected.odin_cyclomatic, [review]; odin_line_count_mode=:fancy_initializers))
        no_findings = OdinJuliaAnalysis.function_metric_diagnostics([fixture.item], stale)
        OdinJuliaAnalysis.apply_reviewed_complexity!(
            no_findings, root, [fixture.path], stale)
        @test only(no_findings).rule_id == "FUNCTION-METRIC-POLICY-DRIFT"
    end
end

@testset "Odin initializer report and statistics consistency" begin
    base = with_odin_build_targets(with_jet_entries(
        OdinJuliaAnalysis.load_settings(), JetEntryPoint[]), OdinBuildTarget[])
    mktempdir() do root
        initializer_fixture(root,
            "value := Thing{\n    x = 1,\n    y = 2,\n    z = 3,\n}")
        physical = OdinJuliaAnalysis.check_repository(root;
            configuration=with_function_metrics(base, initializer_metrics(:physical)))
        reduced = OdinJuliaAnalysis.check_repository(root;
            configuration=with_function_metrics(
                base, initializer_metrics(:aggregate_initializers)))
        @test physical.statistics.code.code_lines == reduced.statistics.code.code_lines
        @test physical.statistics.code.complexity_per_code_line ==
            reduced.statistics.code.complexity_per_code_line
        @test only(only(reduced.files).functions).initializer_reduced_lines == 1
        @test only(only(reduced.files).functions).executable_lines == 5
        @test any(item -> startswith(item.rule_id, "ODIN-FUNCTION-LINES"),
            physical.diagnostics)
        @test !any(item -> startswith(item.rule_id, "ODIN-FUNCTION-LINES"),
            reduced.diagnostics)
        output = IOBuffer()
        OdinJuliaAnalysis.write_markdown_report(output, reduced; comprehensive=true)
        markdown = String(take!(output))
        @test occursin("`aggregate_initializers`", markdown)
        @test occursin("| NLOC | Enforcement |", markdown)
        @test occursin("| 5 | 1 | 0 | 1 | - | yes | within thresholds |", markdown)
        @test occursin("| Functions within thresholds | 1 |", markdown)
        OdinJuliaAnalysis.write_report(output, reduced, "text"; color=:never)
        @test occursin("enforcement: aggregate_initializers", String(take!(output)))
        OdinJuliaAnalysis.write_report(output, reduced, "json")
        encoded = JSON.parse(String(take!(output)))
        @test encoded.function_metrics.odin_line_count_mode == "aggregate_initializers"
        @test encoded.files[1].functions[1].executable_lines == 5
        @test encoded.files[1].functions[1].initializer_reduced_lines == 1
    end

    @testset "Odin aggregate mode threshold selection" begin
        base = OdinJuliaAnalysis.load_settings()
        mktempdir() do root
            fixture = initializer_fixture(root, "value := []int{\n    1,\n    2,\n}")
            @test fixture.item.executable_lines == 4
            for mode in (:aggregate_initializers, :fancy_initializers)
                configuration = with_function_metrics(base, initializer_metrics(mode))
                @test isempty(OdinJuliaAnalysis.function_metric_diagnostics(
                    [fixture.item], configuration))
            end
            configuration = with_function_metrics(base, initializer_metrics(:physical))
            diagnostics = OdinJuliaAnalysis.function_metric_diagnostics(
                [fixture.item], configuration)
            @test only(diagnostics).measured == 4
            @test only(diagnostics).rule_id == "ODIN-FUNCTION-LINES-WARN"
        end
    end
end
