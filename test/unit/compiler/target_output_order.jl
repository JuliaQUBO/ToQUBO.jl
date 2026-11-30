function _target_output_terms(model)
    target = MOI.get(model, Attributes.TargetModel())
    objective = MOI.get(target, MOI.ObjectiveFunction{MOI.ScalarQuadraticFunction{Float64}}())
    return (;
        constant = objective.constant,
        affine = [(t.variable.value, t.coefficient) for t in objective.affine_terms],
        quadratic = [
            (t.variable_1.value, t.variable_2.value, t.coefficient)
            for t in objective.quadratic_terms
        ],
    )
end

function _target_output_fixture(order; stable)
    model = ToQUBO.Optimizer{Float64}()
    x = MOI.add_variables(model, length(order))
    for v in x
        MOI.add_constraint(model, v, MOI.ZeroOne())
    end
    MOI.add_constraint(
        model,
        MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, x[i]) for i in (1, 2)], 0.0),
        MOI.EqualTo(1.0),
    )
    affine = [MOI.ScalarAffineTerm(Float64(i), x[i]) for i in order]
    quadratic = [
        MOI.ScalarQuadraticTerm(2.0 * i, x[i], x[mod1(i + 1, length(order))])
        for i in order
    ]
    _set_objective!(model, MOI.MIN_SENSE, MOI.ScalarQuadraticFunction(quadratic, affine, 7.0))
    MOI.set(model, Attributes.StableCompilation(), stable)
    MOI.optimize!(model)
    @test !_compiled_uses_qubo_fast_path(model)
    return model
end

function test_compiler_target_output_order()
    @testset "Stable target objective term order" begin
        @testset "Compiled Hamiltonian" begin
            forward = _target_output_terms(_target_output_fixture(1:12; stable = true))
            reversed = _target_output_terms(_target_output_fixture(12:-1:1; stable = true))
            ordinary_model = _target_output_fixture(1:12; stable = false)
            ordinary = _target_output_terms(ordinary_model)
            h = ToQUBO.Compiler._term_slots(ordinary_model.H)
            @test ordinary.affine == [(only(term).value, c) for (term, c) in h if length(term) == 1]
            @test ordinary.quadratic == [
                begin
                    x, y = term
                    (x.value, y.value, c)
                end for (term, c) in h if length(term) == 2
            ]
            @test forward.constant === reversed.constant === ordinary.constant
            @test forward.affine == reversed.affine == sort(ordinary.affine)
            @test forward.quadratic == reversed.quadratic
            pair_key(t) = minmax(t[1], t[2])
            @test issorted(forward.quadratic; by = pair_key)
            @test sort(forward.quadratic) == sort(ordinary.quadratic)
        end

        @testset "Direct QUBO copy preserves duplicate accumulation" begin
            model = ToQUBO.Optimizer{Float64}()
            x = MOI.add_variables(model, 4)
            for v in x
                MOI.add_constraint(model, v, MOI.ZeroOne())
            end
            large = 2.0^54
            quadratic = [
                MOI.ScalarQuadraticTerm(7.0, x[4], x[3]),
                MOI.ScalarQuadraticTerm(large, x[3], x[1]),
                MOI.ScalarQuadraticTerm(4.0, x[2], x[2]),
                MOI.ScalarQuadraticTerm(-large, x[1], x[3]),
                MOI.ScalarQuadraticTerm(1.0, x[3], x[1]),
                MOI.ScalarQuadraticTerm(0.0, x[4], x[1]),
            ]
            affine = [
                MOI.ScalarAffineTerm(large, x[3]),
                MOI.ScalarAffineTerm(3.0, x[2]),
                MOI.ScalarAffineTerm(-large, x[3]),
                MOI.ScalarAffineTerm(1.0, x[3]),
                MOI.ScalarAffineTerm(4.0, x[1]),
            ]
            objective = MOI.ScalarQuadraticFunction(quadratic, affine, 5.0)
            _set_objective!(model, MOI.MIN_SENSE, objective)
            MOI.optimize!(model)
            @test _compiled_uses_qubo_fast_path(model)
            ordinary = _target_output_terms(model)
            @test ordinary.affine == [(t.variable.value, t.coefficient) for t in affine]
            @test ordinary.quadratic == [
                (t.variable_1.value, t.variable_2.value, t.coefficient) for t in quadratic
            ]
            old_backend = _dense_qubo_data(QUBOTools.backend(model))
            @test old_backend.L[3] === 1.0
            @test old_backend.Q[1, 3] === 1.0

            MOI.set(model, Attributes.StableCompilation(), true)
            MOI.optimize!(model)
            @test _compiled_uses_qubo_fast_path(model)
            ordered = _target_output_terms(model)
            @test ordered.constant === ordinary.constant
            @test ordered.affine == ordinary.affine[[5, 2, 1, 3, 4]]
            @test ordered.quadratic == ordinary.quadratic[[2, 4, 5, 6, 3, 1]]
            @test _dense_qubo_data(QUBOTools.backend(model)) == old_backend
            @test _dense_qubo_data(QUBOTools.Model{Float64}(model.target_model)) == old_backend

            MOI.set(model, Attributes.StableCompilation(), false)
            MOI.optimize!(model)
            @test _target_output_terms(model) == ordinary
        end
    end

    return nothing
end
