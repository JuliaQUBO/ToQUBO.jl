function _json_compatible(value)
    if value === nothing ||
       value isa String ||
       value isa Bool ||
       value isa Integer
        return true
    elseif value isa AbstractFloat
        return isfinite(value)
    elseif value isa AbstractVector
        return all(_json_compatible, value)
    elseif value isa AbstractDict
        return all(key isa String && _json_compatible(val) for (key, val) in value)
    else
        return false
    end
end

function _reformulation_test_model()
    model = ToQUBO.Optimizer{Float64}()
    x = MOI.add_variable(model)
    MOI.add_constraint(model, x, MOI.Integer())
    MOI.add_constraint(model, x, MOI.Interval(0.0, 3.0))
    y, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())

    c = MOI.add_constraint(
        model,
        MOI.ScalarAffineFunction{Float64}(
            MOI.ScalarAffineTerm{Float64}[
                MOI.ScalarAffineTerm{Float64}(1.0, x),
                MOI.ScalarAffineTerm{Float64}(1.0, y),
            ],
            0.0,
        ),
        MOI.LessThan(2.0),
    )

    MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
    MOI.set(
        model,
        MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(),
        MOI.ScalarAffineFunction{Float64}(MOI.ScalarAffineTerm{Float64}[], 0.0),
    )

    MOI.optimize!(model)

    return model, x, y, c
end

function _target_state(model, x, y)
    n = MOI.get(model.target_model, MOI.NumberOfVariables())
    state = zeros(Int, n)

    for vi in (x, y)
        for target in MOI.get(model, Attributes.VariableTargetVariables(), vi)
            state[target.value] = 1
        end
    end

    return state
end

function test_domain_wall_projection_accuracy()
    large = 2.0^54
    for prefix in (0, 8)
        model = ToQUBO.Optimizer{Float64}(QUBODrivers.ExactSampler.Optimizer)
        for bit in MOI.add_variables(model, prefix)
            MOI.add_constraint(model, bit, MOI.ZeroOne())
        end
        x = MOI.add_variable(model)
        MOI.add_constraint(model, x, MOI.Interval(-large, 1.0))
        MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(model, MOI.ObjectiveFunction{VI}(), x)
        MOI.set(model, Attributes.VariableEncodingMethod(), x, Encoding.DomainWall())
        MOI.set(model, Attributes.VariableEncodingSet(), x, [-large, 0.0, 1.0])
        MOI.optimize!(model)

        targets = MOI.get(model.target_model, MOI.ListOfVariableIndices())
        @test length(targets) == prefix + 2
        bits = ones(Int, length(targets))
        metadata = ToQUBO.reformulation_metadata(model)
        entry = only(entry for entry in metadata["original_variables"] if entry["id"] == x.value)
        @test metadata["schema_version"] == 1
        @test entry["encoding"]["type"] == "DomainWall"
        terms = entry["expansion_terms"]
        @test Dict(Tuple(term["variables"]) => term["coefficient"] for term in terms) ==
              Dict(() => -large, (prefix + 1,) => large, (prefix + 2,) => 1.0)
        if prefix == 8
            @test [term["variables"] for term in terms] == [Int[], [10], [9]]
        end

        @test ToQUBO.project_original_state(model, bits)[x] === 1.0
        @test ToQUBO.project_original_state(metadata, bits)[x.value] === 1.0
        backend = QUBOTools.backend(model; full_metadata = true)
        @test ToQUBO.project_original_state(backend, bits)[x.value] === 1.0
        serialized_copy = deepcopy(metadata)
        copy_entry = only(
            entry for entry in serialized_copy["original_variables"] if entry["id"] == x.value
        )
        reverse!(copy_entry["expansion_terms"])
        @test ToQUBO.project_original_state(serialized_copy, bits)[x.value] === 1.0

        result = only(
            i for i in 1:MOI.get(model, MOI.ResultCount())
            if all(y -> MOI.get(model.optimizer, MOI.VariablePrimal(i), y) == 1.0, targets)
        )
        @test MOI.get(model, MOI.VariablePrimal(result), x) === 1.0
        @test ToQUBO.source_objective_value(model; result) === 1.0
        @test ToQUBO.source_objective_value(model, 1; result) === 1.0
        @test ToQUBO.source_objective_values(model; result) == [1.0]
    end

    return nothing
end

