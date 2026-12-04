function test_compiler_constraints_quadratic()
    n = 3
    A = [
        -1.0  2.0  2.0
         2.0 -1.0  2.0
         2.0  2.0 -1.0
    ]
    b = 6.0

    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), n))

    ToQUBO.Compiler.variables!(model, arch)

    f = MOI.ScalarQuadraticFunction{Float64}(
        [MOI.ScalarQuadraticTerm(A[i, j], x[i], x[j]) for i = 1:n for j = 1:n if i != j],
        [MOI.ScalarAffineTerm(A[i, i] / 2.0, x[i]) for i = 1:n],
        0.0,
    )
    s = MOI.EqualTo{Float64}(b)
    c = MOI.add_constraint(model.source_model, f, s)
    g = ToQUBO.Compiler.constraint(model, c, f, s, arch)

    h = ToQUBO.PBO.PBF{VI,Float64}()

    ToQUBO.Compiler.parse!(model, h, f, s, arch)

    @test h == PBO.PBF{VI,Float64}(
        -6.0,
        x[1] => -0.5,
        x[2] => -0.5,
        x[3] => -0.5,
        [x[1], x[2]] => 4.0,
        [x[1], x[3]] => 4.0,
        [x[2], x[3]] => 4.0,
    )

    @test g == PBO.PBF{VI,Float64}(
        144.0,
        x[1] => 25.0,
        x[2] => 25.0,
        x[3] => 25.0,
        [x[1], x[2]] => -158.0,
        [x[1], x[3]] => -158.0,
        [x[2], x[3]] => -158.0,
        [x[1], x[2], x[3]] => 336.0,
    )

    return nothing
end

function test_compiler_constraints_linear_penalty()
    model = ToQUBO.Virtual.Model{Float64}()
    arch = ToQUBO.Compiler.GenericArchitecture()
    x, _ = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))

    ToQUBO.Compiler.variables!(model, arch)

    f = MOI.ScalarAffineFunction{Float64}(
        [
            MOI.ScalarAffineTerm(1.0, x[1]),
            MOI.ScalarAffineTerm(1.0, x[2]),
        ],
        0.0,
    )
    s = MOI.EqualTo{Float64}(1.0)
    c = MOI.add_constraint(model.source_model, f, s)

    g_quadratic = ToQUBO.Compiler.constraint(model, c, f, s, arch)

    @test g_quadratic == PBO.PBF{VI,Float64}(
        1.0,
        x[1] => -1.0,
        x[2] => -1.0,
        [x[1], x[2]] => 2.0,
    )

    MOI.set(
        model,
        Attributes.DefaultConstraintEncodingMethod(),
        Attributes.LinearPenalty(),
    )

    g_linear = ToQUBO.Compiler.constraint(model, c, f, s, arch)

    @test g_linear == PBO.PBF{VI,Float64}(
        -1.0,
        x[1] => 1.0,
        x[2] => 1.0,
    )
    @test MOI.get(model, Attributes.Quadratize()) === false

    MOI.set(
        model,
        Attributes.ConstraintEncodingMethod(),
        c,
        Attributes.QuadraticPenalty(),
    )

    g_override = ToQUBO.Compiler.constraint(model, c, f, s, arch)

    @test g_override == g_quadratic

    return nothing
end

function test_compiler_constraints_linear_penalty_requires_hint()
    model = ToQUBO.Optimizer{Float64}()
    x     = [MOI.add_variable(model) for _ = 1:2]

    for xi in x
        MOI.add_constraint(model, xi, MOI.ZeroOne())
    end

    f = MOI.ScalarAffineFunction{Float64}(
        [
            MOI.ScalarAffineTerm(1.0, x[1]),
            MOI.ScalarAffineTerm(1.0, x[2]),
        ],
        0.0,
    )
    c = MOI.add_constraint(model, f, MOI.EqualTo{Float64}(1.0))

    MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
    MOI.set(
        model,
        MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
        MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0),
    )
    MOI.set(
        model,
        Attributes.DefaultConstraintEncodingMethod(),
        Attributes.LinearPenalty(),
    )

    @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
    @test MOI.get(model, MOI.RawStatusString()) ==
          "Missing linear constraint penalty hint"

    MOI.set(model, Attributes.ConstraintEncodingPenaltyHint(), c, -2.0)
    MOI.optimize!(model)

    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
    @test MOI.get(model, Attributes.ConstraintEncodingPenalty(), c) == -2.0

    return nothing
end

function test_compiler_constraints_sign_definite_penalty()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))

    ToQUBO.Compiler.variables!(model, arch)

    f_affine = MOI.ScalarAffineFunction{Float64}(
        [
            MOI.ScalarAffineTerm(1.0, x[1]),
            MOI.ScalarAffineTerm(1.0, x[2]),
        ],
        0.0,
    )
    s_affine = MOI.EqualTo{Float64}(0.0)
    c_affine = MOI.add_constraint(model.source_model, f_affine, s_affine)

    @test ToQUBO.Compiler.constraint(model, c_affine, f_affine, s_affine, arch) ==
          PBO.PBF{VI,Float64}(
              x[1] => 1.0,
              x[2] => 1.0,
          )

    s_affine_lt = MOI.LessThan{Float64}(0.0)
    c_affine_lt = MOI.add_constraint(model.source_model, f_affine, s_affine_lt)

    @test ToQUBO.Compiler.constraint(model, c_affine_lt, f_affine, s_affine_lt, arch) ==
          PBO.PBF{VI,Float64}(
              x[1] => 1.0,
              x[2] => 1.0,
          )

    f_negative = MOI.ScalarAffineFunction{Float64}(
        [
            MOI.ScalarAffineTerm(-1.0, x[1]),
            MOI.ScalarAffineTerm(-1.0, x[2]),
        ],
        0.0,
    )
    s_negative = MOI.GreaterThan{Float64}(0.0)
    c_negative = MOI.add_constraint(model.source_model, f_negative, s_negative)

    @test ToQUBO.Compiler.constraint(model, c_negative, f_negative, s_negative, arch) ==
          PBO.PBF{VI,Float64}(
              x[1] => 1.0,
              x[2] => 1.0,
          )

    f_quadratic = MOI.ScalarQuadraticFunction{Float64}(
        [MOI.ScalarQuadraticTerm(1.0, x[1], x[2])],
        [MOI.ScalarAffineTerm(1.0, x[3])],
        0.0,
    )
    s_quadratic = MOI.EqualTo{Float64}(0.0)
    c_quadratic = MOI.add_constraint(model.source_model, f_quadratic, s_quadratic)

    @test ToQUBO.Compiler.constraint(model, c_quadratic, f_quadratic, s_quadratic, arch) ==
          PBO.PBF{VI,Float64}(
              x[3] => 1.0,
              [x[1], x[2]] => 1.0,
          )
    @test MOI.get(model, Attributes.Quadratize()) === false

    s_quadratic_lt = MOI.LessThan{Float64}(0.0)
    c_quadratic_lt = MOI.add_constraint(model.source_model, f_quadratic, s_quadratic_lt)
    g_quadratic_lt = ToQUBO.Compiler.constraint(
        model,
        c_quadratic_lt,
        f_quadratic,
        s_quadratic_lt,
        arch,
    )

    @test g_quadratic_lt ==
          PBO.PBF{VI,Float64}(
              x[3] => 1.0,
              [x[1], x[2]] => 1.0,
          )

    return nothing
end

function test_compiler_constraints_quadratic_greater_than_always_feasible()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))

    ToQUBO.Compiler.variables!(model, arch)

    f = MOI.ScalarQuadraticFunction{Float64}(
        [MOI.ScalarQuadraticTerm(1.0, x[1], x[2])],
        [MOI.ScalarAffineTerm(1.0, x[1])],
        1.0,
    )
    s = MOI.GreaterThan{Float64}(0.0)
    c = MOI.add_constraint(model.source_model, f, s)

    @test_logs (:warn, r"Always-feasible constraint detected") begin
        @test ToQUBO.Compiler.constraint(model, c, f, s, arch) === nothing
    end

    return nothing
end

struct _QuadraticGuardTestArchitecture <: QUBOTools.AbstractArchitecture end

function test_compiler_quadratic_inequality_bound_rounding()
    limit = 2.0^54
    arch = ToQUBO.Compiler.GenericArchitecture()
    for discretize in (false, true), σ in (1.0, -1.0), diagonal in (false, true)
        function fixture((quadratic, affine), margin, ignore_feasible)
            model = ToQUBO.Optimizer{Float64}()
            (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
            quad_term = MOI.ScalarQuadraticTerm(σ * quadratic, diagonal ? y : x, y)
            affine_term = MOI.ScalarAffineTerm(σ * affine, y)
            f = MOI.ScalarQuadraticFunction([quad_term], [affine_term], 0.0)
            rhs = σ * (limit + margin)
            s = σ > 0 ? MOI.LessThan(rhs) : MOI.GreaterThan(rhs)
            ci = MOI.add_constraint(model, f, s)
            obj = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(-1.0, x), MOI.ScalarAffineTerm(-1.0, y)],
                0.0,
            )
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(model, MOI.ObjectiveFunction{typeof(obj)}(), obj)
            MOI.set(model, Attributes.Discretize(), discretize)
            MOI.set(model, Attributes.IgnoreFeasibleConstraints(), ignore_feasible)
            MOI.set(model, Attributes.Warnings(), false)
            return model, ci
        end

        # Both bilinear rows violate the exact bound by one at (1, 1). If
        # the small term is visited after the two large terms cancel, swap
        # the magnitudes between the same two monomials. The diagonal row
        # instead loses the unit term while the residual is constructed.
        variants = diagonal ? ((2.0 * limit, 1.0),) : ((1.0, limit), (limit, 1.0))
        choice = findfirst(variants) do coefficients
            probe, ci = fixture(coefficients, 0.0, true)
            ToQUBO.Compiler.variables!(probe, arch)
            f = MOI.get(probe, MOI.ConstraintFunction(), ci)
            s = MOI.get(probe, MOI.ConstraintSet(), ci)
            g = ToQUBO.Compiler._parse(probe, f, s, arch)
            discretize && ToQUBO.Compiler._discretize!(g)
            l, u = PBO.bounds(g)
            return σ > 0 ? u <= 0 : l >= 0
        end
        @test !isnothing(choice)
        isnothing(choice) && continue

        for (margin, ignore_feasible) in ((0.0, true), (0.0, false), (4.0, true), (4.0, false))
            model, ci = fixture(variants[choice], margin, ignore_feasible)
            if iszero(margin)
                err = try
                    MOI.optimize!(model)
                    nothing
                catch e
                    e
                end
                @test err isa ToQUBO.Compiler.CompilationError
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin("Quadratic inequality redundancy", MOI.get(model, MOI.RawStatusString()))
                msg = sprint(showerror, err)
                @test occursin("quadratic inequality $(ci.value) in exact", msg)
                @test occursin(
                    σ > 0 ? "conservative exact upper bound" : "conservative exact lower bound",
                    msg,
                )
            else
                MOI.optimize!(model)
                if ignore_feasible
                    @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
                    metadata = MOI.get(model, Attributes.PenaltyPolicyMetadata())
                    @test metadata["sufficient_bound"]["certified"] === true
                else
                    @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
                end
            end
        end

        # Verify MOI.Interval delegation (both compiler-direct and bridged MOI paths)
        # for finite violating and redundant endpoints.
        if !diagonal && !discretize
            for margin in (0.0, 4.0)
                model = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                quad_term = MOI.ScalarQuadraticTerm(σ * variants[choice][1], x, y)
                affine_term = MOI.ScalarAffineTerm(σ * variants[choice][2], y)
                f = MOI.ScalarQuadraticFunction([quad_term], [affine_term], 0.0)
                rhs = σ * (limit + margin)
                s_int = σ > 0 ? MOI.Interval(-2.0^60, rhs) : MOI.Interval(rhs, 2.0^60)
                ci_int = MOI.ConstraintIndex{typeof(f),typeof(s_int)}(1)
                MOI.set(model, Attributes.Discretize(), discretize)
                MOI.set(model, Attributes.Warnings(), false)
                ToQUBO.Compiler.variables!(model, arch)
                if iszero(margin)
                    @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler.constraint(
                        model, ci_int, f, s_int, arch,
                    )
                    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                    @test occursin(
                        "Quadratic inequality redundancy",
                        MOI.get(model, MOI.RawStatusString()),
                    )
                else
                    @test isnothing(
                        ToQUBO.Compiler.constraint(model, ci_int, f, s_int, arch),
                    )
                end

                bridged = MOI.Bridges.Constraint.SplitInterval{Float64}(ToQUBO.Optimizer{Float64}())
                (bx, by), _ = MOI.add_constrained_variables(bridged, fill(MOI.ZeroOne(), 2))
                bf = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(σ * variants[choice][1], bx, by)],
                    [MOI.ScalarAffineTerm(σ * variants[choice][2], by)],
                    0.0,
                )
                MOI.add_constraint(bridged, bf, s_int)
                bobj = MOI.ScalarAffineFunction(
                    [MOI.ScalarAffineTerm(-1.0, bx), MOI.ScalarAffineTerm(-1.0, by)],
                    0.0,
                )
                MOI.set(bridged, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(bridged, MOI.ObjectiveFunction{typeof(bobj)}(), bobj)
                MOI.set(bridged, Attributes.Discretize(), discretize)
                MOI.set(bridged, Attributes.Warnings(), false)
                if iszero(margin)
                    @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(bridged)
                    @test MOI.get(bridged, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                    @test occursin(
                        "Quadratic inequality redundancy",
                        MOI.get(bridged, MOI.RawStatusString()),
                    )
                else
                    MOI.optimize!(bridged)
                    @test MOI.get(bridged, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"] === true
                end
            end
        end
    end

    # Vacuous infinite bounds and benign encoded integer rows continue to compile and omit.
    @testset "Vacuous infinite bounds and encoded integer control" begin
        for set in (MOI.LessThan(Inf), MOI.GreaterThan(-Inf))
            model = ToQUBO.Optimizer{Float64}()
            (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
            f = MOI.ScalarQuadraticFunction(
                [MOI.ScalarQuadraticTerm(1.0, x, y)],
                [MOI.ScalarAffineTerm(limit, y)],
                0.0,
            )
            ci = MOI.add_constraint(model, f, set)
            obj = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(-1.0, x), MOI.ScalarAffineTerm(-1.0, y)],
                0.0,
            )
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(model, MOI.ObjectiveFunction{typeof(obj)}(), obj)
            MOI.set(model, Attributes.Discretize(), false)
            MOI.set(model, Attributes.Warnings(), false)
            MOI.optimize!(model)
            @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
        end

        # Vacuous lower endpoint on compiler-direct MOI.Interval(-Inf, limit + 4.0)
        let
            model = ToQUBO.Optimizer{Float64}()
            (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
            f = MOI.ScalarQuadraticFunction(
                [MOI.ScalarQuadraticTerm(1.0, x, y)],
                [MOI.ScalarAffineTerm(limit, y)],
                0.0,
            )
            s_inf = MOI.Interval(-Inf, limit + 4.0)
            ci_inf = MOI.ConstraintIndex{typeof(f),typeof(s_inf)}(1)
            MOI.set(model, Attributes.Discretize(), false)
            MOI.set(model, Attributes.Warnings(), false)
            ToQUBO.Compiler.variables!(model, arch)
            @test isnothing(ToQUBO.Compiler.constraint(model, ci_inf, f, s_inf, arch))
        end

        # Benign retained redundant quadratic inequality compiles cleanly.
        let
            model = ToQUBO.Optimizer{Float64}()
            (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
            f = MOI.ScalarQuadraticFunction(
                [MOI.ScalarQuadraticTerm(1.0, x, y)],
                [MOI.ScalarAffineTerm(4.0, y)],
                0.0,
            )
            ci = MOI.add_constraint(model, f, MOI.LessThan(8.0))
            obj = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(-1.0, x), MOI.ScalarAffineTerm(-1.0, y)],
                0.0,
            )
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(model, MOI.ObjectiveFunction{typeof(obj)}(), obj)
            MOI.set(model, Attributes.IgnoreFeasibleConstraints(), false)
            MOI.set(model, Attributes.Warnings(), false)
            MOI.optimize!(model)
            @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
        end

        # Encoded non-binary integer variable with a genuinely redundant quadratic bound.
        model = ToQUBO.Optimizer{Float64}()
        x = MOI.add_variable(model)
        y, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())
        MOI.add_constraint(model, x, MOI.Integer())
        MOI.add_constraint(model, x, MOI.Interval(0.0, 3.0))
        f = MOI.ScalarQuadraticFunction([MOI.ScalarQuadraticTerm(1.0, x, y)], MOI.ScalarAffineTerm{Float64}[], 0.0)
        ci = MOI.add_constraint(model, f, MOI.LessThan(10.0))
        obj = MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, x), MOI.ScalarAffineTerm(-1.0, y)], 0.0)
        MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(model, MOI.ObjectiveFunction{typeof(obj)}(), obj)
        MOI.set(model, Attributes.Warnings(), false)
        MOI.optimize!(model)
        @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
        @test MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"] === true
    end

    # Custom architecture bypasses the guard; indicator context is guarded against false omission.
    @testset "Guard bypass for custom architecture and indicator protection" begin
        model = ToQUBO.Optimizer{Float64}()
        (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
        f = MOI.ScalarQuadraticFunction(
            [MOI.ScalarQuadraticTerm(1.0, x, y)],
            [MOI.ScalarAffineTerm(limit, y)],
            0.0,
        )
        s = MOI.LessThan(limit)
        ci = MOI.add_constraint(model, f, s)
        ToQUBO.Compiler.variables!(model, arch)
        @test isnothing(
            ToQUBO.Compiler._verify_native_quadratic_redundancy!(
                model,
                ci,
                f,
                s,
                _QuadraticGuardTestArchitecture(),
                ToQUBO.Compiler._DIRECT_CONSTRAINT,
            ),
        )
        @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_native_quadratic_redundancy!(
            model,
            ci,
            f,
            s,
            arch,
            ToQUBO.Compiler._IndicatorConstraintContext(),
        )
    end

    # Non-finite source coefficients with a finite bound exercise the exact-rational
    # conversion failure diagnostic rather than silently omitting the row.
    @testset "Unconvertible exact rational source diagnostic" begin
        model = ToQUBO.Optimizer{Float64}()
        (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
        f = MOI.ScalarQuadraticFunction(
            [MOI.ScalarQuadraticTerm(-Inf, x, y)],
            MOI.ScalarAffineTerm{Float64}[],
            0.0,
        )
        ci = MOI.add_constraint(model, f, MOI.LessThan(1.0))
        obj = MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, x)], 0.0)
        MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(model, MOI.ObjectiveFunction{typeof(obj)}(), obj)
        MOI.set(model, Attributes.Discretize(), false)
        MOI.set(model, Attributes.Warnings(), false)
        err = try
            MOI.optimize!(model)
            nothing
        catch e
            e
        end
        @test err isa ToQUBO.Compiler.CompilationError
        @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
        @test occursin("Quadratic inequality redundancy", MOI.get(model, MOI.RawStatusString()))
        msg = sprint(showerror, err)
        @test occursin("quadratic inequality $(ci.value) in exact", msg)
        @test occursin("could not be converted to exact rationals", msg)
    end

    return nothing
