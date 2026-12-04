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

        # Negative control: PBO.relaxedgcd depends on input order for this triple,
        # whereas stable discretization always reduces in sorted numerical order.
        @test PBO.relaxedgcd([0.3, 0.7, 0.1000004]; tol = 1e-6) !=
              PBO.relaxedgcd([0.1000004, 0.3, 0.7]; tol = 1e-6)

        # Direct helper checks across floating-point types, key permutations,
        # zero-dropping, single-term parity, and non-finite fallback.
        for T in (Float16, Float32, Float64, BigFloat)
            x, y, z = VI(1), VI(2), VI(3)
            vals = T[T(0.3), T(0.7), T(0.1000004)]
            eps_sorted = foldl(
                (a, b) -> PBO.relaxedgcd(a, b; tol = T(1e-6)),
                sort(vals),
            )
            all_perms = ((1, 2, 3), (1, 3, 2), (2, 1, 3), (2, 3, 1), (3, 1, 2), (3, 2, 1))
            for perm in all_perms
                g = PBO.PBF{VI,T}(x => vals[perm[1]], y => vals[perm[2]], z => vals[perm[3]])
                ToQUBO.Compiler._discretize!(g; stable = true)
                @test g[x] == round(vals[perm[1]] / eps_sorted; digits = 0)
                @test g[y] == round(vals[perm[2]] / eps_sorted; digits = 0)
                @test g[z] == round(vals[perm[3]] / eps_sorted; digits = 0)
            end

            # Mixed-sign multi-term fractional residual reduces identically across all 6 permutations.
            mixed_vals = T[T(-0.3), T(0.7), T(-0.1000004)]
            eps_mixed = foldl(
                (a, b) -> PBO.relaxedgcd(a, b; tol = T(1e-6)),
                sort(mixed_vals),
            )
            for perm in all_perms
                gm = PBO.PBF{VI,T}(
                    x => mixed_vals[perm[1]],
                    y => mixed_vals[perm[2]],
                    z => mixed_vals[perm[3]],
                )
                ToQUBO.Compiler._discretize!(gm; stable = true)
                @test gm[x] == round(mixed_vals[perm[1]] / eps_mixed; digits = 0)
                @test gm[y] == round(mixed_vals[perm[2]] / eps_mixed; digits = 0)
                @test gm[z] == round(mixed_vals[perm[3]] / eps_mixed; digits = 0)
            end

            # Strict PBO.discretize! parity on single-term residuals (including negative).
            single = PBO.PBF{VI,T}(x => T(-0.5))
            single_ref = copy(single)
            ToQUBO.Compiler._discretize!(single; stable = true)
            PBO.discretize!(single_ref)
            @test single == single_ref

            # Non-finite coefficients fall back cleanly to PBO.discretize! to preserve
            # its non-finite relaxed-GCD behavior.
            g_nf = PBO.PBF{VI,T}(x => T(0.5), y => T(Inf))
            g_ref = copy(g_nf)
            ToQUBO.Compiler._discretize!(g_nf; stable = true)
            PBO.discretize!(g_ref)
            @test isequal(Dict(g_nf), Dict(g_ref))
        end

        # Coefficients that round to zero are dropped from the PBF in both modes.
        let
            x, y = VI(1), VI(2)
            g_stable = PBO.PBF{VI,Float64}(1.0, x => 1e-7, y => 1.0)
            g_default = copy(g_stable)
            ToQUBO.Compiler._discretize!(g_stable; stable = true)
            ToQUBO.Compiler._discretize!(g_default; stable = false)
            @test g_stable == g_default
            @test length(g_stable) == 2
            @test !haskey(g_stable, PBO.Term((x,)))
            @test g_stable[y] == 1.0
            @test g_stable[nothing] == 1.0
        end

        # Direct certification call-site regression: on the exact dyadic triple
        # (1.0, 0.5 + 2^-18, 2^-18), sorted relaxedgcd yields the exact common step
        # 2^-18 while unsorted orders can fail exactness. StableCompilation() must
        # certify every variable-coefficient permutation under ObjectiveRangePenalty().
        let
            d = 2.0^-18
            perms = (
                [1.0, 0.5 + d, d],
                [0.5 + d, d, 1.0],
                [d, 1.0, 0.5 + d],
                [1.0, d, 0.5 + d],
                [0.5 + d, 1.0, d],
                [d, 0.5 + d, 1.0],
            )
            function compile_dyadic_cert(coeffs; stable::Bool)
                model = ToQUBO.Optimizer{Float64}()
                vars = MOI.add_variables(model, 3)
                foreach(v -> MOI.add_constraint(model, v, MOI.ZeroOne()), vars)
                ci = MOI.add_constraint(
                    model,
                    MOI.ScalarAffineFunction(MOI.ScalarAffineTerm.(coeffs, vars), 0.0),
                    MOI.EqualTo(0.0),
                )
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, vars[1])], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), true)
                MOI.set(model, Attributes.StableCompilation(), stable)
                MOI.set(model, Attributes.PenaltyPolicy(), Attributes.ObjectiveRangePenalty())
                MOI.optimize!(model)
                meta = MOI.get(model, Attributes.PenaltyPolicyMetadata())
                return (;
                    certified = meta["sufficient_bound"]["certified"],
                    fallbacks = meta["fallbacks"],
                    penalty = MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci),
                )
            end

            unstable_certs = [compile_dyadic_cert(p; stable = false).certified for p in perms]
            @test any(!, unstable_certs)

            stable_results = [compile_dyadic_cert(p; stable = true) for p in perms]
            @test all(r -> r.certified && isempty(r.fallbacks), stable_results)
            @test length(unique(r.penalty for r in stable_results)) == 1
        end

        # Layout-invariance smoke test for approximate fractional residuals under
        # heuristic and objective-range penalty policies.
        for policy in (Attributes.UBPositivePenalty(), Attributes.ObjectiveRangePenalty())
            function compile_certified_fractional(extra_count)
                model = ToQUBO.Optimizer{Float64}()
                vars = MOI.add_variables(model, 3 + extra_count)
                foreach(v -> MOI.add_constraint(model, v, MOI.ZeroOne()), vars)
                x, y, z = vars[1:3]
                extra = vars[4:end]
                linear = MOI.ScalarAffineTerm.([0.3, 0.7, 0.1000004], [x, y, z])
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
                MOI.set(model, Attributes.StableCompilation(), true)
                MOI.set(model, Attributes.PenaltyPolicy(), policy)
                MOI.optimize!(model)
                meta = MOI.get(model, Attributes.PenaltyPolicyMetadata())
                return (;
                    terms = Dict(Tuple(v.value for v in ω) => c for (ω, c) in model.g[ci]),
                    penalty = MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci),
                    legacy_gap = meta["legacy_objective_gap"],
                    inferred = meta["inferred_penalties"]["constraints"],
                    fallbacks = meta["fallbacks"],
                    certified = meta["sufficient_bound"]["certified"],
                )
            end

            plain = compile_certified_fractional(0)
            expanded = compile_certified_fractional(128)
            @test plain == expanded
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
    end

    return nothing
end
