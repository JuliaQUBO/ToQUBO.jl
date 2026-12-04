# Gathering Results

After running `optimize!(model)`, you can retrieve various information about the solutions and the solving process.

## Solution Status

### Termination Status

The termination status indicates how the optimization process ended:

```julia
status = termination_status(model)
```

Common termination statuses include:
- `OPTIMAL`: The solver found an optimal solution
- `LOCALLY_SOLVED`: A locally optimal solution was found
- `TIME_LIMIT`: The solver stopped due to time limit
- `ITERATION_LIMIT`: The solver stopped due to iteration limit

### Primal Status

The primal status indicates the quality of the primal solution:

```julia
pstatus = primal_status(model)
```

A status of `FEASIBLE_POINT` indicates that a valid solution was found.

### Solution Summary

For a quick overview of the optimization result:

```julia
solution_summary(model)
```

## Retrieving Variable Values

### Single Solution

Get the value of a single variable:

```julia
x_value = value(x)
```

Get values of an array of variables:

```julia
x_values = value.(x)
```

### Multiple Solutions

Many QUBO solvers, especially quantum annealers and samplers, return multiple solutions. Access them using the `result` keyword:

```julia
# Number of solutions found
n_solutions = result_count(model)

# Access the i-th solution
for i in 1:n_solutions
    xi = value.(x, result = i)
    println("Solution $i: $xi")
end
```

!!! tip "Best Solution"
    By default (without specifying `result`), `value` returns the best solution found.

## Feasibility and Constraint Violations

For constrained models, inspect feasibility separately from the objective value.
`violations` reports the source constraints violated by a sampled result after
projecting the QUBO solution back to the source variables. `is_feasible` checks
one result, and `feasibility_report` summarizes one or more results.

```julia
violated = ToQUBO.violations(model; result = 1, atol = 1e-6)
ok = ToQUBO.is_feasible(model; result = 1)
report = ToQUBO.feasibility_report(model)
```

For JuMP models, pass the `JuMP.Model` directly. For low-level MOI usage, pass
the `ToQUBO.Optimizer`.

```@example feasibility-results
using JuMP
using QUBODrivers
using ToQUBO
using ToQUBO: Attributes

model = Model(() -> ToQUBO.Optimizer(ExactSampler.Optimizer))
@variable(model, x[1:2], Bin)
@objective(model, Max, 3x[1] + 3x[2])
capacity = @constraint(model, x[1] + x[2] <= 1)

# Deliberately undersize this penalty to demonstrate infeasibility reporting.
set_attribute(capacity, Attributes.ConstraintEncodingPenaltyHint(), -0.1)

optimize!(model)

violated = ToQUBO.violations(model; result = 1)
first(violated).violation
```

The feasibility helpers use the same `result` indexing as `value` and
`objective_value`, so sampling runs can be summarized as rates:

```@example feasibility-results
report = ToQUBO.feasibility_report(model; result = 1:result_count(model))
report.feasible_count / report.result_count
```

## Feasibility in Solve Results

Samplers solve the *unconstrained* target model, so on their own they report
`FEASIBLE_POINT` for every sample. By default, ToQUBO re-checks each queried
result against the source constraints and reports `INFEASIBLE_POINT` for
samples that violate them:

```@example feasibility-results
primal_status(model) # result 1 violates the capacity constraint
```

Set `Attributes.PrimalFeasibilityCheck()` to `false` to restore the sampler's
raw status. Like any JuMP model modification, setting the attribute marks the
model dirty, so re-optimize before querying results again:

```@example feasibility-results
set_attribute(model, Attributes.PrimalFeasibilityCheck(), false)
optimize!(model)
primal_status(model)
```

```@example feasibility-results
set_attribute(model, Attributes.PrimalFeasibilityCheck(), true) # hide
optimize!(model) # hide
nothing # hide
```

`objective_value` reports the target QUBO energy, which includes the penalty
terms introduced by the reformulation. `source_objective_value` evaluates the
original objective function on the decoded solution instead, so the two differ
exactly when a penalty is active:

```@example feasibility-results
(objective_value(model), ToQUBO.source_objective_value(model))
```