end

function test_compiler_constraints_feasibility_actions()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))

    ToQUBO.Compiler.variables!(model, arch)

    feasible_f = MOI.ScalarAffineFunction{Float64}(
        [MOI.ScalarAffineTerm(1.0, x[1])],
        0.0,
    )
    feasible_s = MOI.LessThan{Float64}(1.0)
    feasible_c = MOI.add_constraint(model.source_model, feasible_f, feasible_s)

    @test_logs (:warn, r"Always-feasible constraint detected") begin
        @test ToQUBO.Compiler.constraint(
            model,
            feasible_c,
            feasible_f,
            feasible_s,
            arch,
        ) === nothing
    end

    MOI.set(model, Attributes.IgnoreFeasibleConstraints(), false)

    feasible_penalty = nothing
    @test_logs (:warn, r"Always-feasible constraint detected") begin
        feasible_penalty = ToQUBO.Compiler.constraint(
            model,
            feasible_c,
            feasible_f,
            feasible_s,
            arch,
        )
    end
    @test feasible_penalty !== nothing
    @test haskey(model.slack, feasible_c)

    infeasible_f = MOI.ScalarAffineFunction{Float64}(
        [MOI.ScalarAffineTerm(1.0, x[2])],
        1.0,
    )
    infeasible_s = MOI.LessThan{Float64}(0.0)
    infeasible_c = MOI.add_constraint(model.source_model, infeasible_f, infeasible_s)

    infeasible_penalty = nothing
    @test_logs (:warn, r"Infeasible constraint detected") begin
        infeasible_penalty = ToQUBO.Compiler.constraint(
            model,
            infeasible_c,
            infeasible_f,
            infeasible_s,
            arch,
        )
    end
    @test infeasible_penalty == PBO.PBF{VI,Float64}(1.0, x[2] => 1.0)
    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OPTIMIZE_NOT_CALLED

    return nothing
end

struct _ScaledAffineTestArchitecture <: QUBOTools.AbstractArchitecture end

function ToQUBO.Compiler.parse!(
    model::ToQUBO.Optimizer{T},
    g::PBO.PBF{VI,T},
    f::MOI.ScalarAffineFunction{T},
    s::MOI.LessThan{T},
    ::_ScaledAffineTestArchitecture,
) where {T}
    ToQUBO.Compiler.parse!(model, g, f, s, ToQUBO.Compiler.GenericArchitecture())
    map!(c -> 2c, g)
    return nothing
end

