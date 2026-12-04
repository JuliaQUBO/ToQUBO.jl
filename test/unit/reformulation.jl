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
        @test metadata["schema_version"] == 2
        @test entry["encoding"]["type"] == "DomainWall"
        @test entry["encoding"]["julia_type"] == "ToQUBO.Encoding.DomainWall{Core.Float64}"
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
        @test metadata["schema_version"] == 2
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

        @testset "Canonical schema v2 and Main-import invariance" begin
            test_reformulation_canonical_schema_v2()
        end
    end

    return nothing
end

function test_reformulation_canonical_schema_v2()
    # 1. Golden canonical type strings & exact alignment with Compiler._traversal_key.
    @testset "Golden canonical strings and compiler-order alignment" begin
        @test ToQUBO.Compiler._canonical_type_name(MOI.ScalarAffineFunction{Float64}) ==
              "MathOptInterface.ScalarAffineFunction{Core.Float64}"
        @test ToQUBO.Compiler._canonical_type_name(MOI.LessThan{Float64}) ==
              "MathOptInterface.LessThan{Core.Float64}"
        @test ToQUBO.Compiler._canonical_type_name(MOI.VariableIndex) ==
              "MathOptInterface.VariableIndex"
        @test ToQUBO.Compiler._canonical_type_name(MOI.ZeroOne) ==
              "MathOptInterface.ZeroOne"
        @test ToQUBO.Compiler._canonical_type_name(
            MOI.Indicator{MOI.ACTIVATE_ON_ONE,MOI.LessThan{Float64}},
        ) ==
              "MathOptInterface.Indicator{MathOptInterface.ActivationCondition(1),MathOptInterface.LessThan{Core.Float64}}"
        @test ToQUBO.Compiler._canonical_type_name(
            MOI.Indicator{MOI.ACTIVATE_ON_ZERO,MOI.LessThan{Float64}},
        ) ==
              "MathOptInterface.Indicator{MathOptInterface.ActivationCondition(0),MathOptInterface.LessThan{Core.Float64}}"
        @test ToQUBO._type_path(Encoding.Binary()) == "ToQUBO.Encoding.Binary{Core.Float64}"
        @test ToQUBO._type_path(Encoding.Mirror()) == "ToQUBO.Encoding.Mirror{Core.Float64}"
        @test ToQUBO._type_path(Attributes.QuadraticPenalty()) ==
              "ToQUBO.Attributes.QuadraticPenalty"
        @test ToQUBO._type_path(Attributes.UnbalancedPenalty(1.0, 2.0)) ==
              "ToQUBO.Attributes.UnbalancedPenalty{Core.Float64}"
        @test ToQUBO._type_path(Attributes.AugmentedLagrangianPenalty(1.0, 2.0)) ==
              "ToQUBO.Attributes.AugmentedLagrangianPenalty{Core.Float64}"

        model, x, y, c = _reformulation_test_model()
        metadata = ToQUBO.reformulation_metadata(model)
        @test metadata["schema_version"] == 2

        # Verify ID-first sorting and literal golden tied-ID ordering (including set_type tie-break).
        @test issorted([ref["id"] for ref in metadata["source"]["constraints"]])
        @test issorted([e["constraint"]["id"] for e in metadata["slack_variables"]])
        @test issorted([e["constraint"]["id"] for e in metadata["constraint_encodings"]])
        @test issorted([e["constraint"]["id"] for e in metadata["applied_penalties"]["constraints"]])

        all_cis = MOI.ConstraintIndex[]
        for (F, S) in MOI.get(model.source_model, MOI.ListOfConstraintTypesPresent())
            for ci in MOI.get(model.source_model, MOI.ListOfConstraintIndices{F,S}())
                push!(all_cis, ci)
                @test ToQUBO._constraint_sort_key(ci) == ToQUBO.Compiler._traversal_key(ci)
            end
        end
        sort!(all_cis; by = ToQUBO.Compiler._traversal_key)
        expected_source_refs = [ToQUBO._constraint_ref(ci) for ci in all_cis]
        @test metadata["source"]["constraints"] == expected_source_refs

        # Literal golden ordering for tied ID == 1 constraints:
        # 1. ScalarAffineFunction{Core.Float64} in LessThan{Core.Float64}
        # 2. VariableIndex in Integer  (set_type tie-break: Integer < Interval{Core.Float64})
        # 3. VariableIndex in Interval{Core.Float64}
        id1_refs = filter(ref -> ref["id"] == 1, metadata["source"]["constraints"])
        @test id1_refs == [
            Dict{String,Any}(
                "id" => 1,
                "function_type" => "MathOptInterface.ScalarAffineFunction{Core.Float64}",
                "set_type" => "MathOptInterface.LessThan{Core.Float64}",
            ),
            Dict{String,Any}(
                "id" => 1,
                "function_type" => "MathOptInterface.VariableIndex",
                "set_type" => "MathOptInterface.Integer",
            ),
            Dict{String,Any}(
                "id" => 1,
                "function_type" => "MathOptInterface.VariableIndex",
                "set_type" => "MathOptInterface.Interval{Core.Float64}",
            ),
        ]

        # Ref consistency across source.constraints, auxiliary owners, slack_variables,
        # constraint_encodings, and applied_penalties.
        expected_c_ref = Dict{String,Any}(
            "id" => c.value,
            "function_type" => "MathOptInterface.ScalarAffineFunction{Core.Float64}",
            "set_type" => "MathOptInterface.LessThan{Core.Float64}",
        )
        @test expected_c_ref in metadata["source"]["constraints"]
        @test only(metadata["constraint_encodings"])["constraint"] == expected_c_ref
        @test only(metadata["slack_variables"])["constraint"] == expected_c_ref
        @test only(metadata["applied_penalties"]["constraints"])["constraint"] == expected_c_ref
        @test isempty(metadata["applied_penalties"]["slack_variables"])

        # Also verify applied_penalties["slack_variables"] ref when slack encoding carries a penalty.
        let
            smodel = ToQUBO.Optimizer{Float64}()
            (sx, sy, sz), _ = MOI.add_constrained_variables(smodel, fill(MOI.ZeroOne(), 3))
            sf = MOI.ScalarAffineFunction(
                [
                    MOI.ScalarAffineTerm(1.0, sx),
                    MOI.ScalarAffineTerm(1.0, sy),
                    MOI.ScalarAffineTerm(1.0, sz),
                ],
                0.0,
            )
            sc = MOI.add_constraint(smodel, sf, MOI.LessThan(2.0))
            MOI.set(smodel, Attributes.SlackVariableEncodingMethod(), sc, Encoding.OneHot())
            MOI.set(smodel, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(smodel, MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(), sf)
            MOI.optimize!(smodel)
            smeta = ToQUBO.reformulation_metadata(smodel)
            @test only(smeta["applied_penalties"]["slack_variables"])["constraint"] ==
                  Dict{String,Any}(
                      "id" => sc.value,
                      "function_type" => "MathOptInterface.ScalarAffineFunction{Core.Float64}",
                      "set_type" => "MathOptInterface.LessThan{Core.Float64}",
                  )
        end
        aux_constraint_owners = [
            entry["owner"]["constraint"]
            for entry in metadata["auxiliary_variables"]
            if entry["owner"] !== nothing && entry["owner"]["type"] == "constraint"
        ]
        @test !isempty(aux_constraint_owners)
        @test all(==(expected_c_ref), aux_constraint_owners)

        # Encoding & penalty-method julia_type golden checks.
        x_entry = only(e for e in metadata["original_variables"] if e["id"] == x.value)
        y_entry = only(e for e in metadata["original_variables"] if e["id"] == y.value)
        @test x_entry["encoding"]["julia_type"] == "ToQUBO.Encoding.Binary{Core.Float64}"
        @test y_entry["encoding"]["julia_type"] == "ToQUBO.Encoding.Mirror{Core.Float64}"
        @test only(metadata["constraint_encodings"])["method"]["julia_type"] ==
              "ToQUBO.Attributes.QuadraticPenalty"

        # Canonical type strings in variable-constraint and omitted-constraint certification reasons.
        let
            oh_model = ToQUBO.Optimizer{Float64}()
            ox = MOI.add_variable(oh_model)
            MOI.add_constraint(oh_model, ox, MOI.Integer())
            MOI.add_constraint(oh_model, ox, MOI.Interval(0.0, 2.0))
            MOI.set(oh_model, Attributes.VariableEncodingMethod(), ox, Encoding.OneHot())
            MOI.set(oh_model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(oh_model, MOI.ObjectiveFunction{VI}(), ox)
            MOI.optimize!(oh_model)
            ok_v, reason_v = ToQUBO.Compiler._verify_variable_constraint_enforced_rational(
                oh_model,
                nothing,
                ox,
                MOI.Interval(0.0, 1.0),
            )
            @test ok_v === false
            @test occursin(
                "(MathOptInterface.VariableIndex in MathOptInterface.Interval{Core.Float64})",
                reason_v,
            )

            f_unsat = MOI.ScalarAffineFunction([MOI.ScalarAffineTerm(1.0, ox)], 0.0)
            s_unsat = MOI.LessThan(0.0)
            ci_unsat = MOI.ConstraintIndex{typeof(f_unsat),typeof(s_unsat)}(1)
            ok_o, reason_o = ToQUBO.Compiler._verify_omitted_constraint_satisfied_rational(
                oh_model,
                ci_unsat,
                f_unsat,
                s_unsat,
            )
            @test ok_o === false
            @test occursin(
                "(MathOptInterface.ScalarAffineFunction{Core.Float64} in MathOptInterface.LessThan{Core.Float64})",
                reason_o,
            )
        end

        # Round-trip through QUBOTools.backend preserves schema v2 and canonical strings.
        backend = QUBOTools.backend(model; full_metadata = true)
        rt = ToQUBO.reformulation_metadata(backend)
        @test rt["schema_version"] == 2
        @test rt["source"]["constraints"] == expected_source_refs
        @test only(rt["constraint_encodings"])["constraint"] == expected_c_ref
    end

    # 2. Synthetic schema v1 compatibility fixture (internally consistent with v0.8.x format).
    @testset "Schema v1 reader compatibility" begin
        v1_c_ref = Dict{String,Any}(
            "id" => 1,
            "function_type" => "ScalarAffineFunction{Float64}",
            "set_type" => "LessThan{Float64}",
        )
        v1_fixture = Dict{String,Any}(
            "schema_version" => 1,
            "package" => Dict{String,Any}("name" => "ToQUBO", "version" => "0.8.3"),
            "source" => Dict{String,Any}(
                "num_variables" => 2,
                "variable_order" => [1, 2],
                "constraints" => [deepcopy(v1_c_ref)],
            ),
            "target" => Dict{String,Any}(
                "num_variables" => 4,
                "variable_order" => [1, 2, 3, 4],
                "sense" => "min",
                "scale" => 1.0,
                "offset" => 0.0,
            ),
            "original_variables" => [
                Dict{String,Any}(
                    "id" => 1,
                    "name" => "x",
                    "encoded" => true,
                    "target_variables" => [1, 2],
                    "encoding" => Dict{String,Any}(
                        "type" => "Binary",
                        "julia_type" => "ToQUBO.Encoding.Binary{Float64}",
                    ),
                    "expansion_variables" => [1, 2],
                    "expansion_terms" => [
                        Dict{String,Any}("variables" => [1], "coefficient" => 1.0),
                        Dict{String,Any}("variables" => [2], "coefficient" => 2.0),
                    ],
                    "penalty" => nothing,
                    "penalty_terms" => nothing,
                ),
                Dict{String,Any}(
                    "id" => 2,
                    "name" => "y",
                    "encoded" => true,
                    "target_variables" => [3],
                    "encoding" => Dict{String,Any}(
                        "type" => "Mirror",
                        "julia_type" => "ToQUBO.Encoding.Mirror{Float64}",
                    ),
                    "expansion_variables" => [3],
                    "expansion_terms" => [
                        Dict{String,Any}("variables" => [3], "coefficient" => 1.0),
                    ],
                    "penalty" => nothing,
                    "penalty_terms" => nothing,
                ),
            ],
            "target_variables" => [
                Dict{String,Any}("id" => 1, "role" => "source", "owner" => Dict{String,Any}("type" => "source_variable", "id" => 1), "encoding" => nothing),
                Dict{String,Any}("id" => 2, "role" => "source", "owner" => Dict{String,Any}("type" => "source_variable", "id" => 1), "encoding" => nothing),
                Dict{String,Any}("id" => 3, "role" => "source", "owner" => Dict{String,Any}("type" => "source_variable", "id" => 2), "encoding" => nothing),
                Dict{String,Any}("id" => 4, "role" => "constraint", "owner" => Dict{String,Any}("type" => "constraint", "constraint" => deepcopy(v1_c_ref)), "encoding" => nothing),
            ],
            "auxiliary_variables" => [
                Dict{String,Any}("id" => 4, "role" => "constraint"),
            ],
            "slack_variables" => [
                Dict{String,Any}("constraint" => deepcopy(v1_c_ref), "target_variables" => [4]),
            ],
            "constraint_encodings" => [
                Dict{String,Any}(
                    "constraint" => deepcopy(v1_c_ref),
                    "method" => Dict{String,Any}(
                        "type" => "QuadraticPenalty",
                        "julia_type" => "ToQUBO.Attributes.QuadraticPenalty",
                    ),
                    "penalty" => 1.0,
                    "soft" => false,
                    "terms" => Dict{String,Any}[],
                ),
            ],
            "applied_penalties" => Dict{String,Any}(
                "constraints" => [Dict{String,Any}("constraint" => deepcopy(v1_c_ref), "penalty" => 1.0)],
                "variables" => Dict{String,Any}[],
                "slack_variables" => Dict{String,Any}[],
            ),
            "penalty_policy" => Dict{String,Any}("policy" => "ObjectiveRangePenalty"),
        )
        v1_snapshot = deepcopy(v1_fixture)

        wrapped = Dict{String,Any}(
            "toqubo" => Dict{String,Any}("reformulation" => deepcopy(v1_fixture)),
        )
        wrapped_snapshot = deepcopy(wrapped)
        qt_model = QUBOTools.Model{Int,Float64,Int}(
            Set([1, 2, 3, 4]),
            Dict{Int,Float64}(1 => 1.0),
            Dict{Tuple{Int,Int},Float64}();
            metadata = deepcopy(wrapped),
        )

        state = [1, 1, 1, 0]
        for container in (v1_fixture, wrapped, qt_model)
            md = ToQUBO.reformulation_metadata(container)
            # Stored schema_version and legacy strings are preserved without relabeling.
            @test md["schema_version"] == 1
            @test only(md["source"]["constraints"])["function_type"] == "ScalarAffineFunction{Float64}"
            @test first(md["original_variables"])["encoding"]["julia_type"] == "ToQUBO.Encoding.Binary{Float64}"
            @test ToQUBO.original_variables(container) == [1, 2]
            @test ToQUBO.auxiliary_variables(container) == [4]
            @test ToQUBO.project_original_state(container, state) == Dict(1 => 3.0, 2 => 1.0)
        end
        # Readers must not mutate input dictionaries.
        @test v1_fixture == v1_snapshot
        @test wrapped == wrapped_snapshot
    end

    # 3. Subprocess Main-import invariance test covering full reformulation_metadata,
    #    tied-ID ordering, Indicator enum, parameterized penalty method, rejected incumbent
    #    penalty_policy reason, and complete FeasibilityResult / _constraint_measurements order
    #    across both StableCompilation(true) and StableCompilation(false).
    @testset "Subprocess Main-import invariance" begin
        worker_script = raw"""
        import ToQUBO
        import QUBODrivers
        const MOI = ToQUBO.MOI
        const Attributes = ToQUBO.Attributes
        const Encoding = ToQUBO.Encoding

        length(ARGS) == 1 || error("Expected 1 arg: mode")
        mode = ARGS[1]

        (!isdefined(Main, :ScalarAffineFunction) && !isdefined(Main, :LessThan)) ||
            error("Unexpected pre-imported MOI symbols in Main")
        if mode == "imported_partial"
            # Import ScalarAffineFunction (but NOT VectorAffineFunction / VariableIndex) so
            # string(F) would reverse tied id==1 order between c_lt and c_ind / VariableIndex.
            import ToQUBO.MOI:
                ScalarAffineFunction, LessThan, GreaterThan, ZeroOne, Integer, Interval,
                Indicator, ACTIVATE_ON_ONE, ActivationCondition
            import ToQUBO.Encoding: Binary, Mirror
            import ToQUBO.Attributes: QuadraticPenalty, UnbalancedPenalty
            Main.ScalarAffineFunction === MOI.ScalarAffineFunction || error("Import mismatch")
            string(MOI.ScalarAffineFunction{Float64}) == "ScalarAffineFunction{Float64}" ||
                error("Expected stripped ScalarAffineFunction display string")
            (string(MOI.VectorAffineFunction{Float64}) < string(MOI.ScalarAffineFunction{Float64})) ||
                error("Expected display-order reversal between VectorAffineFunction and ScalarAffineFunction")
            string(typeof(Encoding.Binary())) == "Binary{Float64}" ||
                error("Expected stripped Binary display string")
            string(typeof(Attributes.UnbalancedPenalty(1.0, 2.0))) == "UnbalancedPenalty{Float64}" ||
                error("Expected stripped UnbalancedPenalty display string")
        elseif mode == "imported_all"
            import ToQUBO.MOI:
                ScalarAffineFunction, VectorAffineFunction, VariableIndex, LessThan,
                GreaterThan, ZeroOne, Integer, Interval, Indicator, ACTIVATE_ON_ONE,
                ActivationCondition
            import ToQUBO.Encoding: Binary, Mirror
            import ToQUBO.Attributes: QuadraticPenalty, UnbalancedPenalty
            Main.VectorAffineFunction === MOI.VectorAffineFunction || error("Import mismatch")
            Main.VariableIndex === MOI.VariableIndex || error("Import mismatch")
            string(MOI.VectorAffineFunction{Float64}) == "VectorAffineFunction{Float64}" ||
                error("Expected stripped VectorAffineFunction display string")
            string(MOI.VariableIndex) == "VariableIndex" ||
                error("Expected stripped VariableIndex display string")
        elseif mode != "plain"
            error("Unknown mode: $mode")
        end

        function canonical_json(io::IO, x)
            if x === nothing
                print(io, "null")
            elseif x isa Base.Bool
                print(io, x ? "true" : "false")
            elseif x isa Base.Integer
                print(io, x)
            elseif x isa Base.AbstractFloat
                print(io, repr(Float64(x)))
            elseif x isa Base.AbstractString
                print(io, repr(String(x)))
            elseif x isa Base.AbstractVector
                print(io, "[")
                for (i, v) in enumerate(x)
                    i > 1 && print(io, ",")
                    canonical_json(io, v)
                end
                print(io, "]")
            elseif x isa Base.AbstractDict
                print(io, "{")
                for (i, k) in enumerate(sort!(collect(keys(x)); by = string))
                    i > 1 && print(io, ",")
                    print(io, repr(string(k)), ":")
                    canonical_json(io, x[k])
                end
                print(io, "}")
            else
                error("Unsupported JSON value: $(typeof(x))")
            end
        end

        function run_case(stable::Bool)
            model = ToQUBO.Optimizer{Float64}(QUBODrivers.ExactSampler.Optimizer)
            x = MOI.add_variable(model)
            MOI.add_constraint(model, x, MOI.Integer())
            MOI.add_constraint(model, x, MOI.Interval(0.0, 1.0))
            y, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())
            a, _ = MOI.add_constrained_variable(model, MOI.ZeroOne())

            # Hard affine LessThan (shares id=1 with VariableIndex-in-Integer,
            # VariableIndex-in-Interval, c_gt, and c_ind).
            f_lt = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(1.0, x), MOI.ScalarAffineTerm(1.0, y)],
                0.0,
            )
            c_lt = MOI.add_constraint(model, f_lt, MOI.LessThan(1.0))
            MOI.set(model, Attributes.ConstraintEncodingMethod(), c_lt, Attributes.UnbalancedPenalty(1.0, 2.0))
            MOI.set(model, Attributes.ConstraintEncodingPenaltyHint(), c_lt, 1.0)

            # Soft affine GreaterThan (violated at x=0, y=0) to test soft_by_constraint_type.
            f_gt = MOI.ScalarAffineFunction(
                [MOI.ScalarAffineTerm(1.0, x), MOI.ScalarAffineTerm(1.0, y)],
                0.0,
            )
            c_gt = MOI.add_constraint(model, f_gt, MOI.GreaterThan(2.0))
            MOI.set(model, Attributes.SoftConstraint(), c_gt, true)
            MOI.set(model, Attributes.ConstraintEncodingPenaltyHint(), c_gt, 0.1)

            # Indicator constraint with Base.Enum ACTIVATE_ON_ONE (also id=1).
            f_ind = MOI.VectorAffineFunction(
                [
                    MOI.VectorAffineTerm(1, MOI.ScalarAffineTerm(1.0, a)),
                    MOI.VectorAffineTerm(2, MOI.ScalarAffineTerm(1.0, y)),
                ],
                [0.0, 0.0],
            )
            c_ind = MOI.add_constraint(
                model,
                f_ind,
                MOI.Indicator{MOI.ACTIVATE_ON_ONE}(MOI.LessThan(0.0)),
            )

            # Infeasible PenaltyIncumbent to populate penalty_policy["incumbent"]["reason"].
            MOI.set(model, Attributes.VariablePenaltyIncumbent(), x, 1.0)
            MOI.set(model, Attributes.VariablePenaltyIncumbent(), y, 1.0)
            MOI.set(model, Attributes.VariablePenaltyIncumbent(), a, 0.0)

            MOI.set(model, MOI.ObjectiveSense(), MOI.MIN_SENSE)
            MOI.set(model, MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(), f_lt)
            MOI.set(model, Attributes.StableCompilation(), stable)
            MOI.set(model, Attributes.Warnings(), false)
            MOI.optimize!(model)

            metadata = ToQUBO.reformulation_metadata(model)
            report = ToQUBO.feasibility_report(model)
            r1 = first(report.results)
            # Locate a multi-violation sample where both id==1 hard constraints (c_lt and c_ind) fail.
            r_multi = first(r for r in report.results if r.violation_count >= 2)
            multi_viols = ToQUBO.violations(model; result = r_multi.result)
            all_measurements = ToQUBO._constraint_measurements(model, r_multi.result)

            length(multi_viols) >= 2 || error("Expected at least 2 violations on multi-violation sample")
            [
                (v.constraint.value, ToQUBO.Compiler._canonical_type_name(v.function_type))
                for v in multi_viols
            ] == [
                (1, "MathOptInterface.ScalarAffineFunction{Core.Float64}"),
                (1, "MathOptInterface.VectorAffineFunction{Core.Float64}"),
            ] || error("Unexpected tied-ID violation ordering: $multi_viols")

            id1_measurements = [
                (
                    ToQUBO.Compiler._canonical_type_name(m.function_type),
                    ToQUBO.Compiler._canonical_type_name(m.set_type),
                )
                for m in all_measurements if m.constraint.value == 1
            ]
            id1_measurements == [
                ("MathOptInterface.ScalarAffineFunction{Core.Float64}", "MathOptInterface.GreaterThan{Core.Float64}"),
                ("MathOptInterface.ScalarAffineFunction{Core.Float64}", "MathOptInterface.LessThan{Core.Float64}"),
                ("MathOptInterface.VariableIndex", "MathOptInterface.Integer"),
                ("MathOptInterface.VariableIndex", "MathOptInterface.Interval{Core.Float64}"),
                (
                    "MathOptInterface.VectorAffineFunction{Core.Float64}",
                    "MathOptInterface.Indicator{MathOptInterface.ActivationCondition(1),MathOptInterface.LessThan{Core.Float64}}",
                ),
            ] || error("Unexpected tied-ID _constraint_measurements ordering: $id1_measurements")

            # Spot-check expected canonical strings in every process (never strippable).
            metadata["schema_version"] == 2 || error("Expected schema_version == 2")
            occursin(
                "MathOptInterface.ScalarAffineFunction{Core.Float64} in MathOptInterface.LessThan{Core.Float64}",
                metadata["penalty_policy"]["incumbent"]["reason"],
            ) || error("Missing canonical incumbent reason")
            any(
                ref ->
                    ref["set_type"] ==
                    "MathOptInterface.Indicator{MathOptInterface.ActivationCondition(1),MathOptInterface.LessThan{Core.Float64}}",
                metadata["source"]["constraints"],
            ) || error("Missing canonical Indicator set_type")
            any(
                e ->
                    e["method"]["julia_type"] ==
                    "ToQUBO.Attributes.UnbalancedPenalty{Core.Float64}",
                metadata["constraint_encodings"],
            ) || error("Missing canonical UnbalancedPenalty julia_type")
            haskey(
                r1.by_constraint_type,
                "MathOptInterface.ScalarAffineFunction{Core.Float64} in MathOptInterface.LessThan{Core.Float64}",
            ) || error("Missing canonical by_constraint_type key")
            haskey(
                r1.soft_by_constraint_type,
                "MathOptInterface.ScalarAffineFunction{Core.Float64} in MathOptInterface.GreaterThan{Core.Float64}",
            ) || error("Missing canonical soft_by_constraint_type key")

            return Dict{String,Any}(
                "metadata" => metadata,
                "feasibility" => Dict{String,Any}(
                    "feasible" => r1.feasible,
                    "violation_count" => r1.violation_count,
                    "max_violation" => r1.max_violation,
                    "total_violation" => r1.total_violation,
                    "soft_violation_count" => r1.soft_violation_count,
                    "soft_max_violation" => r1.soft_max_violation,
                    "soft_total_violation" => r1.soft_total_violation,
                    "by_constraint_type" => Dict{String,Any}(
                        k => Dict{String,Any}(
                            "count" => v.count,
                            "violation_count" => v.violation_count,
                            "max_violation" => v.max_violation,
                            "total_violation" => v.total_violation,
                        ) for (k, v) in r1.by_constraint_type
                    ),
                    "soft_by_constraint_type" => Dict{String,Any}(
                        k => Dict{String,Any}(
                            "count" => v.count,
                            "violation_count" => v.violation_count,
                            "max_violation" => v.max_violation,
                            "total_violation" => v.total_violation,
                        ) for (k, v) in r1.soft_by_constraint_type
                    ),
                    "multi_violations" => [
                        Dict{String,Any}(
                            "id" => v.constraint.value,
                            "function_type" => ToQUBO.Compiler._canonical_type_name(v.function_type),
                            "set_type" => ToQUBO.Compiler._canonical_type_name(v.set_type),
                            "soft" => v.soft,
                            "violation" => v.violation,
                        ) for v in multi_viols
                    ],
                    "all_measurements" => [
                        Dict{String,Any}(
                            "id" => m.constraint.value,
                            "function_type" => ToQUBO.Compiler._canonical_type_name(m.function_type),
                            "set_type" => ToQUBO.Compiler._canonical_type_name(m.set_type),
                            "soft" => m.soft,
                            "violation" => m.violation,
                        ) for m in all_measurements
                    ],
                ),
            )
        end

        payload = Dict{String,Any}(
            "stable_true" => run_case(true),
            "stable_false" => run_case(false),
        )
        buf = IOBuffer()
        canonical_json(buf, payload)
        print(String(take!(buf)))
        """

        mktempdir() do tmpdir
            script_path = joinpath(tmpdir, "main_import_worker.jl")
            write(script_path, worker_script)
            path_sep = Sys.iswindows() ? ";" : ":"
            base_cmd = `$(Base.julia_cmd()) --startup-file=no --history-file=no --threads=1 $script_path`
            env = Dict{String,String}("JULIA_LOAD_PATH" => join(Base.LOAD_PATH, path_sep))
            active_project = Base.active_project()
            if active_project !== nothing
                env["JULIA_PROJECT"] = active_project
            end
            plain_out = read(addenv(`$base_cmd plain`, env), String)
            partial_out = read(addenv(`$base_cmd imported_partial`, env), String)
            all_out = read(addenv(`$base_cmd imported_all`, env), String)
            @test !isempty(plain_out)
            @test plain_out == partial_out
            @test plain_out == all_out
        end
    end

    return nothing
end