To check every sampling run automatically, enable
`Attributes.AutoFeasibilityReport()`. After each solve, ToQUBO computes a
[`ToQUBO.feasibility_report`](@ref) over all results, caches it for later
`feasibility_report` calls, and warns when any sample is infeasible. The
warning respects `Attributes.Warnings()`.

```julia
set_attribute(model, Attributes.AutoFeasibilityReport(), true)
optimize!(model)
# ┌ Warning: 1 of 16 sampled result(s) violate source constraints ...
```

Constraint violations are measured as follows:

| Source constraint type | Violation measure |
|:--|:--|
| Variable bounds and scalar affine/quadratic `EqualTo`, `LessThan`, `GreaterThan`, `Interval` | `MOI.Utilities.distance_to_set(value, set)` |
| `VectorOfVariables` in `SOS1` | Sum of absolute values outside the largest-magnitude entry |
| Affine/quadratic `Indicator` | Zero when inactive; otherwise the inner scalar-set violation |

Each `ConstraintViolation` includes the source constraint index, function type,
set type, evaluated source-function value, raw residual, nonnegative violation
magnitude, projected values for variables referenced by that constraint, and
whether the constraint was marked with
[`ToQUBO.Attributes.SoftConstraint`](@ref) (`soft::Bool`).
For encoded integer variables, the projected source values are the compiler's
decoded values for the sampled binary state; continuous discretizations report
the decoded grid value.

### Soft Constraints and Penalized Preferences

Constraints that represent soft preferences rather than hard feasibility
requirements can be marked with [`ToQUBO.Attributes.SoftConstraint`](@ref):

```julia
set_attribute(preference, Attributes.SoftConstraint(), true)
set_attribute(preference, Attributes.ConstraintEncodingPenaltyHint(), -0.5)
```

Marking a constraint with `SoftConstraint()` does not remove its compiled
penalty term from the QUBO Hamiltonian or reduce its initial automatically
inferred penalty coefficient. To give a soft constraint a bounded preference
weight instead of an exact-penalty coefficient, pair `SoftConstraint()` with
[`ToQUBO.Attributes.ConstraintPenaltyScale`](@ref),
[`ToQUBO.Attributes.ConstraintPenaltyOffset`](@ref), or an explicit
[`ToQUBO.Attributes.ConstraintEncodingPenaltyHint`](@ref).

Soft constraints still have their residuals and violation magnitudes measured:
- `ToQUBO.violations(model; result = i)` includes violated soft constraints by
  default with `v.soft == true` (pass `include_soft = false` to filter to hard
  constraints only).
- `ToQUBO.is_feasible`, `FeasibilityResult.feasible`, `primal_status`,
  `Attributes.AutoFeasibilityReport()`, and iterative penalty refinement under
  `Attributes.MaxPenaltyUpdates()` reflect hard constraints only.
- `FeasibilityResult` exposes `soft_violation_count`, `soft_max_violation`,
  `soft_total_violation`, and `soft_by_constraint_type` alongside the
  hard-constraint fields (`violation_count`, `max_violation`,
  `total_violation`, `by_constraint_type`), and `FeasibilityReport` exposes
  `soft_violation_count`, `soft_max_violation`, and `soft_total_violation`
  across the summarized results. Dictionary keys in `by_constraint_type` and
  `soft_by_constraint_type` use canonical defining-module type names
  (`"<canonical function type> in <canonical set type>"`, e.g.,
  `"MathOptInterface.ScalarAffineFunction{Core.Float64} in MathOptInterface.LessThan{Core.Float64}"`)
  and measurements are sorted by canonical constraint traversal order,
  independently of `Main` imports.

## Objective Value

### Single Solution

Get the objective value of the best solution:

```julia
obj = objective_value(model)
```

### Multiple Solutions

Get the objective value for a specific solution:

```julia
obj_i = objective_value(model, result = i)
```

### Multi-Objective Scalarization and Per-Objective Values