function test_compiler_affine_inequality_bound_rounding()
    @testset "Affine inequality bound rounding" begin
        function fixture(
            weights, constant, set;
            order = eachindex(weights),
            ignore = true,
            stable = true,
            penalty_method = nothing,
            slack_bits = nothing,
        )
            model = ToQUBO.Optimizer{Float64}()
            vars, _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), length(weights)))
            f = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(weights[i], vars[i]) for i in order],
                constant,
            )
            ci = MOI.add_constraint(model, f, set)
            objective =
                MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, x) for x in vars], 0.0)
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(model, MOI.ObjectiveFunction{typeof(objective)}(), objective)
            MOI.set(model, Attributes.StableCompilation(), stable)
            MOI.set(model, Attributes.IgnoreFeasibleConstraints(), ignore)
            MOI.set(model, Attributes.Warnings(), false)
            MOI.set(model, Attributes.PenaltyIncumbent(), Dict(x => 0 for x in vars))
            if !isnothing(penalty_method)
                MOI.set(model, Attributes.ConstraintEncodingMethod(), ci, penalty_method)
                MOI.set(model, Attributes.ConstraintEncodingPenaltyHint(), ci, 3.0)
            end
            if !isnothing(slack_bits)
                MOI.set(model, Attributes.Discretize(), false)
                MOI.set(model, Attributes.SlackVariableEncodingBits(), ci, slack_bits)
            end
            return model, ci
        end

        function check_only_all_ones_is_forbidden(model, ci, n)
            MOI.optimize!(model)
            @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
            metadata = MOI.get(model, Attributes.PenaltyPolicyMetadata())
            @test metadata["sufficient_bound"]["certified"] === true
            @test metadata["incumbent"]["representable"] === true
            @test metadata["incumbent"]["zero_penalty"] === true
            target = MOI.get(model, Attributes.TargetModel())
            n_target = MOI.get(target, MOI.NumberOfVariables())
            @test n_target <= n + 3
            n_target <= n + 3 || return

            entries = _enumerate_compiled_hamiltonian(model)
            feasible = Set(e.decoded for e in entries if e.zero_penalty)
            @test length(feasible) == (1 << n) - 1
            @test !(ntuple(_ -> 1, n) in feasible)
            @test minimum(e.energy for e in entries) == 1 - n
            @test all(e.zero_penalty for e in entries if e.energy == 1 - n)
        end

        large = 2.0^54
        for weights in ([1.0, large], [large, 1.0]), stable in (false, true),
            order in (1:2, 2:-1:1)
            model, ci = fixture(weights, -large, MOI.LessThan(0.0); stable, order)
            check_only_all_ones_is_forbidden(model, ci, 2)
        end

        for (weights, constant, set) in (
            ([-1.0, -large], large, MOI.GreaterThan(0.0)),
            ([large], 1.0, MOI.LessThan(large)),
            ([large, 1.0, 1.0, 1.0, 1.0, 1.0], -(large + 4), MOI.LessThan(0.0)),
            ([ldexp(1.0, -60), ldexp(large, -60)], -ldexp(large, -60), MOI.LessThan(0.0)),
            ([large, large], -large, MOI.LessThan(0.0)),
        )
            model, ci = fixture(weights, constant, set)
            check_only_all_ones_is_forbidden(model, ci, length(weights))
        end

        model, ci = fixture([1.0, large], -large, MOI.LessThan(0.0); ignore = false)
        check_only_all_ones_is_forbidden(model, ci, 2)

        # Exercise repeated terms before the MOI model canonicalizes them.
        # The independent integer bound is inconclusive, so the rational
        # fallback must combine the terms without rounding.
        model, _ = fixture([1.0], 0.0, MOI.LessThan(0.0))
        x = only(MOI.get(model, MOI.ListOfVariableIndices()))
        arch = ToQUBO.Compiler.GenericArchitecture()
        ToQUBO.Compiler.variables!(model, arch)
        repeated = MOI.ScalarAffineFunction(
            [MOI.ScalarAffineTerm(w, x) for w in (large, 1.0, -large)], 0.0,
        )
        required = ToQUBO.Compiler._inequality_residual(model, repeated, MOI.LessThan(0.0), arch)
        @test !isnothing(required.recovered)
        @test required.bounds == (0.0, 1.0)
        redundant = ToQUBO.Compiler._inequality_residual(model, repeated, MOI.LessThan(1.0), arch)
        @test isnothing(redundant.recovered)
        @test redundant.bounds[2] <= 0

        model, ci = fixture([1.0, large], -large, MOI.LessThan(1.0))
        MOI.optimize!(model)
        @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
        @test MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]

        for (weights, offset, set) in (
            ([large, 6.0, 6.0], -(large + 12), MOI.LessThan(0.0)),
            ([6.0, large, 6.0], -(large + 12), MOI.LessThan(0.0)),
            ([-large, -6.0, -6.0], large + 12, MOI.GreaterThan(0.0)),
            ([-6.0, -large, -6.0], large + 12, MOI.GreaterThan(0.0)),
        )
            model, ci = fixture(weights, offset, set)
            MOI.optimize!(model)
            @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
            @test MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]
            target = MOI.get(model, Attributes.TargetModel())
            @test MOI.get(target, MOI.NumberOfVariables()) == 3

            retained, _ = fixture(weights, offset, set; ignore = false)
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(retained)
            @test MOI.get(retained, MOI.RawStatusString()) == "Unrepresentable affine inequality"
        end

        model, ci = fixture(
            [large, 6.0, 6.0], -(large + 12), MOI.LessThan(0.0);
            penalty_method = Attributes.UnbalancedPenalty(),
        )
        MOI.optimize!(model)
        @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))

        # The affine parser can lose a constant before the bound is computed.
        # Here the rounded residual has a clearly positive upper endpoint.
        model, ci = fixture([28.0, large], 1.0, MOI.LessThan(large))
        MOI.optimize!(model)
        @test MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]
        target = MOI.get(model, Attributes.TargetModel())
        n_target = MOI.get(target, MOI.NumberOfVariables())
        @test n_target <= 7
        if n_target <= 7
            entries = _enumerate_compiled_hamiltonian(model)
            @test Set(e.decoded for e in entries if e.zero_penalty) == Set([(0, 0), (1, 0)])
            @test minimum(e.energy for e in entries) == -1
        end

        # A partially rounded constant can escape the near-zero bound
        # check. The exact residual at (0, 1, 1) is one.
        model, _ = fixture([41.0, large, 4.0], -3.0, MOI.LessThan(large))
        MOI.optimize!(model)
        metadata = MOI.get(model, Attributes.PenaltyPolicyMetadata())
        @test metadata["sufficient_bound"]["certified"]
        target = MOI.get(model, Attributes.TargetModel())
        n_target = MOI.get(target, MOI.NumberOfVariables())
        @test n_target <= 9
        if n_target <= 9
            entries = _enumerate_compiled_hamiltonian(model)
            zero_states = Set(e.decoded for e in entries if e.zero_penalty)
            @test zero_states == Set([(0, 0, 0), (1, 0, 0), (0, 0, 1), (1, 0, 1), (0, 1, 0)])
            @test minimum(e.energy for e in entries) == -2
        end

        # The variable expansion offset itself can round in multiplication.
        product_model = ToQUBO.Optimizer{Float64}()
        y, _ = MOI.add_constrained_variable(product_model, MOI.Integer())
        w, _ = MOI.add_constrained_variable(product_model, MOI.ZeroOne())
        MOI.add_constraint(product_model, y, MOI.Interval(3.0, 4.0))
        c = 2.0^52 + 3.0
        row = MOI.ScalarAffineFunction(
            [MOI.ScalarAffineTerm(c, y), MOI.ScalarAffineTerm(-c, w)], 0.0,
        )
        MOI.add_constraint(product_model, row, MOI.LessThan(3.0 * 2.0^52 + 8.0))
        objective = MOI.ScalarAffineFunction(
            [MOI.ScalarAffineTerm(-1.0, y), MOI.ScalarAffineTerm(-1.0, w)], 0.0,
        )
        MOI.set(product_model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(product_model, MOI.ObjectiveFunction{typeof(objective)}(), objective)
        MOI.set(product_model, Attributes.Warnings(), false)
        MOI.optimize!(product_model)
        @test MOI.get(product_model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]
        target = MOI.get(product_model, Attributes.TargetModel())
        n_target = MOI.get(target, MOI.NumberOfVariables())
        @test n_target <= 3
        if n_target <= 3
            entries = _enumerate_compiled_hamiltonian(product_model)
            @test Set(e.decoded for e in entries if e.zero_penalty) == Set([(3, 1)])
            @test minimum(e.energy for e in entries) == -4
        end

        shifted = ToQUBO.Optimizer{Float64}()
        y, _ = MOI.add_constrained_variable(shifted, MOI.Integer())
        MOI.add_constraint(shifted, y, MOI.Interval(1.0, 2.0))
        row = MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, y)], large)
        MOI.add_constraint(shifted, row, MOI.LessThan(large))
        MOI.set(shifted, Attributes.ErrorInfeasibleConstraints(), true)
        MOI.set(shifted, Attributes.Warnings(), false)
        @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(shifted)
        @test MOI.get(shifted, Attributes.CompilationStatus()) == MOI.INFEASIBLE

        model, _ = fixture(
            [-large], large, MOI.LessThan(-1.0);
            penalty_method = Attributes.UnbalancedPenalty(),
        )
        MOI.set(model, Attributes.ErrorInfeasibleConstraints(), true)
        @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
        @test MOI.get(model, Attributes.CompilationStatus()) == MOI.INFEASIBLE

        # Both old and exact bounds say redundant, but explicit retention
        # still needs the original offset and its exact slack range.
        retained = ToQUBO.Optimizer{Float64}()
        y, _ = MOI.add_constrained_variable(retained, MOI.Integer())
        MOI.add_constraint(retained, y, MOI.Interval(1.0, 2.0))
        row = MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, y)], large)
        ci = MOI.add_constraint(retained, row, MOI.LessThan(large + 4.0))
        MOI.set(retained, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(retained, MOI.ObjectiveFunction{MOI.VariableIndex}(), y)
        MOI.set(retained, Attributes.IgnoreFeasibleConstraints(), false)
        MOI.set(retained, Attributes.Warnings(), false)
        MOI.optimize!(retained)
        slack = MOI.get(retained, Attributes.SlackVariableEncodingFunction(), ci)
        @test PBO.bounds(slack) == (0.0, 3.0)
        @test MOI.get(retained, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]

        # The lower endpoint can also round across zero. A nonquadratic
        # method must never turn that numerical uncertainty into infeasibility.
        for order in (1:5, 5:-1:1)
            model, _ = fixture(
                [-large, -1.0, -1.0, -1.0, -1.0], large + 4, MOI.LessThan(0.0);
                order, penalty_method = Attributes.UnbalancedPenalty(),
            )
            MOI.set(model, Attributes.ErrorInfeasibleConstraints(), true)
            try
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
            catch err
                @test err isa ToQUBO.Compiler.CompilationError
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
            end
        end

        # Preserve the existing parser dispatch for nondefault architectures.
        model, ci = fixture([1.0], 0.0, MOI.LessThan(0.0))
        MOI.set(model, Attributes.Architecture(), _ScaledAffineTestArchitecture())
        MOI.set(model, Attributes.Discretize(), false)
        MOI.optimize!(model)
        x = only(MOI.get(model, MOI.ListOfVariableIndices()))
        y = only(MOI.get(model, Attributes.VariableTargetVariables(), x))
        p = model.g[ci]
        @test p == PBO.PBF{VI,Float64}(y => 2.0)

        # Inexact parsing can falsely make an always-feasible row seem
        # infeasible. Retention must give the chosen method the exact residual.
        fixed = ToQUBO.Optimizer{Float64}()
        x, _ = MOI.add_constrained_variable(fixed, MOI.Integer())
        y, _ = MOI.add_constrained_variable(fixed, MOI.Integer())
        for v in (x, y)
            MOI.add_constraint(fixed, v, MOI.Interval(1.0, 1.0))
        end
        z, _ = MOI.add_constrained_variable(fixed, MOI.ZeroOne())
        row = MOI.ScalarAffineFunction(
            [MOI.ScalarAffineTerm(large, x), MOI.ScalarAffineTerm(-1.0, y)],
            -large,
        )
        ci = MOI.add_constraint(fixed, row, MOI.LessThan(-1.0))
        MOI.set(fixed, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(fixed, MOI.ObjectiveFunction{MOI.VariableIndex}(), z)
        MOI.set(fixed, Attributes.ConstraintEncodingMethod(), ci, Attributes.UnbalancedPenalty(1.0, 1.0))
        MOI.set(fixed, Attributes.ConstraintEncodingPenaltyHint(), ci, 1.0)
        MOI.set(fixed, Attributes.IgnoreFeasibleConstraints(), false)
        MOI.set(fixed, Attributes.ErrorInfeasibleConstraints(), true)
        MOI.set(fixed, Attributes.Warnings(), false)
        MOI.optimize!(fixed)
        @test MOI.get(fixed, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
        @test isempty(fixed.g[ci])

        # The rounded constant is a positive multiple of the exact one.
        # With discretization disabled the selected method needs its magnitude.
        MOI.set(fixed.source_model, MOI.ConstraintSet(), ci, MOI.LessThan(1.0))
        MOI.set(fixed, Attributes.Discretize(), false)
        MOI.optimize!(fixed)
        @test fixed.g[ci][nothing] == 2.0

        MOI.set(fixed, Attributes.ConstraintEncodingMethod(), ci, Attributes.QuadraticPenalty())
        MOI.set(fixed, Attributes.SlackVariableEncodingBits(), ci, 1)
        MOI.optimize!(fixed)
        slack = MOI.get(fixed, Attributes.SlackVariableEncodingFunction(), ci)
        @test PBO.bounds(slack) == (0.0, 2.0)

        # The other endpoint controls the linear shortcut for a lower bound.
        model, ci = fixture([1.0, large], -large, MOI.GreaterThan(0.0))
        MOI.optimize!(model)
        @test MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]["certified"]
        target = MOI.get(model, Attributes.TargetModel())
        n_target = MOI.get(target, MOI.NumberOfVariables())
        @test n_target == 3
        if n_target <= 3
            entries = _enumerate_compiled_hamiltonian(model)
            @test Set(e.decoded for e in entries if e.zero_penalty) == Set([(0, 1), (1, 1)])
            @test minimum(e.energy for e in entries) == -2
        end

        # An explicit approximate method still receives its original residual
        # when the disputed endpoint is nonredundant.
        model, ci = fixture(
            [1.0], 0.0, MOI.LessThan(prevfloat(1.0));
            penalty_method = Attributes.UnbalancedPenalty(),
        )
        MOI.set(model, Attributes.Discretize(), false)
        MOI.optimize!(model)
        @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))

        model, ci = fixture([1.0, large], -large, MOI.LessThan(0.0); slack_bits = 1)
        check_only_all_ones_is_forbidden(model, ci, 2)

        model, ci = fixture([1.0, large], -large, MOI.LessThan(0.0))
        MOI.set(model, Attributes.SlackVariableEncodingMethod(), ci, Encoding.DomainWall())
        MOI.optimize!(model)
        target = MOI.get(model, Attributes.TargetModel())
        n_target = MOI.get(target, MOI.NumberOfVariables())
        @test n_target == 3
        if n_target <= 3
            entries = _enumerate_compiled_hamiltonian(model)
            @test Set(e.decoded for e in entries if e.zero_penalty) ==
                  Set([(0, 0), (0, 1), (1, 0)])
            @test minimum(e.energy for e in entries) == -1
        end

        model, ci = fixture([12.0, large], -large, MOI.LessThan(0.0); slack_bits = 1)
        check_only_all_ones_is_forbidden(model, ci, 2)
        coarse, _ = fixture([large, 4.0, 4.0], -large, MOI.LessThan(4.0); slack_bits = 1)
        @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(coarse)
        @test MOI.get(coarse, MOI.RawStatusString()) == "Unrepresentable affine inequality"

        # Approximate slack on an unaffected residual is still allowed.
        model, ci = fixture([1.0, 1.0], 0.0, MOI.LessThan(1.25); slack_bits = 2)
        MOI.optimize!(model)
        @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))

        # A fine constant can lose the entire violation in the square even
        # when the parsed coefficients and both bounds are exact.
        for n in (1, 2)
            model, ci = fixture(fill(1.0, n), 0.0, MOI.LessThan(prevfloat(Float64(n)));
                slack_bits = 1)
            check_only_all_ones_is_forbidden(model, ci, n)
        end
        model, _ = fixture([1.0, 1.0], 0.0, MOI.LessThan(prevfloat(2.0)); slack_bits = 2)
        @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
        @test MOI.get(model, MOI.RawStatusString()) == "Unrepresentable affine inequality"

        # Without discretization the odd coefficient factor is still present
        # when squaring, despite the small span in GCD-normalized units.
        c = 2.0^26 + 1
        for (weights, constant, bits) in (
            ([c, 2c], -3c, 2),
            ([2.0^600], -2.0^600, 1),
            ([1.5 * 2.0^511], -1.5 * 2.0^511, 1),
        )
            model, _ = fixture(
                weights, constant, MOI.LessThan(0.0); ignore = false, slack_bits = bits,
            )
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
            @test MOI.get(model, MOI.RawStatusString()) == "Unrepresentable affine inequality"
        end

        for (c, bits) in ((2.0^511, 1), (2.0^-537, 1), (3.0 * 2.0^509, 2))
            model, ci = fixture([c], -c, MOI.LessThan(0.0); ignore = false, slack_bits = bits)
            # These coefficients fit, even though they need the range check.
            MOI.set(model, Attributes.ConstraintEncodingPenaltyHint(), ci, 1.0)
            MOI.optimize!(model)
            @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
            @test all(isfinite, values(model.g[ci]))
            entries = _enumerate_compiled_hamiltonian(model)
            @test Set(e.decoded for e in entries if e.zero_penalty) == Set([(0,), (1,)])
        end

        # One real slack bit cannot represent the intermediate lattice value.
        model, _ = fixture([large, 1.0, 1.0], -large, MOI.LessThan(1.0); slack_bits = 1)
        @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
        @test MOI.get(model, MOI.RawStatusString()) == "Unrepresentable affine inequality"

        for (weights, offset, method) in (
            ([1.0, large], -large, Attributes.UnbalancedPenalty()),
            ([1.0, large, 2.0^-500], -large, nothing),
            ([2.0^52, 2.0^106, 1.0], -2.0^106, nothing),
            ([2.0^120, 2.0^63 - 1024.0, 1023.0, 1.0], -2.0^120, nothing),
        )
            model, _ = fixture(weights, offset, MOI.LessThan(0.0); penalty_method = method)
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
            @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
            @test MOI.get(model, MOI.RawStatusString()) == "Unrepresentable affine inequality"
        end
    end
    return nothing
end

function test_compiler_constraints_strict_infeasible_status()
    function infeasible_model(constructor = nothing)
        model = ToQUBO.Optimizer{Float64}(constructor)
        x     = MOI.add_variable(model)

        MOI.add_constraint(model, x, MOI.ZeroOne())

        f = MOI.ScalarAffineFunction{Float64}(
            [MOI.ScalarAffineTerm(1.0, x)],
            1.0,
        )
        MOI.add_constraint(model, f, MOI.LessThan{Float64}(0.0))

        MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(
            model,
            MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
            MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0),
        )
        MOI.set(model, Attributes.ErrorInfeasibleConstraints(), true)

        return model
    end

    for model in (
        infeasible_model(),
        infeasible_model(ExactSampler.Optimizer),
    )
        @test_logs (:warn, r"Infeasible constraint detected") begin
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
        end
        @test MOI.get(model, Attributes.CompilationStatus()) == MOI.INFEASIBLE
        @test MOI.get(model, MOI.TerminationStatus()) == MOI.INFEASIBLE
        @test occursin("Infeasible constraint detected", MOI.get(model, MOI.RawStatusString()))
    end

    return nothing
end

function test_compiler_constraints_equality_feasibility_classification()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 1))

    ToQUBO.Compiler.variables!(model, arch)

    zero_f = MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0)
    zero_s = MOI.EqualTo{Float64}(0.0)
    zero_c = MOI.add_constraint(model.source_model, zero_f, zero_s)

    @test_logs (:warn, r"Always-feasible constraint detected") begin
        @test ToQUBO.Compiler.constraint(model, zero_c, zero_f, zero_s, arch) === nothing
    end

    infeasible_f = MOI.ScalarAffineFunction{Float64}(
        [MOI.ScalarAffineTerm(1.0, x[1])],
        0.0,
    )
    infeasible_s = MOI.EqualTo{Float64}(2.0)
    infeasible_c = MOI.add_constraint(model.source_model, infeasible_f, infeasible_s)

    infeasible_penalty = nothing
    @test_logs (:warn, r"Infeasible constraint detected") begin
        infeasible_penalty = ToQUBO.Compiler.constraint(
            model,
            infeasible_c,
            infeasible_f,
            infeasible_s,
            arch,
        )
    end
    @test infeasible_penalty !== nothing

    return nothing
end

function test_compiler_constraints_indicator_inner_infeasible_is_gated()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))

    ToQUBO.Compiler.variables!(model, arch)
    MOI.set(model, Attributes.ErrorInfeasibleConstraints(), true)

    f = MOI.VectorAffineFunction{Float64}(
        [
            MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1])),
            MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, x[2])),
        ],
        [0.0, 1.0],
    )
    s = MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.LessThan{Float64}(0.0))
    c = MOI.add_constraint(model.source_model, f, s)

    penalty = nothing
    @test_logs (:warn, r"Infeasible constraint detected") begin
        penalty = ToQUBO.Compiler.constraint(model, c, f, s, arch)
    end

    @test penalty == PBO.PBF{VI,Float64}(
        x[1] => 1.0,
        [x[1], x[2]] => 1.0,
    )
    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OPTIMIZE_NOT_CALLED

    return nothing
end

