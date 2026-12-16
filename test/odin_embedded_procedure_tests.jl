const EMBEDDED_PROCEDURE_RULE = "ODIN-EMBEDDED-PROCEDURE"

"""Analyze a fixture and return embedded-procedure findings."""
function embedded_procedure_diagnostics(root, path, configuration)
    analysis = OdinJuliaAnalysis.OdinEngine.analyze(root, [path], configuration)
    @test !any(item -> item.rule_id == "ODIN-SYNTAX", analysis.diagnostics)
    return filter(
        item -> item.rule_id == EMBEDDED_PROCEDURE_RULE,
        analysis.diagnostics)
end

@testset "Odin embedded procedure syntax and positions" begin
    source = """
        package fixture

        top_level :: proc() {}
        Callback :: #type proc()

        container :: proc() {
            local := proc() {}
            invoke(proc() {})
            invoke(top_level)
            return proc() {
                deeper := proc() {}
            }
        }

        package_initializer := proc() {}

        foreign import fixture_library "system:fixture.lib"
        foreign fixture_library {
            foreign_callback :: proc(value: int) ---
        }
        """
    mktempdir() do root
        path = joinpath(root, "embedded.odin")
        write(path, source)
        settings = OdinJuliaAnalysis.load_settings()
        findings = embedded_procedure_diagnostics(root, path, settings)
        @test [(item.line, item.column) for item in findings] ==
            [(7, 14), (8, 12), (10, 12), (11, 19)]
        @test all(item -> item.response == Report, findings)
        lines = split(source, '\n')
        @test all(item -> startswith(strip(lines[item.line][item.column:end]), "proc"),
            findings)
    end
end

@testset "Odin embedded procedure configurable responses" begin
    base = OdinJuliaAnalysis.load_settings()
    @test base.rules[EMBEDDED_PROCEDURE_RULE].enabled
    @test base.rules[EMBEDDED_PROCEDURE_RULE].response == Report
    mktempdir() do root
        package = joinpath(root, "fixture")
        mkpath(package)
        path = joinpath(package, "main.odin")
        write(path, """
            package fixture

            main :: proc() {
                helper := proc() {}
            }
            """)
        for response in (Report, Fail)
            configuration = with_odin_build_targets(
                with_rules(base, Dict(
                    EMBEDDED_PROCEDURE_RULE =>
                        RuleSetting(EMBEDDED_PROCEDURE_RULE, true, response),
                    "ODIN-DOC-MISSING" =>
                        RuleSetting("ODIN-DOC-MISSING", false, Fail));
                    failure_threshold=Fail),
                OdinBuildTarget[])
            report = OdinJuliaAnalysis.check_repository(
                root; configuration)
            findings = filter(
                item -> item.rule_id == EMBEDDED_PROCEDURE_RULE,
                report.diagnostics)
            @test length(findings) == 1
            @test only(findings).response == response
            @test report.exit_code == (response == Fail ? 1 : 0)
        end
        disabled = with_odin_build_targets(
            with_rules(base, Dict(
                EMBEDDED_PROCEDURE_RULE =>
                    RuleSetting(EMBEDDED_PROCEDURE_RULE, false, Fail));
                failure_threshold=Fail),
            OdinBuildTarget[])
        @test isempty(embedded_procedure_diagnostics(root, path, disabled))
    end
end