When a model defines a vector objective (`@objective(model, Min, [f1, f2])`),
ToQUBO scalarizes the components into the target QUBO using per-objective
weights ([`ToQUBO.Attributes.ObjectiveWeights`](@ref) /
[`ToQUBO.Attributes.ObjectiveWeight`](@ref)) and per-objective optimization
senses ([`ToQUBO.Attributes.ObjectiveSenses`](@ref) /
[`ToQUBO.Attributes.ObjectiveSense`](@ref)). After solving, query each
component's unweighted value on any sampled result via
[`ToQUBO.source_objective_values`](@ref),
[`ToQUBO.Attributes.ObjectiveFunctionValues`](@ref), or
[`ToQUBO.Attributes.ObjectiveFunctionValue`](@ref), while
[`ToQUBO.source_objective_value`](@ref) (with no component index) reports the
scalarized penalty-free source objective:

```julia
set_attribute(model, Attributes.ObjectiveWeights(), [2.0, 0.5])
set_attribute(model, Attributes.ObjectiveSenses(), [MOI.MIN_SENSE, MOI.MAX_SENSE])
optimize!(model)

component_values = ToQUBO.source_objective_values(model; result = 1)
first_component  = ToQUBO.source_objective_value(model, 1; result = 1)
scalarized_value = ToQUBO.source_objective_value(model; result = 1)
```

## Compilation Information

ToQUBO.jl provides attributes to inspect the compilation process:

```julia
using MathOptInterface as MOI
using ToQUBO: Attributes
```

### Compilation Time

Get the time spent converting your model to QUBO form:

```julia
comp_time = MOI.get(model, Attributes.CompilationTime())
```

### Compilation Status

Check the status of the compilation:

```julia
comp_status = MOI.get(model, Attributes.CompilationStatus())
```

### Source and Target Models

Access the intermediate models created during compilation:

```julia
# Original model (with MOI bridges applied)
source = MOI.get(model, Attributes.SourceModel())

# QUBO formulation
target = MOI.get(model, Attributes.TargetModel())
```

### Formulation Introspection

Advanced users can inspect the pseudo-boolean functions generated by the
compiler:

```julia
# Parsed source objective, before penalties are added
f = MOI.get(model, Attributes.CompiledObjectiveFunction())

# Final compiled Hamiltonian, after penalties and quadratization
H = MOI.get(model, Attributes.CompiledHamiltonian())

# Target QUBO variables and expansion for a source variable
y = MOI.get(model, Attributes.VariableTargetVariables(), variable_ref)
xi = MOI.get(model, Attributes.VariableEncodingFunction(), variable_ref)

# Penalty function for a source constraint, before multiplying by rho
g = MOI.get(model, Attributes.ConstraintEncodingFunction(), constraint_ref)

# Slack-variable information generated for an inequality constraint, if any
z = MOI.get(model, Attributes.SlackVariableTargetVariables(), constraint_ref)
zeta = MOI.get(model, Attributes.SlackVariableEncodingFunction(), constraint_ref)
```

### Reformulation Metadata

ToQUBO records JSON-compatible reformulation metadata for downstream tools that
need to interpret full QUBO states. The metadata uses string-keyed dictionaries,
arrays, primitive values, and finite numeric values. It is available directly
from the optimizer. `QUBOTools.backend` does not attach the full metadata payload
by default, so public QUBO extraction can avoid materializing large
JSON-compatible term dictionaries. Opt in with `full_metadata = true` when the
returned `QUBOTools` model needs embedded metadata under
`metadata["toqubo"]["reformulation"]`.

```julia
using ToQUBO: QUBOTools

metadata = ToQUBO.reformulation_metadata(JuMP.unsafe_backend(model))

qubo_model = QUBOTools.backend(model; full_metadata = true)
metadata = ToQUBO.reformulation_metadata(qubo_model)

original = ToQUBO.original_variables(metadata)
auxiliary = ToQUBO.auxiliary_variables(metadata)

qubo_state = [0, 1, 0, 1]
source_state = ToQUBO.project_original_state(metadata, qubo_state)
```

The metadata guarantees the original source variable order, target QUBO
variable order, source-to-target `expansion_variables` and `expansion_terms`,
constraint/slack ownership for generated target variables, penalty terms
recorded by the compiler, and an `applied_penalties` section with the applied
constraint, variable-encoding, and slack-variable penalty coefficients.
`applied_penalties` is a convenience view of values also stored on the
corresponding metadata records. Slack-variable penalty entries are keyed by the
source constraint that generated the slack variable. This is enough to project a
full QUBO state back to original variables. Exact auxiliary consistency checks
and repair remain encoding-specific and are not guaranteed by this metadata
contract.