function test_compiler_constraints_sos1_domain_wall()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))
    s     = MOI.SOS1{Float64}([1.0, 2.0, 3.0])
    c     = MOI.add_constraint(model.source_model, MOI.VectorOfVariables(x), s)

    ToQUBO.Compiler.variables!(model, arch)

    v = model.slack[c]
    y = ToQUBO.Virtual.target(v)

    @test ToQUBO.Virtual.encoding(v) isa Encoding.DomainWall
    @test length(y) == 3
    @test MOI.get(model.target_model, MOI.ListOfVariableIndices()) == y
    @test ToQUBO.Virtual.expansion(model.source[x[1]]) ==
          PBO.PBF{VI,Float64}([y[1] => 1.0, y[2] => -1.0])
    @test ToQUBO.Virtual.expansion(model.source[x[2]]) ==
          PBO.PBF{VI,Float64}([y[2] => 1.0, y[3] => -1.0])
    @test ToQUBO.Virtual.expansion(model.source[x[3]]) == PBO.PBF{VI,Float64}(y[3] => 1.0)

    f = MOI.ScalarAffineFunction{Float64}(
        [
            MOI.ScalarAffineTerm(1.0, x[1]),
            MOI.ScalarAffineTerm(2.0, x[2]),
            MOI.ScalarAffineTerm(3.0, x[3]),
        ],
        0.0,
    )
    h = PBO.PBF{VI,Float64}()

    ToQUBO.Compiler.parse!(model, h, f, arch)

    @test h == PBO.PBF{VI,Float64}(y[1] => 1.0, y[2] => 1.0, y[3] => 1.0)
    @test ToQUBO.Compiler.constraint(model, c, MOI.VectorOfVariables(x), s, arch) ==
          PBO.PBF{VI,Float64}(
              y[2] => 2.0,
              y[3] => 2.0,
              [y[1], y[2]] => -2.0,
              [y[2], y[3]] => -2.0,
          )

    return nothing
end

function test_compiler_constraints_sos1_domain_wall_indicator_activation()
    function indicator_function(::Val{:affine}, x)
        return MOI.VectorAffineFunction{Float64}(
            [
                MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1])),
                MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, x[2])),
            ],
            [0.0, 0.0],
        )
    end

    function indicator_function(::Val{:quadratic}, x)
        return MOI.VectorQuadraticFunction{Float64}(
            [MOI.VectorQuadraticTerm(2, MOI.ScalarQuadraticTerm(1.0, x[2], x[2]))],
            [MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1]))],
            [0.0, 0.0],
        )
    end

    for (label, function_type) in ("affine" => Val(:affine), "quadratic" => Val(:quadratic))
        for activation in (MOI.ACTIVATE_ON_ONE, MOI.ACTIVATE_ON_ZERO)
            @testset "$(label) $(activation)" begin
                model = ToQUBO.Optimizer{Float64}()
                x, _  = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))

                c = MOI.add_constraint(
                    model,
                    MOI.VectorOfVariables(x),
                    MOI.SOS1{Float64}([1.0, 2.0]),
                )

                MOI.add_constraint(
                    model,
                    indicator_function(function_type, x),
                    MOI.Indicator{activation}(MOI.LessThan{Float64}(0.0)),
                )
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0),
                )

                MOI.optimize!(model)

                y = ToQUBO.Virtual.target(model.slack[c])

                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test ToQUBO.Virtual.encoding(model.source[x[1]]) isa Encoding.DomainWall
                @test ToQUBO.Compiler._indicator_activation(model, x[1]) ==
                      PBO.PBF{VI,Float64}(y[1]) * (1.0 - PBO.PBF{VI,Float64}(y[2]))
                @test ToQUBO.Compiler._indicator_activation(model, x[2]) ==
                      PBO.PBF{VI,Float64}(y[2])
            end
        end
    end

    return nothing
end

function test_compiler_constraints_quadratic_indicator_keeps_inner_terms()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))

    ToQUBO.Compiler.variables!(model, arch)

    f = MOI.VectorQuadraticFunction{Float64}(
        [MOI.VectorQuadraticTerm(2, MOI.ScalarQuadraticTerm(1.0, x[2], x[3]))],
        [MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1]))],
        [0.0, 0.0],
    )
    s = MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.LessThan{Float64}(0.0))
    c = MOI.add_constraint(model.source_model, f, s)

    @test ToQUBO.Compiler.constraint(model, c, f, s, arch) ==
          PBO.PBF{VI,Float64}([x[1], x[2], x[3]] => 1.0)

    return nothing
end

function test_compiler_constraints_indicator_interval_sets()
    for activation in (MOI.ACTIVATE_ON_ONE, MOI.ACTIVATE_ON_ZERO)
        model = ToQUBO.Virtual.Model{Float64}()
        arch  = ToQUBO.Compiler.GenericArchitecture()
        x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))

        ToQUBO.Compiler.variables!(model, arch)

        s = MOI.Indicator{activation}(MOI.Interval{Float64}(-1.0, 0.0))
        y = PBO.PBF{VI,Float64}(x[1] => 1.0)
        a = activation === MOI.ACTIVATE_ON_ONE ? y : 1.0 - y

        f_affine = MOI.VectorAffineFunction{Float64}(
            [
                MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1])),
                MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, x[2])),
            ],
            [0.0, 0.0],
        )
        c_affine = MOI.add_constraint(model.source_model, f_affine, s)

        @test ToQUBO.Compiler.constraint(model, c_affine, f_affine, s, arch) ==
              a * PBO.PBF{VI,Float64}(x[2] => 1.0)

        f_quadratic = MOI.VectorQuadraticFunction{Float64}(
            [MOI.VectorQuadraticTerm(2, MOI.ScalarQuadraticTerm(1.0, x[2], x[3]))],
            [MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1]))],
            [0.0, 0.0],
        )
        c_quadratic = MOI.add_constraint(model.source_model, f_quadratic, s)

        @test ToQUBO.Compiler.constraint(model, c_quadratic, f_quadratic, s, arch) ==
              a * PBO.PBF{VI,Float64}([x[2], x[3]] => 1.0)
    end

    # The lower side must also be recovered. Otherwise its negative linear
    # penalty can cancel the upper side at the violating assignment.
    model = ToQUBO.Optimizer{Float64}()
    arch = ToQUBO.Compiler.GenericArchitecture()
    vars, _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 3))
    activation, x, y = vars
    large = 2.0^54
    f = MOI.VectorAffineFunction(
        [
            MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, activation)),
            MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, x)),
            MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(large, y)),
        ],
        [0.0, -large],
    )
    s = MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.Interval(0.0, 0.0))
    ci = MOI.add_constraint(model, f, s)
    ToQUBO.Compiler.variables!(model, arch)
    p = ToQUBO.Compiler.constraint(model, ci, f, s, arch)
    a_target, x_target, y_target = [
        only(ToQUBO.Virtual.target(model.source[v])) for v in vars
    ]
    vars_p = PBO.variables(p)
    @test length(vars_p) <= 5
    if length(vars_p) <= 5
        zero_states = Set{NTuple{3,Int}}()
        for bits in Iterators.product(fill(0:1, length(vars_p))...)
            state = Dict(zip(vars_p, bits))
            value = ToQUBO.Compiler._eval_pbf_rational(p, state)
            @test value >= 0
            if iszero(value)
                push!(zero_states, (state[a_target], state[x_target], state[y_target]))
            end
        end
        @test zero_states == Set([(0, i, j) for i in 0:1 for j in 0:1] ∪ [(1, 0, 1)])
    end

    return nothing
end

function test_compiler_constraints_trivial_indicator_inner_does_not_quadratize()
    model = ToQUBO.Virtual.Model{Float64}()
    arch  = ToQUBO.Compiler.GenericArchitecture()
    x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))

    ToQUBO.Compiler.variables!(model, arch)

    f = MOI.VectorAffineFunction{Float64}(
        [
            MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, x[1])),
            MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, x[2])),
        ],
        [0.0, 0.0],
    )
    s = MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.GreaterThan{Float64}(-1.0))
    c = MOI.add_constraint(model.source_model, f, s)

    @test ToQUBO.Compiler.constraint(model, c, f, s, arch) === nothing
    @test MOI.get(model, Attributes.Quadratize()) === false

    return nothing
end