function test_expansion_evaluation_arithmetic()
    function evaluate_constants(values)
        terms = [Dict("coefficient" => c, "variables" => Int[]) for c in values]
        return ToQUBO._evaluate_serialized_terms(terms, Int[])
    end

    for T in (Float16, Float32, Float64)
        unit = one(T)
        half_ulp = eps(unit) / T(2)
        tiny = nextfloat(zero(T))
        largest = floatmax(T)
        @test evaluate_constants(T[unit, half_ulp]) === unit
        @test evaluate_constants(T[unit, half_ulp, tiny]) === nextfloat(unit)
        @test evaluate_constants(T[-unit, -half_ulp, -tiny]) === -nextfloat(unit)
        @test evaluate_constants(T[unit, tiny, -unit]) === tiny
        @test evaluate_constants(T[largest, largest]) === T(Inf)
        @test evaluate_constants(T[largest, largest, -largest, -largest, unit]) === unit
    end

    @test evaluate_constants(Float64[]) === 0
    @test evaluate_constants([1//2, 2//3]) === 7//6
    @test evaluate_constants(Real[1.0, 2.0^-53, 2.0^-53, BigFloat(0)]) isa BigFloat
    @test evaluate_constants(Real[1.0, 2.0^-53, 2.0^-53, BigFloat(0)]) == 1
    @test isnan(evaluate_constants([Inf, 1.0, -Inf]))
    @test isnan(evaluate_constants([floatmax(Float64), floatmax(Float64), -Inf]))
    setprecision(BigFloat, 24) do
        @test evaluate_constants([1.0, 2.0^-53, nextfloat(0.0)]) === nextfloat(1.0)
    end

    x, y = VI(1), VI(2)
    f = PBO.PBF{VI,Float64}(x => 4.0, (x, y) => 2.0)
    visited = VI[]
    state = v -> (push!(visited, v); v == x ? 0.5 : 2.0)
    @test ToQUBO._evaluate_pbf(f, state) === 4.0
    @test visited == [v for (term, _) in f for v in term]

    product = PBO.PBF{VI,Float64}((x, y) => 1.0)
    empty!(visited)
    nonfinite = v -> (push!(visited, v); v == x ? 0.0 : Inf)
    @test isnan(ToQUBO._evaluate_pbf(product, nonfinite))
    @test visited == [x, y]
    @test_throws ErrorException ToQUBO._evaluate_pbf(product, [0.0])

    f32 = PBO.PBF{VI,Float32}(x => 3.0f0)
    @test ToQUBO._evaluate_pbf(f32, _ -> 0.5) === 1.5
    @test ToQUBO._evaluate_pbf(PBO.PBF{VI,Float32}(), Int[]) === 0.0f0
    integer = PBO.PBF{VI,Int}(x => 1, y => 1, VI(3) => 1)
    integer_state = Dict(first(term) => v for ((term, _), v) in zip(integer, (1.0, 2.0^-53, 2.0^-53)))
    @test ToQUBO._evaluate_pbf(integer, integer_state) === 1.0

    return nothing
end

function test_reformulation_metadata()
    @testset "→ Reformulation Metadata" begin
        model, x, y, c = _reformulation_test_model()
        metadata = ToQUBO.reformulation_metadata(model)

        @test _json_compatible(metadata)
        @test metadata["schema_version"] == 1
        @test metadata["source"]["variable_order"] == [x.value, y.value]
        @test metadata["target"]["num_variables"] ==
              MOI.get(model.target_model, MOI.NumberOfVariables())

        x_entry = only(entry for entry in metadata["original_variables"] if entry["id"] == x.value)
        y_entry = only(entry for entry in metadata["original_variables"] if entry["id"] == y.value)
        @test x_entry["expansion_variables"] == x_entry["target_variables"]
        @test y_entry["expansion_variables"] == y_entry["target_variables"]
        @test x_entry["encoded"] === true
        @test y_entry["encoded"] === true
        @test !_json_compatible(Dict{String,Any}("value" => Inf))

        @test ToQUBO.original_variables(model) == VI[x, y]
        @test ToQUBO.original_variables(metadata) == [x.value, y.value]

        auxiliary = ToQUBO.auxiliary_variables(metadata)
        @test !isempty(auxiliary)
        @test auxiliary == [entry["id"] for entry in metadata["auxiliary_variables"]]
        @test any(
            entry -> entry["owner"]["type"] == "constraint",
            metadata["auxiliary_variables"],
        )
        @test any(
            entry -> entry["constraint"]["id"] == c.value && entry["soft"] === false,
            metadata["constraint_encodings"],
        )
        @test any(
            entry -> entry["constraint"]["id"] == c.value,
            metadata["slack_variables"],
        )

        state = _target_state(model, x, y)
        projected = ToQUBO.project_original_state(model, state)
        @test projected[x] == 3.0
        @test projected[y] == 1.0

        serialized_projected = ToQUBO.project_original_state(metadata, state)
        @test serialized_projected[x.value] == 3.0
        @test serialized_projected[y.value] == 1.0

        unencoded_metadata = deepcopy(metadata)
        unencoded_entry = only(
            entry for entry in unencoded_metadata["original_variables"] if entry["id"] == x.value
        )
        unencoded_entry["encoded"] = false
        unencoded_entry["expansion_variables"] = Int[]
        unencoded_entry["expansion_terms"] = Dict{String,Any}[]
        @test_throws ErrorException ToQUBO.project_original_state(unencoded_metadata, state)

        dict_state = Dict(VI(i) => state[i] for i = 1:length(state))
        dict_projected = ToQUBO.project_original_state(model, dict_state)
        @test dict_projected[x] == 3.0
        @test dict_projected[y] == 1.0

        backend = QUBOTools.backend(model)
        @test_throws ErrorException ToQUBO.reformulation_metadata(backend)

        backend = QUBOTools.backend(model; full_metadata = true)
        backend_metadata = QUBOTools.metadata(backend)
        backend_reformulation = ToQUBO.reformulation_metadata(backend)

        @test _json_compatible(backend_metadata)
        @test backend_reformulation["source"]["variable_order"] == [x.value, y.value]
        @test ToQUBO.original_variables(backend) == [x.value, y.value]
        @test ToQUBO.auxiliary_variables(backend) == auxiliary

        backend_projected = ToQUBO.project_original_state(backend, state)
        @test backend_projected[x.value] == 3.0
        @test backend_projected[y.value] == 1.0

        @testset "Source projection accuracy" begin
            test_domain_wall_projection_accuracy()
            test_expansion_evaluation_arithmetic()
        end
    end

    return nothing
end