`reformulation_metadata` emits **`schema_version = 2`** (starting in `v0.9.0`).
All type strings (`function_type`, `set_type`, and `julia_type`) are formatted
with canonical defining-module names rather than Julia's session-dependent
`string(T)`:

- Concrete types use defining module paths with no spaces between parameters
  (including `Core.` / `Base.` qualifiers for primitives, e.g.,
  `MathOptInterface.ScalarAffineFunction{Core.Float64}`).
- `Base.Enum` value parameters are tagged with their canonical enum type and
  integer value (e.g., `MathOptInterface.ActivationCondition(1)`).
- Constraint arrays (`source.constraints`, `slack_variables`,
  `constraint_encodings`, `applied_penalties.constraints`, and
  `applied_penalties.slack_variables`) sort tied constraint IDs using
  the same canonical traversal key used internally by the compiler.
- Treat canonical type strings as opaque machine identifiers (not executable
  Julia expressions). They are independent of `Main` imports for built-in type
  and value-parameter structures (types, unions, binders, varargs, enums,
  numbers, characters, symbols, tuples); custom non-built-in value parameters
  fall back to type-tagged `repr`, and same-named `TypeVar` binders are not
  distinguished by identity.

**Migration from `schema_version = 1` (`v0.8.x`) to `schema_version = 2` (`v0.9.0`):**

| Field / Example | `schema_version = 1` (`v0.8.x`, `Main`-dependent) | `schema_version = 2` (`v0.9.0+`, canonical) |
| :--- | :--- | :--- |
| `function_type` | `"MathOptInterface.ScalarAffineFunction{Float64}"` or `"ScalarAffineFunction{Float64}"` | `"MathOptInterface.ScalarAffineFunction{Core.Float64}"` |
| `set_type` | `"MathOptInterface.LessThan{Float64}"` or `"LessThan{Float64}"` | `"MathOptInterface.LessThan{Core.Float64}"` |
| `set_type` (`Indicator`) | `"MathOptInterface.Indicator{MathOptInterface.ACTIVATE_ON_ONE, MathOptInterface.LessThan{Float64}}"` | `"MathOptInterface.Indicator{MathOptInterface.ActivationCondition(1),MathOptInterface.LessThan{Core.Float64}}"` |
| `julia_type` (encoding) | `"ToQUBO.Encoding.Binary{Float64}"` or `"Binary{Float64}"` | `"ToQUBO.Encoding.Binary{Core.Float64}"` |
| `julia_type` (penalty) | `"ToQUBO.Attributes.UnbalancedPenalty{Float64}"` | `"ToQUBO.Attributes.UnbalancedPenalty{Core.Float64}"` |

- Consumers matching type strings should branch on `metadata["schema_version"]`
  and must not compare raw type strings across v1 and v2 artifacts.
- Tied constraint IDs can appear in a different order than in `v0.8.x` clean or
  import-modified sessions.
- Existing serialized `schema_version == 1` metadata dictionaries remain
  readable by `ToQUBO.reformulation_metadata`, `ToQUBO.original_variables`,
  `ToQUBO.auxiliary_variables`, and `ToQUBO.project_original_state` without
  altering their stored version or strings.
- Downstream exporters that pin `src/reformulation.jl` hashes must re-qualify
  against `v0.9.0` (comparing native and streamed metadata) before adopting
  schema v2.

Likewise, `reformulation_metadata` returns standard Julia `Dict{String,Any}`
maps, so serializing object keys in a deterministic (e.g. sorted) order is
necessary but not sufficient for byte-identical JSON across Julia versions; the
serializer's float formatting must also match. See
[Environment-Independence Guarantee and Limitations](@ref) for full compiler
determinism boundaries.