function test_compiler_constraints_boolean_logic_gadgets()
    @testset "Boolean logic gadgets (NOT/AND/OR/XOR)" begin
        # 1. Direct PBF coefficient, term-count, and Quadratize-flag checks across sign/scale variants
        @testset "Direct PBF compilation and ancilla counts" begin
            # NOT: ±(a + b - 1) = 0 via SQF
            for sign in (1.0, -1.0, 2.0)
                model = ToQUBO.Virtual.Model{Float64}()
                arch  = ToQUBO.Compiler.GenericArchitecture()
                x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 2))
                ToQUBO.Compiler.variables!(model, arch)
                y = [only(ToQUBO.Virtual.target(model.source[xi])) for xi in x]

                f = MOI.ScalarQuadraticFunction{Float64}(
                    [MOI.ScalarQuadraticTerm(2.0 * sign, x[1], x[1])], # ½ * (2*sign) * x1^2 -> sign * x1
                    [MOI.ScalarAffineTerm(sign, x[2])],
                    0.0,
                )
                s = MOI.EqualTo{Float64}(sign)
                ci = MOI.add_constraint(model.source_model, f, s)
                g = ToQUBO.Compiler.constraint(model, ci, f, s, arch)

                expected_not = PBO.PBF{VI,Float64}(
                    1.0,
                    y[1] => -1.0,
                    y[2] => -1.0,
                    [y[1], y[2]] => 2.0,
                )
                @test g == expected_not
                @test length(g) == 4
                @test PBO.degree(g) == 2
                @test MOI.get(model, Attributes.Quadratize()) === false
            end

            # AND: ±(c - a*b) = 0
            for sign in (1.0, -1.0, 3.0)
                model = ToQUBO.Virtual.Model{Float64}()
                arch  = ToQUBO.Compiler.GenericArchitecture()
                x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))
                ToQUBO.Compiler.variables!(model, arch)
                y = [only(ToQUBO.Virtual.target(model.source[xi])) for xi in x]

                f = MOI.ScalarQuadraticFunction{Float64}(
                    [MOI.ScalarQuadraticTerm(-sign, x[1], x[2])],
                    [MOI.ScalarAffineTerm(sign, x[3])],
                    0.0,
                )
                s = MOI.EqualTo{Float64}(0.0)
                ci = MOI.add_constraint(model.source_model, f, s)
                g = ToQUBO.Compiler.constraint(model, ci, f, s, arch)

                expected_and = PBO.PBF{VI,Float64}(
                    y[3] => 3.0,
                    [y[1], y[2]] => 1.0,
                    [y[1], y[3]] => -2.0,
                    [y[2], y[3]] => -2.0,
                )
                @test g == expected_and
                @test length(g) == 4
                @test PBO.degree(g) == 2
                @test MOI.get(model, Attributes.Quadratize()) === false
            end

            # OR: ±(a + b - a*b - c) = 0
            for sign in (1.0, -1.0, 2.0)
                model = ToQUBO.Virtual.Model{Float64}()
                arch  = ToQUBO.Compiler.GenericArchitecture()
                x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))
                ToQUBO.Compiler.variables!(model, arch)
                y = [only(ToQUBO.Virtual.target(model.source[xi])) for xi in x]

                f = MOI.ScalarQuadraticFunction{Float64}(
                    [MOI.ScalarQuadraticTerm(-sign, x[1], x[2])],
                    [
                        MOI.ScalarAffineTerm(sign, x[1]),
                        MOI.ScalarAffineTerm(sign, x[2]),
                        MOI.ScalarAffineTerm(-sign, x[3]),
                    ],
                    0.0,
                )
                s = MOI.EqualTo{Float64}(0.0)
                ci = MOI.add_constraint(model.source_model, f, s)
                g = ToQUBO.Compiler.constraint(model, ci, f, s, arch)

                expected_or = PBO.PBF{VI,Float64}(
                    y[1] => 1.0,
                    y[2] => 1.0,
                    y[3] => 1.0,
                    [y[1], y[2]] => 1.0,
                    [y[1], y[3]] => -2.0,
                    [y[2], y[3]] => -2.0,
                )
                @test g == expected_or
                @test length(g) == 6
                @test PBO.degree(g) == 2
                @test MOI.get(model, Attributes.Quadratize()) === false
            end

            # XOR: ±(a + b - 2*a*b - c) = 0 (cubic PBF; reuses Quadratize path)
            for sign in (1.0, -1.0, 2.0)
                model = ToQUBO.Virtual.Model{Float64}()
                arch  = ToQUBO.Compiler.GenericArchitecture()
                x, _  = MOI.add_constrained_variables(model.source_model, fill(MOI.ZeroOne(), 3))
                ToQUBO.Compiler.variables!(model, arch)
                y = [only(ToQUBO.Virtual.target(model.source[xi])) for xi in x]

                f = MOI.ScalarQuadraticFunction{Float64}(
                    [MOI.ScalarQuadraticTerm(-2.0 * sign, x[1], x[2])],
                    [
                        MOI.ScalarAffineTerm(sign, x[1]),
                        MOI.ScalarAffineTerm(sign, x[2]),
                        MOI.ScalarAffineTerm(-sign, x[3]),
                    ],
                    0.0,
                )
                s = MOI.EqualTo{Float64}(0.0)
                ci = MOI.add_constraint(model.source_model, f, s)
                g = ToQUBO.Compiler.constraint(model, ci, f, s, arch)

                expected_xor = PBO.PBF{VI,Float64}(
                    y[1] => 1.0,
                    y[2] => 1.0,
                    y[3] => 1.0,
                    [y[1], y[2]] => -2.0,
                    [y[1], y[3]] => -2.0,
                    [y[2], y[3]] => -2.0,
                    [y[1], y[2], y[3]] => 4.0,
                )
                @test g == expected_xor
                @test length(g) == 7
                @test PBO.degree(g) == 3
                @test MOI.get(model, Attributes.Quadratize()) === true
            end
        end

        # 2. Exhaustive truth-table verification via ExactSampler.Optimizer
        @testset "Exhaustive truth-table ground states via ExactSampler" begin
            gates = [
                (
                    name = "NOT",
                    n = 2,
                    expected_target_vars = 2,
                    build_constraint! = (m, x) -> MOI.add_constraint(
                        m,
                        MOI.ScalarQuadraticFunction{Float64}(
                            [MOI.ScalarQuadraticTerm(2.0, x[1], x[1])],
                            [MOI.ScalarAffineTerm(1.0, x[2])],
                            0.0,
                        ),
                        MOI.EqualTo{Float64}(1.0),
                    ),
                    truth_table = s -> s[2] == (1 - s[1]),
                    expected_ground_states = Set([[0, 1], [1, 0]]),
                ),
                (
                    name = "AND",
                    n = 3,
                    expected_target_vars = 3,
                    build_constraint! = (m, x) -> MOI.add_constraint(
                        m,
                        MOI.ScalarQuadraticFunction{Float64}(
                            [MOI.ScalarQuadraticTerm(-1.0, x[1], x[2])],
                            [MOI.ScalarAffineTerm(1.0, x[3])],
                            0.0,
                        ),
                        MOI.EqualTo{Float64}(0.0),
                    ),
                    truth_table = s -> s[3] == (s[1] & s[2]),
                    expected_ground_states = Set([[0, 0, 0], [0, 1, 0], [1, 0, 0], [1, 1, 1]]),
                ),
                (
                    name = "OR",
                    n = 3,
                    expected_target_vars = 3,
                    build_constraint! = (m, x) -> MOI.add_constraint(
                        m,
                        MOI.ScalarQuadraticFunction{Float64}(
                            [MOI.ScalarQuadraticTerm(-1.0, x[1], x[2])],
                            [
                                MOI.ScalarAffineTerm(1.0, x[1]),
                                MOI.ScalarAffineTerm(1.0, x[2]),
                                MOI.ScalarAffineTerm(-1.0, x[3]),
                            ],
                            0.0,
                        ),
                        MOI.EqualTo{Float64}(0.0),
                    ),
                    truth_table = s -> s[3] == (s[1] | s[2]),
                    expected_ground_states = Set([[0, 0, 0], [0, 1, 1], [1, 0, 1], [1, 1, 1]]),
                ),
                (
                    name = "XOR",
                    n = 3,
                    expected_target_vars = 4, # 3 source variables + 1 quadratization ancilla
                    build_constraint! = (m, x) -> MOI.add_constraint(
                        m,
                        MOI.ScalarQuadraticFunction{Float64}(
                            [MOI.ScalarQuadraticTerm(-2.0, x[1], x[2])],
                            [
                                MOI.ScalarAffineTerm(1.0, x[1]),
                                MOI.ScalarAffineTerm(1.0, x[2]),
                                MOI.ScalarAffineTerm(-1.0, x[3]),
                            ],
                            0.0,
                        ),
                        MOI.EqualTo{Float64}(0.0),
                    ),
                    truth_table = s -> s[3] == xor(s[1], s[2]),
                    expected_ground_states = Set([[0, 0, 0], [0, 1, 1], [1, 0, 1], [1, 1, 0]]),
                ),
            ]

            for gate in gates, sense in (MOI.MIN_SENSE, MOI.MAX_SENSE)
                @testset "$(gate.name) ($(sense))" begin
                    model = ToQUBO.Optimizer{Float64}(ExactSampler.Optimizer)
                    x, _  = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), gate.n))
                    gate.build_constraint!(model, x)
                    MOI.set(model, MOI.ObjectiveSense(), sense)
                    MOI.set(
                        model,
                        MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                        MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0),
                    )
                    MOI.optimize!(model)

                    @test MOI.get(model.target_model, MOI.NumberOfVariables()) == gate.expected_target_vars

                    rc = MOI.get(model, MOI.ResultCount())
                    @test rc == 2^gate.expected_target_vars

                    ground_states = Set{Vector{Int}}()
                    best_val_by_input = Dict{Vector{Int},Float64}()

                    for k in 1:rc
                        state = [round(Int, MOI.get(model, MOI.VariablePrimal(k), xi)) for xi in x]
                        val   = MOI.get(model.optimizer, MOI.ObjectiveValue(k))
                        if sense === MOI.MIN_SENSE
                            best_val_by_input[state] = min(get(best_val_by_input, state, Inf), val)
                        else
                            best_val_by_input[state] = max(get(best_val_by_input, state, -Inf), val)
                        end
                        if isapprox(val, 0.0; atol = 1e-9)
                            push!(ground_states, state)
                        end
                    end

                    @test ground_states == gate.expected_ground_states
                    for (state, best_val) in best_val_by_input
                        if gate.truth_table(state)
                            @test isapprox(best_val, 0.0; atol = 1e-9)
                        elseif sense === MOI.MIN_SENSE
                            @test best_val >= 1.0 - 1e-9
                        else
                            @test best_val <= -1.0 + 1e-9
                        end
                    end
                end
            end
        end

        # 3. Binary-only verification and fallback to generic squared-residual path
        @testset "Non-binary variables and non-matching SQF-EQ fall back to generic path" begin
            # 3a. Integer variable in [0, 1] (Encoding.Binary, not Encoding.Mirror)
            model_int = ToQUBO.Virtual.Model{Float64}()
            arch      = ToQUBO.Compiler.GenericArchitecture()
            x_bin, _  = MOI.add_constrained_variables(model_int.source_model, fill(MOI.ZeroOne(), 2))
            x_int, _  = MOI.add_constrained_variable(model_int.source_model, MOI.Integer())
            MOI.add_constraint(model_int.source_model, x_int, MOI.Interval{Float64}(0.0, 1.0))
            ToQUBO.Compiler.variables!(model_int, arch)
            @test !(ToQUBO.Virtual.encoding(model_int.source[x_int]) isa Encoding.Mirror)

            f_int = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-1.0, x_bin[1], x_bin[2])],
                [MOI.ScalarAffineTerm(1.0, x_int)],
                0.0,
            )
            s_int = MOI.EqualTo{Float64}(0.0)
            ci_int = MOI.add_constraint(model_int.source_model, f_int, s_int)
            g_int = ToQUBO.Compiler.constraint(model_int, ci_int, f_int, s_int, arch)

            # Generic squared residual (c - a*b)^2 = c + a*b - 2*a*b*c (degree 3, 3 terms)
            @test PBO.degree(g_int) == 3
            @test length(g_int) == 3
            @test MOI.get(model_int, Attributes.Quadratize()) === true

            # 3b. SOS1 DomainWall-encoded binary variable
            model_dw = ToQUBO.Virtual.Model{Float64}()
            x_dw, _  = MOI.add_constrained_variables(model_dw.source_model, fill(MOI.ZeroOne(), 3))
            MOI.add_constraint(
                model_dw.source_model,
                MOI.VectorOfVariables([x_dw[1], x_dw[2]]),
                MOI.SOS1{Float64}([1.0, 2.0]),
            )
            ToQUBO.Compiler.variables!(model_dw, arch)
            @test ToQUBO.Virtual.encoding(model_dw.source[x_dw[2]]) isa Encoding.DomainWall

            f_dw = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-1.0, x_dw[2], x_dw[3])],
                [MOI.ScalarAffineTerm(1.0, x_dw[1])],
                0.0,
            )
            s_dw = MOI.EqualTo{Float64}(0.0)
            ci_dw = MOI.add_constraint(model_dw.source_model, f_dw, s_dw)
            g_dw = ToQUBO.Compiler.constraint(model_dw, ci_dw, f_dw, s_dw, arch)
            @test MOI.get(model_dw, Attributes.Quadratize()) === true

            # 3c. Non-matching SQF-EQ over binary variables: c - 2*a*b == 0
            model_nm = ToQUBO.Virtual.Model{Float64}()
            x_nm, _  = MOI.add_constrained_variables(model_nm.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(model_nm, arch)
            y_nm = [only(ToQUBO.Virtual.target(model_nm.source[xi])) for xi in x_nm]

            f_nm = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-2.0, x_nm[1], x_nm[2])],
                [MOI.ScalarAffineTerm(1.0, x_nm[3])],
                0.0,
            )
            s_nm = MOI.EqualTo{Float64}(0.0)
            ci_nm = MOI.add_constraint(model_nm.source_model, f_nm, s_nm)
            g_nm = ToQUBO.Compiler.constraint(model_nm, ci_nm, f_nm, s_nm, arch)

            # Generic (c - 2*a*b)^2 = c + 4*a*b - 4*a*b*c
            @test g_nm == PBO.PBF{VI,Float64}(
                y_nm[3] => 1.0,
                [y_nm[1], y_nm[2]] => 4.0,
                [y_nm[1], y_nm[2], y_nm[3]] => -4.0,
            )
            @test MOI.get(model_nm, Attributes.Quadratize()) === true

            # 3d. LinearPenalty and AugmentedLagrangianPenalty on c - a*b == 0 bypass gadget
            model_lp = ToQUBO.Virtual.Model{Float64}()
            x_lp, _  = MOI.add_constrained_variables(model_lp.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(model_lp, arch)
            y_lp = [only(ToQUBO.Virtual.target(model_lp.source[xi])) for xi in x_lp]

            f_lp = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-1.0, x_lp[1], x_lp[2])],
                [MOI.ScalarAffineTerm(1.0, x_lp[3])],
                0.0,
            )
            s_lp = MOI.EqualTo{Float64}(0.0)
            ci_lp = MOI.add_constraint(model_lp.source_model, f_lp, s_lp)
            MOI.set(
                model_lp,
                Attributes.ConstraintEncodingMethod(),
                ci_lp,
                Attributes.LinearPenalty(),
            )
            g_lp = ToQUBO.Compiler.constraint(model_lp, ci_lp, f_lp, s_lp, arch)
            @test g_lp == PBO.PBF{VI,Float64}(
                y_lp[3] => 1.0,
                [y_lp[1], y_lp[2]] => -1.0,
            )
            @test MOI.get(model_lp, Attributes.Quadratize()) === false

            # 3e. Paired discretization-on vs discretization-off regression on scaled and unit-sign residuals
            # With Discretize() == true (default), 2*(c - a*b) == 0 normalizes to c - a*b and emits the AND gadget
            model_disc_on = ToQUBO.Virtual.Model{Float64}()
            x_on, _       = MOI.add_constrained_variables(model_disc_on.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(model_disc_on, arch)
            y_on = [only(ToQUBO.Virtual.target(model_disc_on.source[xi])) for xi in x_on]

            f_scaled_on = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-2.0, x_on[1], x_on[2])],
                [MOI.ScalarAffineTerm(2.0, x_on[3])],
                0.0,
            )
            s_scaled_on = MOI.EqualTo{Float64}(0.0)
            ci_scaled_on = MOI.add_constraint(model_disc_on.source_model, f_scaled_on, s_scaled_on)
            g_scaled_on = ToQUBO.Compiler.constraint(model_disc_on, ci_scaled_on, f_scaled_on, s_scaled_on, arch)
            @test g_scaled_on == PBO.PBF{VI,Float64}(
                y_on[3] => 3.0,
                [y_on[1], y_on[2]] => 1.0,
                [y_on[1], y_on[3]] => -2.0,
                [y_on[2], y_on[3]] => -2.0,
            )
            @test MOI.get(model_disc_on, Attributes.Quadratize()) === false

            # With Discretize() == false, unit-sign -(c - a*b) == 0 still emits the AND gadget,
            # while 2*(c - a*b) == 0 preserves its scale and emits generic 4*(c - a*b)^2 = 4c + 4ab - 8abc
            model_disc_off = ToQUBO.Virtual.Model{Float64}()
            MOI.set(model_disc_off, Attributes.Discretize(), false)
            x_off, _       = MOI.add_constrained_variables(model_disc_off.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(model_disc_off, arch)
            y_off = [only(ToQUBO.Virtual.target(model_disc_off.source[xi])) for xi in x_off]

            f_unit_off = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(1.0, x_off[1], x_off[2])],
                [MOI.ScalarAffineTerm(-1.0, x_off[3])],
                0.0,
            )
            s_unit_off = MOI.EqualTo{Float64}(0.0)
            ci_unit_off = MOI.add_constraint(model_disc_off.source_model, f_unit_off, s_unit_off)
            g_unit_off = ToQUBO.Compiler.constraint(model_disc_off, ci_unit_off, f_unit_off, s_unit_off, arch)
            @test g_unit_off == PBO.PBF{VI,Float64}(
                y_off[3] => 3.0,
                [y_off[1], y_off[2]] => 1.0,
                [y_off[1], y_off[3]] => -2.0,
                [y_off[2], y_off[3]] => -2.0,
            )
            @test MOI.get(model_disc_off, Attributes.Quadratize()) === false

            f_scaled_off = MOI.ScalarQuadraticFunction{Float64}(
                [MOI.ScalarQuadraticTerm(-2.0, x_off[1], x_off[2])],
                [MOI.ScalarAffineTerm(2.0, x_off[3])],
                0.0,
            )
            s_scaled_off = MOI.EqualTo{Float64}(0.0)
            ci_scaled_off = MOI.add_constraint(model_disc_off.source_model, f_scaled_off, s_scaled_off)
            g_scaled_off = ToQUBO.Compiler.constraint(model_disc_off, ci_scaled_off, f_scaled_off, s_scaled_off, arch)
            @test g_scaled_off == PBO.PBF{VI,Float64}(
                y_off[3] => 4.0,
                [y_off[1], y_off[2]] => 4.0,
                [y_off[1], y_off[2], y_off[3]] => -8.0,
            )
            @test MOI.get(model_disc_off, Attributes.Quadratize()) === true
        end
    end

    return nothing
end

