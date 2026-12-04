function test_compiler_integer_discretization()
    @testset "Integer constraint discretization" begin
        # These integral coefficients expose the order sensitivity of the
        # approximate GCD: gcd(475713, 524288, 1) must always be exactly 1.
        coefficients = (
            (475713.0, 524288.0, 1.0),
            (475713.0, 1.0, 524288.0),
            (524288.0, 475713.0, 1.0),
            (524288.0, 1.0, 475713.0),
            (1.0, 475713.0, 524288.0),
            (1.0, 524288.0, 475713.0),
        )

        for T in (Float32, Float64, BigFloat)
            x, y = VI(1), VI(2)
            scale = T(2)^80
            large = PBO.PBF{VI,T}(x => -scale, y => 3scale)
            @test ToQUBO.Compiler._discretize!(large) === large
            @test large == PBO.PBF{VI,T}(x => -1, y => 3)

            zero_residual = PBO.PBF{VI,T}()
            @test ToQUBO.Compiler._discretize!(zero_residual) === zero_residual
            @test isempty(zero_residual)

            constant = PBO.PBF{VI,T}(-12)
            @test ToQUBO.Compiler._discretize!(constant) == PBO.PBF{VI,T}(-1)

            fractional = PBO.PBF{VI,T}(T(1.25), x => T(0.5), y => T(-0.75))
            @test ToQUBO.Compiler._discretize!(fractional) ==
                  PBO.PBF{VI,T}(5, x => 2, y => -3)
        end

        for a in coefficients,
            factor in (1.0, 2.0),
            quadratic in (false, true),
            S in (MOI.EqualTo, MOI.LessThan, MOI.GreaterThan)

            model = ToQUBO.Virtual.Model{Float64}()
            arch = ToQUBO.Compiler.GenericArchitecture()
            x, _ = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(model, arch)

            f = if quadratic
                MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(factor * a[1], x[1], x[2])],
                    [MOI.ScalarAffineTerm(factor * a[i], x[i]) for i = 2:3],
                    0.0,
                )
            else
                MOI.ScalarAffineFunction(
                    [MOI.ScalarAffineTerm(factor * a[i], x[i]) for i = 1:3],
                    0.0,
                )
            end
            s = S(factor * 500000.0)
            ci = MOI.add_constraint(model.source_model, f, s)
            residual = ToQUBO.Compiler._parse(model, f, s, arch) / factor
            penalty = ToQUBO.Compiler.constraint(model, ci, f, s, arch)

            if S !== MOI.EqualTo
                slack = ToQUBO.Virtual.expansion(model.slack[ci])
                # Both bounds require exactly 19 binary slack variables.
                @test length(ToQUBO.Virtual.target(model.slack[ci])) == 19
                residual = S === MOI.LessThan ? residual + slack : residual - slack
            end

            @test penalty == residual^2
        end
    end

    return nothing
end

function test_compiler_stable_fractional_discretization()
    @testset "Stable fractional constraint discretization" begin
        function compile_fractional(coeffs, extra_count; stable::Bool)
            model = ToQUBO.Optimizer{Float64}()
            vars = MOI.add_variables(model, 3 + extra_count)
            foreach(v -> MOI.add_constraint(model, v, MOI.ZeroOne()), vars)
            x, y, z = vars[1:3]
            extra = vars[4:end]
            linear = MOI.ScalarAffineTerm.(coeffs, [x, y, z])
            append!(linear, MOI.ScalarAffineTerm.(-1.0, extra))
            quad = MOI.ScalarQuadraticTerm.(2.0, extra, extra)
            ci = MOI.add_constraint(
                model,
                MOI.ScalarQuadraticFunction(quad, linear, 0.0),
                MOI.EqualTo(0.0),
            )
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(
                model,
                MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
            )
            MOI.set(model, Attributes.Discretize(), true)
            MOI.set(model, Attributes.StableCompilation(), stable)
            MOI.optimize!(model)
            return (;
                terms = Dict(Tuple(v.value for v in ω) => c for (ω, c) in model.g[ci]),
                penalty = MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci),
            )
        end

        for coeffs in ([0.3, 0.7, 0.1000004], [0.3, 0.7, 0.1000003])
            plain = compile_fractional(coeffs, 0; stable = true)
            expanded = compile_fractional(coeffs, 128; stable = true)
            @test plain.terms == expanded.terms
            @test plain.penalty == expanded.penalty
        end

        # Direct helper checks across floating-point types, single-term, and nonfinite fallback.
        for T in (Float32, Float64, BigFloat)
            x, y, z = VI(1), VI(2), VI(3)
            g1 = PBO.PBF{VI,T}(x => T(0.3), y => T(0.7), z => T(0.1000004))
            g2 = PBO.PBF{VI,T}(z => T(0.1000004), x => T(0.3), y => T(0.7))
            ToQUBO.Compiler._discretize!(g1; stable = true)
            ToQUBO.Compiler._discretize!(g2; stable = true)
            @test g1 == g2

            single = PBO.PBF{VI,T}(x => T(-0.5))
            single_ref = copy(single)
            ToQUBO.Compiler._discretize!(single; stable = true)
            PBO.discretize!(single_ref)
            @test single == single_ref
        end

        # Default (stable = false) preserves PBO.discretize! directly.
        let
            x, y, z = VI(1), VI(2), VI(3)
            g_default = PBO.PBF{VI,Float64}(x => 0.3, y => 0.7, z => 0.1000004)
            g_pbo = copy(g_default)
            ToQUBO.Compiler._discretize!(g_default; stable = false)
            PBO.discretize!(g_pbo)
            @test g_default == g_pbo
        end

        # Non-finite coefficients fall back cleanly without failing in sort!.
        let
            x, y = VI(1), VI(2)
            g_nf = PBO.PBF{VI,Float64}(x => 0.5, y => Inf)
            g_ref = copy(g_nf)
            ToQUBO.Compiler._discretize!(g_nf; stable = true)
            PBO.discretize!(g_ref)
            @test isequal(Dict(g_nf), Dict(g_ref))
        end
    end

    return nothing
end