Full reformulation metadata is intentionally generated on request. Dense models
can create one metadata record per source-to-target expansion term and per
constraint-encoding term, so the JSON-compatible payload may allocate gigabytes
on large TSP-style formulations. Use the default `QUBOTools.backend(model)` path
when you only need the compiled QUBO, and use
`QUBOTools.backend(model; full_metadata = true)` or
`ToQUBO.reformulation_metadata(JuMP.unsafe_backend(model))` when you need
projection and interpretation metadata.

```@docs
ToQUBO.reformulation_metadata
ToQUBO.original_variables
ToQUBO.auxiliary_variables
ToQUBO.project_original_state
ToQUBO.qubo
ToQUBO.ConstraintViolation
ToQUBO.FeasibilityResult
ToQUBO.FeasibilityReport
ToQUBO.violations
ToQUBO.is_feasible
ToQUBO.feasibility_report
ToQUBO.source_objective_value
ToQUBO.source_objective_values
ToQUBO.Attributes.CompilationTime
ToQUBO.Attributes.CompilationStatus
ToQUBO.Attributes.SourceModel
ToQUBO.Attributes.TargetModel
ToQUBO.Attributes.CompiledObjectiveFunction
ToQUBO.Attributes.CompiledObjectiveFunctions
ToQUBO.Attributes.CompiledHamiltonian
ToQUBO.Attributes.VariableTargetVariables
ToQUBO.Attributes.VariableEncodingFunction
ToQUBO.Attributes.VariableEncodingPenaltyFunction
ToQUBO.Attributes.ConstraintEncodingFunction
ToQUBO.Attributes.AppliedPenalty
ToQUBO.Attributes.SlackVariableTargetVariables
ToQUBO.Attributes.SlackVariableEncodingFunction
ToQUBO.Attributes.SlackVariableEncodingPenaltyFunction
```

## Penalty Information

Constraints are converted to penalty terms in QUBO. You can retrieve the penalty coefficients used:

### Constraint Penalties

```julia
# Get the penalty used for a specific constraint
rho = MOI.get(model, Attributes.ConstraintEncodingPenalty(), constraint_ref)

# Equivalent reporting-oriented alias
rho = MOI.get(model, Attributes.AppliedPenalty(), constraint_ref)
```

### Variable Encoding Penalties

For encoded variables:

```julia
# Get the penalty used for variable encoding
theta = MOI.get(model, Attributes.VariableEncodingPenalty(), variable_ref)
```

## Example: Complete Results Retrieval

```@example results-retrieval
using JuMP
using ToQUBO
using QUBODrivers  # Provides ExactSampler and other solvers

# Create and solve a model
model = Model(() -> ToQUBO.Optimizer(ExactSampler.Optimizer))

@variable(model, x[1:3], Bin)
@constraint(model, c1, x[1] + x[2] <= 1)
@objective(model, Max, x[1] + 2*x[2] + 3*x[3])

optimize!(model)

# Check status
println("Termination: ", termination_status(model))
println("Primal: ", primal_status(model))

# Get best solution
if primal_status(model) == FEASIBLE_POINT
    println("Best solution: ", value.(x))
    println("Best objective: ", objective_value(model))
end

# Iterate over all solutions
println("\nAll solutions:")
for i in 1:result_count(model)
    println("  Solution $i: x = $(value.(x, result = i)), obj = $(objective_value(model, result = i))")
end
```

## Working with QUBOTools

ToQUBO.jl integrates with [QUBOTools.jl](https://github.com/JuliaQUBO/QUBOTools.jl) for advanced QUBO manipulation. You can extract the compiled QUBO from a JuMP model after `optimize!`:

```julia
using JuMP
using ToQUBO
using ToQUBO: QUBOTools

model = Model(ToQUBO.Optimizer)
@variable(model, x[1:2], Bin)
@constraint(model, x[1] + x[2] <= 1)
@objective(model, Min, x[1] - 2x[2])

optimize!(model)

qubo_model = QUBOTools.backend(model)
n, linear, quadratic, scale, offset = ToQUBO.qubo(model, :dense)
```

This allows you to:
- Export the QUBO to various file formats
- Analyze the QUBO structure
- Use additional QUBOTools functionality

## Next Steps

- Learn about [Compiler Settings](@ref) to customize the reformulation
- Explore [Examples in QUBO.jl](@ref) for end-to-end application guides