function test_compiler_exact_constraint_bound_guards()
    L = 2.0^54
    arch = ToQUBO.Compiler.GenericArchitecture()

    @testset "Exact constraint bound and classification guards" begin
        # 1. SQF inequality false infeasibility must never report MOI.INFEASIBLE.
        # In default mode, when PBO.bounds rounds l > 0 (or u < 0 for GT), the
        # infeasibility guard rejects with MOI.OTHER_ERROR. In StableCompilation(),
        # exact bounds give l = -1 (or u = 1), compiling identically across layouts.
        for σ in (1.0, -1.0)
            function build_sqf_false_infeasible(; stable::Bool, error_infeasible::Bool = true)
                model = ToQUBO.Optimizer{Float64}()
                vars = MOI.add_variables(model, 7)
                foreach(v -> MOI.add_constraint(model, v, MOI.ZeroOne()), vars)
                x, x2 = vars[1], vars[7]
                ys = vars[2:6]
                qterms = [MOI.ScalarQuadraticTerm(-σ * L, x, x2)]
                aterms = [MOI.ScalarAffineTerm(-σ * 1.0, y) for y in ys]
                f = MOI.ScalarQuadraticFunction(qterms, aterms, σ * (L + 4.0))
                s = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
                ci = MOI.add_constraint(model, f, s)
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.ErrorInfeasibleConstraints(), error_infeasible)
                MOI.set(model, Attributes.StableCompilation(), stable)
                MOI.set(model, Attributes.Warnings(), false)
                return model, ci
            end

            # Default mode: never MOI.INFEASIBLE; if PBO.bounds rounds across 0, the
            # infeasibility guard fires with MOI.OTHER_ERROR and explicit status text.
            m_def, _ = build_sqf_false_infeasible(; stable = false)
            try
                MOI.optimize!(m_def)
                @test MOI.get(m_def, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
            catch err
                @test err isa ToQUBO.Compiler.CompilationError
                @test MOI.get(m_def, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin("Quadratic inequality infeasibility", MOI.get(m_def, MOI.RawStatusString()))
            end

            # Direct unit check of the infeasibility guard on this feasible constraint.
            vm_inf = ToQUBO.Virtual.Model{Float64}()
            vvars = MOI.add_variables(vm_inf.source_model, 7)
            foreach(v -> MOI.add_constraint(vm_inf.source_model, v, MOI.ZeroOne()), vvars)
            ToQUBO.Compiler.variables!(vm_inf, arch)
            f_inf = MOI.ScalarQuadraticFunction(
                [MOI.ScalarQuadraticTerm(-σ * L, vvars[1], vvars[7])],
                [MOI.ScalarAffineTerm(-σ * 1.0, y) for y in vvars[2:6]],
                σ * (L + 4.0),
            )
            s_inf = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
            ci_inf = MOI.ConstraintIndex{typeof(f_inf),typeof(s_inf)}(1)
            @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                vm_inf, ci_inf, f_inf, s_inf, arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
            )
            @test MOI.get(vm_inf, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
            @test occursin("Quadratic inequality infeasibility", MOI.get(vm_inf, MOI.RawStatusString()))

            # StableCompilation(): exact bounds give l = -1 (or u = 1), so it compiles
            # with slack width 1.0 and never misclassifies as infeasible.
            m_st, ci_st = build_sqf_false_infeasible(; stable = true)
            MOI.optimize!(m_st)
            @test MOI.get(m_st, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
            @test !isnothing(MOI.get(m_st, Attributes.ConstraintEncodingPenalty(), ci_st))
            slack = MOI.get(m_st, Attributes.SlackVariableEncodingFunction(), ci_st)
            @test PBO.bounds(slack) == (0.0, 1.0)
        end

        # Benign genuinely infeasible SQF inequality still reports MOI.INFEASIBLE.
        for σ in (1.0, -1.0)
            model = ToQUBO.Optimizer{Float64}()
            (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
            f = MOI.ScalarQuadraticFunction(
                [MOI.ScalarQuadraticTerm(σ * 1.0, x, y)],
                MOI.ScalarAffineTerm{Float64}[],
                σ * 1.0,
            )
            s = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
            MOI.add_constraint(model, f, s)
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(
                model,
                MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
            )
            MOI.set(model, Attributes.ErrorInfeasibleConstraints(), true)
            MOI.set(model, Attributes.Warnings(), false)
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
            @test MOI.get(model, Attributes.CompilationStatus()) == MOI.INFEASIBLE
        end

        # 2. SQF inequality false sign-definite shortcut: when PBO.bounds rounds l >= 0
        # (LT) or u <= 0 (GT) on L - L*y - x*y <= 0, the compiler declines the linear
        # shortcut and falls back to exact-sized slack [0, 1] + g^2 in both default and
        # StableCompilation() modes instead of returning raw g with g(1, 1) = -1.
        for σ in (1.0, -1.0)
            variants = ((-1.0, -L), (-L, -1.0))
            choice = findfirst(variants) do (qcoeff, acoeff)
                probe = ToQUBO.Optimizer{Float64}()
                (px, py), _ = MOI.add_constrained_variables(probe, fill(MOI.ZeroOne(), 2))
                pf = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(σ * qcoeff, px, py)],
                    [MOI.ScalarAffineTerm(σ * acoeff, py)],
                    σ * L,
                )
                ps = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
                MOI.add_constraint(probe, pf, ps)
                ToQUBO.Compiler.variables!(probe, arch)
                pg = ToQUBO.Compiler._parse(probe, pf, ps, arch)
                pl, pu = PBO.bounds(pg)
                return σ > 0 ? pl >= 0 : pu <= 0
            end
            @test !isnothing(choice)
            qcoeff, acoeff = variants[choice]

            for stable in (false, true)
                model = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                f = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(σ * qcoeff, x, y)],
                    [MOI.ScalarAffineTerm(σ * acoeff, y)],
                    σ * L,
                )
                s = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
                ci = MOI.add_constraint(model, f, s)
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction(
                        [MOI.ScalarAffineTerm(1.0, x), MOI.ScalarAffineTerm(1.0, y)],
                        0.0,
                    ),
                )
                MOI.set(model, Attributes.StableCompilation(), stable)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                slack = MOI.get(model, Attributes.SlackVariableEncodingFunction(), ci)
                @test !isnothing(slack)
                @test PBO.bounds(slack) == (0.0, 1.0)
                @test MOI.get(model, Attributes.Quadratize()) === true
            end
        end

        # Decimal-tie controls (1.0 == 0.1x + 0.9y and SQF/SNF/GT mirrors, plus 0.7 == 0.4x + 0.3y):
        # fl(1.0) - fl(0.1) - fl(0.9) == 0.0 in Float64 while exact 1 - fl(0.1) - fl(0.9) == -2^-55 < 0.
        # Probe term order so PBO.bounds actually enters the l >= 0 / u <= 0 shortcut gate,
        # confirm the shortcut is declined, and verify positive slack range on LT/GT ties.
        @testset "Decimal-tie sign-definite fallback controls" begin
            variants = ((-0.1, -0.9), (-0.9, -0.1))

            # SAF EQ: probe variant with PBO.bounds(g)[1] >= 0 and exact lower bound -2^-55.
            let
                choice = findfirst(variants) do (c1, c2)
                    probe = ToQUBO.Virtual.Model{Float64}()
                    (px, py), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 2))
                    ToQUBO.Compiler.variables!(probe, arch)
                    pf = MOI.ScalarAffineFunction(
                        [MOI.ScalarAffineTerm(c1, px), MOI.ScalarAffineTerm(c2, py)],
                        0.0,
                    )
                    pg = ToQUBO.Compiler._parse(probe, pf, MOI.EqualTo(-1.0), arch)
                    PBO.bounds(pg)[1] >= 0.0
                end
                @test !isnothing(choice)
                c1, c2 = variants[choice]

                probe = ToQUBO.Virtual.Model{Float64}()
                (px, py), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 2))
                ToQUBO.Compiler.variables!(probe, arch)
                pf = MOI.ScalarAffineFunction(
                    [MOI.ScalarAffineTerm(c1, px), MOI.ScalarAffineTerm(c2, py)],
                    0.0,
                )
                pg = ToQUBO.Compiler._parse(probe, pf, MOI.EqualTo(-1.0), arch)
                pl, _ = PBO.bounds(pg)
                @test pl >= 0.0
                @test ToQUBO.Compiler._exact_pbf_bounds(pg)[1] === -2.0^-55
                @test !ToQUBO.Compiler._can_use_nonnegative_shortcut(pl, pg, arch)

                for discretize in (false, true)
                    model = ToQUBO.Optimizer{Float64}()
                    (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                    f = MOI.ScalarAffineFunction(
                        [MOI.ScalarAffineTerm(c1, x), MOI.ScalarAffineTerm(c2, y)],
                        0.0,
                    )
                    ci = MOI.add_constraint(model, f, MOI.EqualTo(-1.0))
                    MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                    MOI.set(
                        model,
                        MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                        MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                    )
                    MOI.set(model, Attributes.Discretize(), discretize)
                    MOI.set(model, Attributes.Warnings(), false)
                    MOI.optimize!(model)
                    @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                    if !discretize
                        # Declined linear shortcut -> squared penalty has degree 2 (cross term x*y).
                        @test PBO.degree(model.g[ci]) == 2
                    end
                end
            end

            # Additional decimal-tie control: 0.7 == 0.4x + 0.3y compiles cleanly in both modes.
            for discretize in (false, true)
                model = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                f = MOI.ScalarAffineFunction(
                    [MOI.ScalarAffineTerm(-0.4, x), MOI.ScalarAffineTerm(-0.3, y)],
                    0.0,
                )
                ci = MOI.add_constraint(model, f, MOI.EqualTo(-0.7))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), discretize)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                if !discretize
                    @test PBO.degree(model.g[ci]) == 2
                end
            end

            # SQF LT and GT mirrors (-0.1*x*y - 0.9*y <= -1.0 and 0.1*x*y + 0.9*y >= 1.0)
            for σ in (1.0, -1.0)
                s = σ > 0 ? MOI.LessThan(-1.0) : MOI.GreaterThan(1.0)
                choice = findfirst(variants) do (c1, c2)
                    probe = ToQUBO.Virtual.Model{Float64}()
                    (px, py), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 2))
                    ToQUBO.Compiler.variables!(probe, arch)
                    pf = MOI.ScalarQuadraticFunction(
                        [MOI.ScalarQuadraticTerm(σ * c1, px, py)],
                        [MOI.ScalarAffineTerm(σ * c2, py)],
                        0.0,
                    )
                    pg = ToQUBO.Compiler._parse(probe, pf, s, arch)
                    pl, pu = PBO.bounds(pg)
                    σ > 0 ? (pl >= 0.0) : (pu <= 0.0)
                end
                @test !isnothing(choice)
                c1, c2 = variants[choice]

                probe = ToQUBO.Virtual.Model{Float64}()
                (px, py), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 2))
                ToQUBO.Compiler.variables!(probe, arch)
                pf = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(σ * c1, px, py)],
                    [MOI.ScalarAffineTerm(σ * c2, py)],
                    0.0,
                )
                pg = ToQUBO.Compiler._parse(probe, pf, s, arch)
                pl, pu = PBO.bounds(pg)
                if σ > 0
                    @test pl >= 0.0
                    @test !ToQUBO.Compiler._can_use_nonnegative_shortcut(pl, pg, arch)
                else
                    @test pu <= 0.0
                    @test !ToQUBO.Compiler._can_use_nonpositive_shortcut(pu, pg, arch)
                end
                @test ToQUBO.Compiler._exact_slack_upper_bound(pg, s) === 2.0^-55

                model = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                f = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(σ * c1, x, y)],
                    [MOI.ScalarAffineTerm(σ * c2, y)],
                    0.0,
                )
                ci = MOI.add_constraint(model, f, s)
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), false)
                MOI.set(model, Attributes.SlackVariableEncodingBits(), ci, 2)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test MOI.get(model, Attributes.Quadratize()) === true
                @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
                @test haskey(model.slack, ci)
                @test PBO.bounds(MOI.get(model, Attributes.SlackVariableEncodingFunction(), ci))[2] > 0.0
            end

            # SNF LT mirror (-0.1*x*y*z - 0.9*y <= -1.0)
            let
                s = MOI.LessThan(-1.0)
                choice = findfirst(variants) do (c1, c2)
                    probe = ToQUBO.Virtual.Model{Float64}()
                    (px, py, pz), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 3))
                    ToQUBO.Compiler.variables!(probe, arch)
                    pexpr = MOI.ScalarNonlinearFunction(
                        :+,
                        Any[
                            MOI.ScalarNonlinearFunction(:*, Any[c1, px, py, pz]),
                            MOI.ScalarNonlinearFunction(:*, Any[c2, py]),
                        ],
                    )
                    pg = ToQUBO.Compiler._parse(probe, pexpr, s, arch)
                    PBO.bounds(pg)[1] >= 0.0
                end
                @test !isnothing(choice)
                c1, c2 = variants[choice]

                probe = ToQUBO.Virtual.Model{Float64}()
                (px, py, pz), _ = MOI.add_constrained_variables(probe.source_model, fill(MOI.ZeroOne(), 3))
                ToQUBO.Compiler.variables!(probe, arch)
                pexpr = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        MOI.ScalarNonlinearFunction(:*, Any[c1, px, py, pz]),
                        MOI.ScalarNonlinearFunction(:*, Any[c2, py]),
                    ],
                )
                pg = ToQUBO.Compiler._parse(probe, pexpr, s, arch)
                pl, _ = PBO.bounds(pg)
                @test pl >= 0.0
                @test !ToQUBO.Compiler._can_use_nonnegative_shortcut(pl, pg, arch)
                @test ToQUBO.Compiler._exact_slack_upper_bound(pg, s) === 2.0^-55

                model = ToQUBO.Optimizer{Float64}()
                (x, y, z), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 3))
                expr = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        MOI.ScalarNonlinearFunction(:*, Any[c1, x, y, z]),
                        MOI.ScalarNonlinearFunction(:*, Any[c2, y]),
                    ],
                )
                ci = MOI.add_constraint(model, expr, s)
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), false)
                MOI.set(model, Attributes.SlackVariableEncodingBits(), ci, 2)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
                @test haskey(model.slack, ci)
                @test PBO.bounds(MOI.get(model, Attributes.SlackVariableEncodingFunction(), ci))[2] > 0.0
            end
        end

        # 3. SNF inequality false omission (LT, GT, and MOI.Interval).
        for σ in (1.0, -1.0)
            variants = ((1.0, L), (L, 1.0))
            choice = findfirst(variants) do (c1, c2)
                probe = ToQUBO.Optimizer{Float64}()
                (px, py, pz), _ = MOI.add_constrained_variables(probe, fill(MOI.ZeroOne(), 3))
                pexpr = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        MOI.ScalarNonlinearFunction(:*, Any[σ * c1, px, py, pz]),
                        MOI.ScalarNonlinearFunction(:*, Any[σ * c2, py]),
                    ],
                )
                ps = σ > 0 ? MOI.LessThan(L) : MOI.GreaterThan(-L)
                MOI.add_constraint(probe, pexpr, ps)
                ToQUBO.Compiler.variables!(probe, arch)
                pg = ToQUBO.Compiler._parse(probe, pexpr, ps, arch)
                pl, pu = PBO.bounds(pg)
                return σ > 0 ? pu <= 0 : pl >= 0
            end
            @test !isnothing(choice)
            c1, c2 = variants[choice]

            for discretize in (false, true)
                model = ToQUBO.Optimizer{Float64}()
                (x, y, z), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 3))
                expr = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        MOI.ScalarNonlinearFunction(:*, Any[σ * c1, x, y, z]),
                        MOI.ScalarNonlinearFunction(:*, Any[σ * c2, y]),
                    ],
                )
                s = σ > 0 ? MOI.LessThan(L) : MOI.GreaterThan(-L)
                MOI.add_constraint(model, expr, s)
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, v) for v in (x, y, z)], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), discretize)
                MOI.set(model, Attributes.Warnings(), false)
                @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Nonlinear inequality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # SNF MOI.Interval delegates through guarded LT/GT.
            vm_int = ToQUBO.Virtual.Model{Float64}()
            MOI.set(vm_int, Attributes.Warnings(), false)
            (ix, iy, iz), _ = MOI.add_constrained_variables(vm_int.source_model, fill(MOI.ZeroOne(), 3))
            ToQUBO.Compiler.variables!(vm_int, arch)
            expr_int = MOI.ScalarNonlinearFunction(
                :+,
                Any[
                    MOI.ScalarNonlinearFunction(:*, Any[σ * c1, ix, iy, iz]),
                    MOI.ScalarNonlinearFunction(:*, Any[σ * c2, iy]),
                ],
            )
            s_int = σ > 0 ? MOI.Interval(-2.0^60, L) : MOI.Interval(-L, 2.0^60)
            ci_int = MOI.ConstraintIndex{typeof(expr_int),typeof(s_int)}(1)
            @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler.constraint(
                vm_int, ci_int, expr_int, s_int, arch,
            )
            @test MOI.get(vm_int, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
            @test occursin(
                "Nonlinear inequality redundancy",
                MOI.get(vm_int, MOI.RawStatusString()),
            )
        end

        # SNF false infeasibility (LT & GT) and false sign-definite shortcut (LT & GT).
        for σ in (1.0, -1.0)
            vm_snf = ToQUBO.Virtual.Model{Float64}()
            svars = MOI.add_variables(vm_snf.source_model, 8)
            foreach(v -> MOI.add_constraint(vm_snf.source_model, v, MOI.ZeroOne()), svars)
            ToQUBO.Compiler.variables!(vm_snf, arch)
            sx, sy, sz = svars[1:3]
            sws = svars[4:8]
            terms = Any[σ * (L + 4.0), MOI.ScalarNonlinearFunction(:*, Any[-σ * L, sx, sy, sz])]
            for w in sws
                push!(terms, MOI.ScalarNonlinearFunction(:*, Any[-σ * 1.0, w]))
            end
            expr_inf = MOI.ScalarNonlinearFunction(:+, terms)
            s_inf = σ > 0 ? MOI.LessThan(0.0) : MOI.GreaterThan(0.0)
            ci_inf = MOI.ConstraintIndex{typeof(expr_inf),typeof(s_inf)}(1)
            @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                vm_snf, ci_inf, expr_inf, s_inf, arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
            )
            @test MOI.get(vm_snf, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
            @test occursin("Nonlinear inequality infeasibility", MOI.get(vm_snf, MOI.RawStatusString()))

            # SNF false sign-definite shortcut (LT and GT): exact shortcut guard declines
            # the linear shortcut and computes exact slack width 1.0.
            expr_sd = MOI.ScalarNonlinearFunction(
                :+,
                Any[
                    σ * L,
                    MOI.ScalarNonlinearFunction(:*, Any[-σ * L, sy]),
                    MOI.ScalarNonlinearFunction(:*, Any[-σ * 1.0, sx, sy, sz]),
                ],
            )
            g_sd = ToQUBO.Compiler._parse(vm_snf, expr_sd, s_inf, arch)
            if σ > 0
                @test !ToQUBO.Compiler._can_use_nonnegative_shortcut(0.0, g_sd, arch)
            else
                @test !ToQUBO.Compiler._can_use_nonpositive_shortcut(0.0, g_sd, arch)
            end
            @test ToQUBO.Compiler._exact_slack_upper_bound(g_sd, s_inf) == 1.0
        end

        # Benign SNF redundant and infeasible controls remain intact.
        let
            model = ToQUBO.Optimizer{Float64}()
            (x, y, z), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 3))
            expr = MOI.ScalarNonlinearFunction(:*, Any[x, y, z])
            ci_red = MOI.add_constraint(model, expr, MOI.LessThan(2.0))
            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(
                model,
                MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, x)], 0.0),
            )
            MOI.set(model, Attributes.Warnings(), false)
            MOI.optimize!(model)
            @test isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci_red))

            model_inf = ToQUBO.Optimizer{Float64}()
            (a, b, c), _ = MOI.add_constrained_variables(model_inf, fill(MOI.ZeroOne(), 3))
            expr_inf = MOI.ScalarNonlinearFunction(
                :+,
                Any[1.0, MOI.ScalarNonlinearFunction(:*, Any[a, b, c])],
            )
            MOI.add_constraint(model_inf, expr_inf, MOI.LessThan(0.0))
            MOI.set(model_inf, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(
                model_inf,
                MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, a)], 0.0),
            )
            MOI.set(model_inf, Attributes.ErrorInfeasibleConstraints(), true)
            MOI.set(model_inf, Attributes.Warnings(), false)
            @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model_inf)
            @test MOI.get(model_inf, Attributes.CompilationStatus()) == MOI.INFEASIBLE
        end

        # 4. Equality guards (SAF, SQF, SNF): redundancy, infeasibility, and sign-definiteness
        # (including both source-residual and emitted-residual verification).
        @testset "Equality guards (SAF, SQF, SNF)" begin
            # SAF equality parse cancellation on distinct fixed integer variables:
            # L*x + 1.0*w - L*y == 0 has exact value 1 == 0 (infeasible), but float
            # accumulation cancels 1.0 to 0.0.
            for ignore_feasible in (true, false)
                model = ToQUBO.Optimizer{Float64}()
                x, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w, _ = MOI.add_constrained_variable(model, MOI.Integer())
                y, _ = MOI.add_constrained_variable(model, MOI.Integer())
                for v in (x, w, y)
                    MOI.add_constraint(model, v, MOI.Interval(1.0, 1.0))
                end
                f = MOI.ScalarAffineFunction(
                    [
                        MOI.ScalarAffineTerm(L, x),
                        MOI.ScalarAffineTerm(1.0, w),
                        MOI.ScalarAffineTerm(-L, y),
                    ],
                    0.0,
                )
                MOI.add_constraint(model, f, MOI.EqualTo(0.0))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.IgnoreFeasibleConstraints(), ignore_feasible)
                MOI.set(model, Attributes.Warnings(), false)
                @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Affine equality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # Direct compiler call on uncanonicalized SAF equality L*x + 1.0*x - L*x == 0.
            let
                model = ToQUBO.Virtual.Model{Float64}()
                x, _ = MOI.add_constrained_variable(model.source_model, MOI.ZeroOne())
                ToQUBO.Compiler.variables!(model, arch)
                f = MOI.ScalarAffineFunction(
                    [
                        MOI.ScalarAffineTerm(L, x),
                        MOI.ScalarAffineTerm(1.0, x),
                        MOI.ScalarAffineTerm(-L, x),
                    ],
                    0.0,
                )
                s = MOI.EqualTo(0.0)
                ci = MOI.ConstraintIndex{typeof(f),typeof(s)}(1)
                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler.constraint(
                    model, ci, f, s, arch,
                )
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Affine equality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # SQF diagonal equality parse cancellation: 0.5*(2*L)*x^2 + 1.0*x - L*x == 0
            # has exact residual x == 0, while float parsing cancels 1.0*x to 0.0.
            let
                vm = ToQUBO.Virtual.Model{Float64}()
                vx, _ = MOI.add_constrained_variable(vm.source_model, MOI.ZeroOne())
                ToQUBO.Compiler.variables!(vm, arch)
                f_sqf = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(2.0 * L, vx, vx)],
                    [MOI.ScalarAffineTerm(1.0, vx), MOI.ScalarAffineTerm(-L, vx)],
                    0.0,
                )
                s_eq = MOI.EqualTo(0.0)
                ci_sqf = MOI.ConstraintIndex{typeof(f_sqf),typeof(s_eq)}(1)
                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler.constraint(
                    vm, ci_sqf, f_sqf, s_eq, arch,
                )
                @test MOI.get(vm, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Quadratic equality redundancy",
                    MOI.get(vm, MOI.RawStatusString()),
                )
            end

            # SNF equality redundancy parse cancellation: L*w1 + 1.0*w2 - L*w3 == 0 on fixed 1s.
            let
                model = ToQUBO.Optimizer{Float64}()
                w1, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w2, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w3, _ = MOI.add_constrained_variable(model, MOI.Integer())
                for v in (w1, w2, w3)
                    MOI.add_constraint(model, v, MOI.Interval(1.0, 1.0))
                end
                expr = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        MOI.ScalarNonlinearFunction(:*, Any[L, w1]),
                        MOI.ScalarNonlinearFunction(:*, Any[1.0, w2]),
                        MOI.ScalarNonlinearFunction(:*, Any[-L, w3]),
                    ],
                )
                MOI.add_constraint(model, expr, MOI.EqualTo(0.0))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, w1)], 0.0),
                )
                MOI.set(model, Attributes.Warnings(), false)
                @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Nonlinear equality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # SAF, SQF, and SNF equality false infeasibility: (L + 4) - L*x - y1..y5 == 0
            # has exact range [-1, L + 4] containing 0 (feasible when x = 1 and 4 of 5 y's = 1).
            let
                vm = ToQUBO.Virtual.Model{Float64}()
                vars = MOI.add_variables(vm.source_model, 7)
                foreach(v -> MOI.add_constraint(vm.source_model, v, MOI.ZeroOne()), vars)
                ToQUBO.Compiler.variables!(vm, arch)
                x, x2 = vars[1], vars[7]
                ys = vars[2:6]
                s_eq = MOI.EqualTo(0.0)

                f_saf = MOI.ScalarAffineFunction(
                    vcat([MOI.ScalarAffineTerm(-L, x)], [MOI.ScalarAffineTerm(-1.0, y) for y in ys]),
                    L + 4.0,
                )
                ci_saf = MOI.ConstraintIndex{typeof(f_saf),typeof(s_eq)}(1)
                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                    vm, ci_saf, f_saf, s_eq, arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
                )
                @test occursin("Affine equality infeasibility", MOI.get(vm, MOI.RawStatusString()))

                f_sqf = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(-L, x, x2)],
                    [MOI.ScalarAffineTerm(-1.0, y) for y in ys],
                    L + 4.0,
                )
                ci_sqf = MOI.ConstraintIndex{typeof(f_sqf),typeof(s_eq)}(2)
                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                    vm, ci_sqf, f_sqf, s_eq, arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
                )
                @test occursin("Quadratic equality infeasibility", MOI.get(vm, MOI.RawStatusString()))

                f_snf = MOI.ScalarNonlinearFunction(
                    :+,
                    Any[
                        L + 4.0,
                        MOI.ScalarNonlinearFunction(:*, Any[-L, x, x2, ys[1]]),
                        (MOI.ScalarNonlinearFunction(:*, Any[-1.0, y]) for y in ys[2:5])...,
                    ],
                )
                ci_snf = MOI.ConstraintIndex{typeof(f_snf),typeof(s_eq)}(3)
                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                    vm, ci_snf, f_snf, s_eq, arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
                )
                @test occursin("Nonlinear equality infeasibility", MOI.get(vm, MOI.RawStatusString()))
            end

            # Emitted-residual sign-definiteness regression (Opus Round 1 B1 counterexample):
            # Exact source L + 1.0*w - L*y - x == 0 (with fixed integer w == 1) is
            # genuinely nonnegative (l_q = 0), but float parsing drops +1.0 into L so the
            # emitted residual g = L - L*y - x has exact minimum -1. Checking emitted g
            # declines the linear shortcut and falls back to g^2 (degree 2) / slack [0, 1].
            let
                model = ToQUBO.Optimizer{Float64}()
                w, _ = MOI.add_constrained_variable(model, MOI.Integer())
                MOI.add_constraint(model, w, MOI.Interval(1.0, 1.0))
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                f = MOI.ScalarAffineFunction(
                    [
                        MOI.ScalarAffineTerm(1.0, w),
                        MOI.ScalarAffineTerm(-L, y),
                        MOI.ScalarAffineTerm(-1.0, x),
                    ],
                    L,
                )
                ci = MOI.add_constraint(model, f, MOI.EqualTo(0.0))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                # Declined linear shortcut -> squared penalty has degree 2, never raw linear g.
                @test PBO.degree(model.g[ci]) == 2
                sb = MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]
                @test sb["certified"] === false
                @test occursin("rounded in floating-point arithmetic", sb["reason"])

                # Same emitted-residual check on SQF LT: L + 1.0*w - L*y - x*y <= 0.
                m_q = ToQUBO.Optimizer{Float64}()
                wq, _ = MOI.add_constrained_variable(m_q, MOI.Integer())
                MOI.add_constraint(m_q, wq, MOI.Interval(1.0, 1.0))
                (xq, yq), _ = MOI.add_constrained_variables(m_q, fill(MOI.ZeroOne(), 2))
                f_q = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(-1.0, xq, yq)],
                    [MOI.ScalarAffineTerm(1.0, wq), MOI.ScalarAffineTerm(-L, yq)],
                    L,
                )
                ci_q = MOI.add_constraint(m_q, f_q, MOI.LessThan(0.0))
                MOI.set(m_q, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    m_q,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, xq)], 0.0),
                )
                MOI.set(m_q, Attributes.Warnings(), false)
                MOI.optimize!(m_q)
                @test MOI.get(m_q, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test PBO.bounds(MOI.get(m_q, Attributes.SlackVariableEncodingFunction(), ci_q)) == (0.0, 1.0)
            end

            # Symmetric parse-loss audit under StableCompilation(true):
            # Both L*w1 - 1.0*w2 - L*w3 + x == 0 (g = x) and its negation compile
            # cleanly and are symmetrically flagged as uncertified by penalty certification.
            for σ in (1.0, -1.0)
                model = ToQUBO.Optimizer{Float64}()
                w1, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w2, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w3, _ = MOI.add_constrained_variable(model, MOI.Integer())
                for v in (w1, w2, w3)
                    MOI.add_constraint(model, v, MOI.Interval(1.0, 1.0))
                end
                x, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())
                f = MOI.ScalarAffineFunction(
                    [
                        MOI.ScalarAffineTerm(σ * L, w1),
                        MOI.ScalarAffineTerm(-σ * 1.0, w2),
                        MOI.ScalarAffineTerm(-σ * L, w3),
                        MOI.ScalarAffineTerm(σ * 1.0, x),
                    ],
                    0.0,
                )
                MOI.add_constraint(model, f, MOI.EqualTo(0.0))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.StableCompilation(), true)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                sb = MOI.get(model, Attributes.PenaltyPolicyMetadata())["sufficient_bound"]
                @test sb["certified"] === false
                @test occursin("rounded in floating-point arithmetic", sb["reason"])
            end

            # Benign IgnoreFeasibleConstraints(false) on genuinely redundant 0 == 0 compiles.
            let
                model = ToQUBO.Optimizer{Float64}()
                x, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())
                ci = MOI.add_constraint(
                    model,
                    MOI.ScalarAffineFunction(MOI.ScalarAffineTerm{Float64}[], 0.0),
                    MOI.EqualTo(0.0),
                )
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.IgnoreFeasibleConstraints(), false)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
            end

            # Non-quadratic methods (UnbalancedPenalty on SQF LT, AugmentedLagrangianPenalty on EQ)
            # do not take the QuadraticPenalty sign-definite shortcut and continue to compile.
            let
                m_ub = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(m_ub, fill(MOI.ZeroOne(), 2))
                ci_ub = MOI.add_constraint(
                    m_ub,
                    MOI.ScalarQuadraticFunction(
                        [MOI.ScalarQuadraticTerm(-1.0, x, y)],
                        [MOI.ScalarAffineTerm(-L, y)],
                        L,
                    ),
                    MOI.LessThan(0.0),
                )
                MOI.set(m_ub, Attributes.ConstraintEncodingMethod(), ci_ub, Attributes.UnbalancedPenalty())
                MOI.set(m_ub, Attributes.ConstraintEncodingPenaltyHint(), ci_ub, 1.0)
                MOI.set(m_ub, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    m_ub,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x)], 0.0),
                )
                MOI.set(m_ub, Attributes.Warnings(), false)
                MOI.optimize!(m_ub)
                @test MOI.get(m_ub, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED

                m_al = ToQUBO.Optimizer{Float64}()
                (ax, ay), _ = MOI.add_constrained_variables(m_al, fill(MOI.ZeroOne(), 2))
                ci_al = MOI.add_constraint(
                    m_al,
                    MOI.ScalarAffineFunction(
                        [MOI.ScalarAffineTerm(-1.0, ax), MOI.ScalarAffineTerm(-L, ay)],
                        L,
                    ),
                    MOI.EqualTo(0.0),
                )
                MOI.set(
                    m_al,
                    Attributes.ConstraintEncodingMethod(),
                    ci_al,
                    Attributes.AugmentedLagrangianPenalty(1.0, 1.0),
                )
                MOI.set(m_al, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    m_al,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, ax)], 0.0),
                )
                MOI.set(m_al, Attributes.Warnings(), false)
                MOI.optimize!(m_al)
                @test MOI.get(m_al, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
            end

            # Harmless fractional and wide-span controls compile cleanly across Float64/Float32/Float16.
            for (c1, c2, rhs) in (
                (1.0, 1e-8, 1.0),
                (1e8, -0.1, 0.0),
                (Float64(2^27 + 1), -1.0, 0.0),
            )
                model = ToQUBO.Optimizer{Float64}()
                (x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 2))
                f = MOI.ScalarAffineFunction{Float64}(
                    [MOI.ScalarAffineTerm{Float64}(c1, x), MOI.ScalarAffineTerm{Float64}(c2, y)],
                    0.0,
                )
                ci = MOI.add_constraint(model, f, MOI.EqualTo{Float64}(rhs))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction{Float64}([MOI.ScalarAffineTerm{Float64}(1.0, x)], 0.0),
                )
                MOI.set(model, Attributes.Discretize(), false)
                MOI.set(model, Attributes.Warnings(), false)
                MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.LOCALLY_SOLVED
                @test !isnothing(MOI.get(model, Attributes.ConstraintEncodingPenalty(), ci))
            end

            for (T, c1, c2) in (
                (Float32, 5000.0f0, -0.1f0),
                (Float16, Float16(32), Float16(-0.3)),
            )
                vm = ToQUBO.Virtual.Model{T}()
                (x, y), _ = MOI.add_constrained_variables(vm.source_model, fill(MOI.ZeroOne(), 2))
                ToQUBO.Compiler.variables!(vm, arch)
                MOI.set(vm, Attributes.Discretize(), false)
                MOI.set(vm, Attributes.Warnings(), false)
                f = MOI.ScalarAffineFunction{T}(
                    [MOI.ScalarAffineTerm{T}(c1, x), MOI.ScalarAffineTerm{T}(c2, y)],
                    zero(T),
                )
                s = MOI.EqualTo{T}(zero(T))
                ci = MOI.ConstraintIndex{typeof(f),typeof(s)}(1)
                p = ToQUBO.Compiler.constraint(vm, ci, f, s, arch)
                @test !isnothing(p) && !isempty(p)
            end
        end

        # 5. Indicator constraints (LT, GT, EQ) and custom-architecture bypass for all 3 guards.
        @testset "Indicator protection and custom architecture bypass" begin
            # Indicator with falsely redundant quadratic inner LT/GT is guarded.
            for σ in (1.0, -1.0)
                variants = ((1.0, L), (L, 1.0))
                choice = findfirst(variants) do (qcoeff, acoeff)
                    probe = ToQUBO.Optimizer{Float64}()
                    (pa, px, py), _ = MOI.add_constrained_variables(probe, fill(MOI.ZeroOne(), 3))
                    pf = MOI.ScalarQuadraticFunction(
                        [MOI.ScalarQuadraticTerm(σ * qcoeff, px, py)],
                        [MOI.ScalarAffineTerm(σ * acoeff, py)],
                        0.0,
                    )
                    ps = σ > 0 ? MOI.LessThan(L) : MOI.GreaterThan(-L)
                    ToQUBO.Compiler.variables!(probe, arch)
                    pg = ToQUBO.Compiler._parse(probe, pf, ps, arch)
                    pl, pu = PBO.bounds(pg)
                    return σ > 0 ? pu <= 0 : pl >= 0
                end
                @test !isnothing(choice)
                qcoeff, acoeff = variants[choice]

                model = ToQUBO.Optimizer{Float64}()
                (a, x, y), _ = MOI.add_constrained_variables(model, fill(MOI.ZeroOne(), 3))
                f = MOI.VectorQuadraticFunction(
                    [MOI.VectorQuadraticTerm(2, MOI.ScalarQuadraticTerm(σ * qcoeff, x, y))],
                    [
                        MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, a)),
                        MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(σ * acoeff, y)),
                    ],
                    [0.0, 0.0],
                )
                inner_set = σ > 0 ? MOI.LessThan(L) : MOI.GreaterThan(-L)
                MOI.add_constraint(model, f, MOI.Indicator{MOI.ACTIVATE_ON_ONE}(inner_set))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, a)], 0.0),
                )
                MOI.set(model, Attributes.Warnings(), false)
                @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Quadratic inequality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # Indicator with parse-cancelled SAF EQ inner constraint is guarded.
            let
                model = ToQUBO.Optimizer{Float64}()
                a, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())
                w1, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w2, _ = MOI.add_constrained_variable(model, MOI.Integer())
                w3, _ = MOI.add_constrained_variable(model, MOI.Integer())
                for v in (w1, w2, w3)
                    MOI.add_constraint(model, v, MOI.Interval(1.0, 1.0))
                end
                f = MOI.VectorAffineFunction(
                    [
                        MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, a)),
                        MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(L, w1)),
                        MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, w2)),
                        MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(-L, w3)),
                    ],
                    [0.0, 0.0],
                )
                MOI.add_constraint(model, f, MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.EqualTo(0.0)))
                MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
                MOI.set(
                    model,
                    MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
                    MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(-1.0, a)], 0.0),
                )
                MOI.set(model, Attributes.Warnings(), false)
                @test_throws ToQUBO.Compiler.CompilationError MOI.optimize!(model)
                @test MOI.get(model, Attributes.CompilationStatus()) == MOI.OTHER_ERROR
                @test occursin(
                    "Affine equality redundancy",
                    MOI.get(model, MOI.RawStatusString()),
                )
            end

            # Indicator inner infeasibility is guarded; custom architecture bypasses
            # redundancy, infeasibility, and exact sign-definite shortcut checks.
            let
                vm = ToQUBO.Virtual.Model{Float64}()
                (x, y), _ = MOI.add_constrained_variables(vm.source_model, fill(MOI.ZeroOne(), 2))
                ToQUBO.Compiler.variables!(vm, arch)
                f = MOI.ScalarQuadraticFunction(
                    [MOI.ScalarQuadraticTerm(-1.0, x, y)],
                    [MOI.ScalarAffineTerm(-L, y)],
                    L,
                )
                s = MOI.LessThan(0.0)
                ci = MOI.ConstraintIndex{typeof(f),typeof(s)}(1)
                g = ToQUBO.Compiler._parse(vm, f, s, arch)
                custom_arch = _QuadraticGuardTestArchitecture()

                @test isnothing(
                    ToQUBO.Compiler._verify_constraint_redundancy!(
                        vm, ci, f, s, custom_arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
                    ),
                )
                @test isnothing(
                    ToQUBO.Compiler._verify_constraint_infeasibility!(
                        vm, ci, f, s, custom_arch, ToQUBO.Compiler._DIRECT_CONSTRAINT,
                    ),
                )
                @test ToQUBO.Compiler._can_use_nonnegative_shortcut(0.0, g, custom_arch)
                @test !ToQUBO.Compiler._can_use_nonnegative_shortcut(0.0, g, arch)

                @test_throws ToQUBO.Compiler.CompilationError ToQUBO.Compiler._verify_constraint_infeasibility!(
                    vm, ci, f, s, arch, ToQUBO.Compiler._IndicatorConstraintContext(),
                )
            end
        end

        # 6. Exact order-independent _exact_pbf_bounds across float types and edge cases.
        @testset "Exact PBF bounds helper" begin
            w, x, y, z = VI(1), VI(2), VI(3), VI(4)
            for T in (Float16, Float32, Float64)
                big = ldexp(one(T), precision(T))
                big2 = ldexp(one(T), precision(T) + 1)
                sub = nextfloat(zero(T))
                fm = floatmax(T)

                # Catastrophic cancellation down to -1 and +1 across permutations.
                for perm in ((big2, one(T)), (one(T), big2))
                    f_neg = PBO.PBF{VI,T}(big2, x => -perm[1], y => -perm[2])
                    @test ToQUBO.Compiler._exact_pbf_bounds(f_neg) === (-one(T), big2)

                    f_pos = PBO.PBF{VI,T}(-big2, x => perm[1], y => perm[2])
                    @test ToQUBO.Compiler._exact_pbf_bounds(f_pos) === (-big2, one(T))
                end

                # Exact-zero cancellation returns +0.0 (no negative zero).
                f_zero = PBO.PBF{VI,T}(-(big + T(4)), x => big, y => T(2), z => T(2))
                lz, uz = ToQUBO.Compiler._exact_pbf_bounds(f_zero)
                @test lz === -(big + T(4))
                @test uz === zero(T) && !signbit(uz)

                # Inexact negative round-to-even and negative MSB carry-out.
                f_neg_tie_up = PBO.PBF{VI,T}(w => -big, x => -one(T), y => -one(T), z => -one(T))
                @test ToQUBO.Compiler._exact_pbf_bounds(f_neg_tie_up) === (-(big + T(4)), zero(T))
                f_neg_tie_dn = PBO.PBF{VI,T}(x => -big, y => -one(T))
                @test ToQUBO.Compiler._exact_pbf_bounds(f_neg_tie_dn) === (-big, zero(T))
                f_neg_carry = PBO.PBF{VI,T}(x => -prevfloat(big), y => -T(0.25), z => -T(0.25))
                @test ToQUBO.Compiler._exact_pbf_bounds(f_neg_carry) === (-big, zero(T))

                # Cancellation down to a single subnormal unit.
                f_sub = PBO.PBF{VI,T}(one(T), x => -one(T), y => -sub)
                @test ToQUBO.Compiler._exact_pbf_bounds(f_sub) === (-sub, one(T))

                # Intermediate overflow cancelled by opposite-sign constant remains finite.
                f_ovf_cancel = PBO.PBF{VI,T}(-fm, x => fm, y => fm)
                @test ToQUBO.Compiler._exact_pbf_bounds(f_ovf_cancel) === (-fm, fm)

                # Finite overflowing positive sum plus -Inf constant remains -Inf (not NaN).
                f_inf_fin = PBO.PBF{VI,T}(T(-Inf), x => fm, y => fm)
                @test ToQUBO.Compiler._exact_pbf_bounds(f_inf_fin) === (T(-Inf), T(-Inf))

                # True Inf + (-Inf) still produces NaN.
                f_inf_nan = PBO.PBF{VI,T}(T(-Inf), x => T(Inf))
                l_in, u_in = ToQUBO.Compiler._exact_pbf_bounds(f_inf_nan)
                @test l_in === T(-Inf) && isnan(u_in)

                # NaN coefficient returns (NaN, NaN).
                l_nan, u_nan = ToQUBO.Compiler._exact_pbf_bounds(PBO.PBF{VI,T}(x => T(NaN)))
                @test isnan(l_nan) && isnan(u_nan)

                # Empty, constant-only, and symmetric -0.0 constant.
                @test ToQUBO.Compiler._exact_pbf_bounds(PBO.PBF{VI,T}()) === (zero(T), zero(T))
                @test ToQUBO.Compiler._exact_pbf_bounds(PBO.PBF{VI,T}(T(-3))) === (T(-3), T(-3))
                @test ToQUBO.Compiler._exact_pbf_bounds(PBO.PBF{VI,T}(T(-0.0))) === (zero(T), zero(T))
            end

            # BigFloat deterministic PBO.varlt order independent of Dict layout, with exact
            # expected numeric values verifying the constant term is included.
            let
                big_bf = ldexp(BigFloat(1), precision(BigFloat))
                bf_plain = PBO.PBF{VI,BigFloat}(
                    big_bf,
                    x => -big_bf,
                    y => -BigFloat(1),
                    z => -BigFloat(1),
                )
                bf_perturbed = nothing
                for n_extra in (16, 32, 64, 128, 256, 512, 1024)
                    cand = PBO.PBF{VI,BigFloat}(big_bf)
                    for k in 10:(10 + n_extra)
                        cand[VI(k)] = BigFloat(1)
                    end
                    for k in 10:(10 + n_extra)
                        cand[VI(k)] = BigFloat(0)
                    end
                    cand[z] = -BigFloat(1)
                    cand[x] = -big_bf
                    cand[y] = -BigFloat(1)
                    if collect(keys(cand)) != collect(keys(bf_plain))
                        bf_perturbed = cand
                        break
                    end
                end
                # Confirm both dicts hold the exact same 4 keys in different raw iteration orders.
                @test !isnothing(bf_perturbed)
                @test length(bf_perturbed) == length(bf_plain) == 4
                @test Set(keys(bf_perturbed)) == Set(keys(bf_plain))
                @test collect(keys(bf_plain)) != collect(keys(bf_perturbed))
                # In PBO.varlt order, -big_bf is summed before -1, -1 so l_terms == -big_bf
                # and c0 + l_terms == 0, while u == c0 == big_bf.
                @test ToQUBO.Compiler._exact_pbf_bounds(bf_plain) == (BigFloat(0), big_bf)
                @test ToQUBO.Compiler._exact_pbf_bounds(bf_perturbed) == (BigFloat(0), big_bf)

                # Putting small negative terms before -big_bf in PBO.varlt order changes l to -2.
                bf_small_first = PBO.PBF{VI,BigFloat}(
                    big_bf,
                    x => -BigFloat(1),
                    y => -BigFloat(1),
                    z => -big_bf,
                )
                @test ToQUBO.Compiler._exact_pbf_bounds(bf_small_first) == (BigFloat(-2), big_bf)
            end
        end
    end

    return nothing
end

function test_compiler_constraints()
    @testset "→ Constraints" verbose = true begin
        test_compiler_constraints_quadratic()
        test_compiler_constraints_linear_penalty()
        test_compiler_constraints_linear_penalty_requires_hint()
        test_compiler_constraints_sign_definite_penalty()
        test_compiler_quadratic_inequality_bound_rounding()
        test_compiler_exact_constraint_bound_guards()
        test_compiler_constraints_quadratic_greater_than_always_feasible()
        test_compiler_constraints_feasibility_actions()
        test_compiler_affine_inequality_bound_rounding()
        test_compiler_constraints_strict_infeasible_status()
        test_compiler_constraints_equality_feasibility_classification()
        test_compiler_constraints_indicator_inner_infeasible_is_gated()
        test_compiler_constraints_sos1_domain_wall()
        test_compiler_constraints_sos1_domain_wall_indicator_activation()
        test_compiler_constraints_quadratic_indicator_keeps_inner_terms()
        test_compiler_constraints_indicator_interval_sets()
        test_compiler_constraints_trivial_indicator_inner_does_not_quadratize()
        test_compiler_constraints_boolean_logic_gadgets()
    end

    return nothing
end
