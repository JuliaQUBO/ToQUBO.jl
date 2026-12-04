# Normalize an integral constraint residual by its exact positive coefficient GCD,
# preserving its zeros and sign independently of term iteration order. Use
# arbitrary-precision integers for the GCD so large integral floating-point
# coefficients cannot overflow a machine integer. Fractional residuals use
# PBO's approximate discretization, sorting finite floating-point coefficients
# first when `stable` is true.
function _discretize!(g::PBO.PBF{VI,T}; stable::Bool = false) where {T}
    if !_is_integer_valued(g)
        if stable && T <: AbstractFloat && all(isfinite, values(g))
            ε = _stable_fractional_mingap(g)
            map!(c -> round(c / ε; digits = 0), g)
            return g
        end

        return PBO.discretize!(g)
    end

    divisor = BigInt(0)

    for coefficient in values(g)
        divisor = gcd(divisor, BigInt(coefficient))
    end

    if !iszero(divisor)
        scale = T(divisor)
        map!(coefficient -> coefficient / scale, g)
    end

    return g
end

function _discretize!(model::Virtual.Model, g::PBO.PBF{VI,T}) where {T}
    return _discretize!(g; stable = Attributes.stable_compilation(model))
end

function constraints!(model::Virtual.Model, arch::AbstractArchitecture)
    for (F, S) in MOI.get(model, MOI.ListOfConstraintTypesPresent())
        constraints!(model, F, S, arch)
    end

    return nothing
end

function constraints!(
    model::Virtual.Model,
    ::Type{F},
    ::Type{S},
    arch::AbstractArchitecture,
) where {F,S}
    for ci in MOI.get(model, MOI.ListOfConstraintIndices{F,S}())
        f = MOI.get(model, MOI.ConstraintFunction(), ci)
        s = MOI.get(model, MOI.ConstraintSet(), ci)

        g = constraint(model, ci, f, s, arch)

        if !isnothing(g)
            if PBO.degree(g) > 2
                MOI.set(model, Attributes.Quadratize(), true)
            end

            model.g[ci] = g
        end
    end

    return nothing
end

function _is_quadratic_penalty(model::Virtual.Model, ci::CI)::Bool
    return Attributes.constraint_encoding_method(model, ci) isa Attributes.QuadraticPenalty
end

function _is_unbalanced_penalty(model::Virtual.Model, ci::CI)::Bool
    return Attributes.constraint_encoding_method(model, ci) isa Attributes.UnbalancedPenalty
end

function _is_augmented_lagrangian(model::Virtual.Model, ci::CI)::Bool
    return Attributes.constraint_encoding_method(model, ci) isa
           Attributes.AugmentedLagrangianPenalty
end

function _is_nonnegative(g::PBO.PBF{VI,T})::Bool where {T}
    l, _ = PBO.bounds(g)

    return l >= zero(T)
end

function _is_nonnegative(model::Virtual.Model{T}, g::PBO.PBF{VI,T})::Bool where {T}
    l, _ = _constraint_bounds(model, g)

    return l >= zero(T)
end

function _is_nonpositive(g::PBO.PBF{VI,T})::Bool where {T}
    _, u = PBO.bounds(g)

    return u <= zero(T)
end

function _is_nonpositive(model::Virtual.Model{T}, g::PBO.PBF{VI,T})::Bool where {T}
    _, u = _constraint_bounds(model, g)

    return u <= zero(T)
end

# Coefficients carried by a constraint encoding method are converted to the
# model's coefficient type before entering the pseudo-Boolean function: a
# method parameterized on a wider type (for example `BigFloat` coefficients on
# a `Float64` model) would otherwise build a malformed PBF. The conversion can
# overflow or underflow, so the converted value is validated here.
function _method_coefficient(
    model::Virtual.Model{T},
    ci::CI,
    value,
    name::AbstractString;
    positive::Bool = false,
) where {T}
    c = convert(T, value)

    if !isfinite(c) || (positive && !(c > zero(T)))
        compilation_error!(
            model,
            "The $(name) coefficient of constraint '$(ci)' is not representable as a " *
            "finite $(positive ? "positive " : "")$(T) value; got $(value)";
            status = "Non-representable penalty coefficient",
        )
    end

    return c
end

function _equality_penalty(
    model::Virtual.Model,
    ci::CI,
    g::PBO.PBF;
    nonnegative::Bool = _is_nonnegative(model, g),
)
    method = Attributes.constraint_encoding_method(model, ci)

    if method isa Attributes.UnbalancedPenalty
        compilation_error("UnbalancedPenalty only supports inequality constraints")
    elseif method isa Attributes.AugmentedLagrangianPenalty
        # λ·ℓ + ρ·ℓ² — the multiplier term is signed, matching the signed
        # equality residual the subgradient update measures.
        λ = _method_coefficient(model, ci, method.multiplier, "multiplier")
        ρ = _method_coefficient(model, ci, method.rho, "rho"; positive = true)

        return λ * g + ρ * g^2
    elseif method isa Attributes.QuadraticPenalty && !nonnegative
        return g^2
    else
        return g
    end
end

function _augmented_lagrangian_penalty(model::Virtual.Model, ci::CI, g::PBO.PBF, ::LT)
    method =
        Attributes.constraint_encoding_method(model, ci)::Attributes.AugmentedLagrangianPenalty
    λ = _method_coefficient(model, ci, method.multiplier, "multiplier")
    ρ = _method_coefficient(model, ci, method.rho, "rho"; positive = true)

    return λ * g + ρ * g^2
end

function _augmented_lagrangian_penalty(model::Virtual.Model, ci::CI, g::PBO.PBF, ::GT)
    method =
        Attributes.constraint_encoding_method(model, ci)::Attributes.AugmentedLagrangianPenalty
    λ = _method_coefficient(model, ci, method.multiplier, "multiplier")
    ρ = _method_coefficient(model, ci, method.rho, "rho"; positive = true)

    return -λ * g + ρ * g^2
end

function _unbalanced_penalty(model::Virtual.Model, ci::CI, g::PBO.PBF, ::LT)
    method = Attributes.constraint_encoding_method(model, ci)::Attributes.UnbalancedPenalty
    λ₁ = _method_coefficient(model, ci, method.linear, "linear"; positive = true)
    λ₂ = _method_coefficient(model, ci, method.quadratic, "quadratic"; positive = true)

    return λ₁ * g + λ₂ * g^2
end

function _unbalanced_penalty(model::Virtual.Model, ci::CI, g::PBO.PBF, ::GT)
    method = Attributes.constraint_encoding_method(model, ci)::Attributes.UnbalancedPenalty
    λ₁ = _method_coefficient(model, ci, method.linear, "linear"; positive = true)
    λ₂ = _method_coefficient(model, ci, method.quadratic, "quadratic"; positive = true)

    return -λ₁ * g + λ₂ * g^2
end

function _combine_penalties(lhs, rhs)
    if isnothing(lhs)
        return rhs
    elseif isnothing(rhs)
        return lhs
    else
        return lhs + rhs
    end
end

function _inequality_residual(
    model::Virtual.Model{T},
    f::Union{SAF{T},SQF{T},SNF},
    s::Union{LT{T},GT{T}},
    arch::AbstractArchitecture;
    quadratic = true,
) where {T}
    recover_affine = f isa SAF{T} && arch isa GenericArchitecture
    g, lost = recover_affine ? _parse_affine_inequality(model, f, s) :
              (_parse(model, f, s, arch), false)
    discretize = Attributes.discretize(model)
    discretize && _discretize!(model, g)
    bounds = PBO.bounds(g)

    if recover_affine
        return _prepare_affine_inequality(model, f, s, g, bounds, discretize, lost; quadratic)
    end
    return (; g, bounds, recovered = nothing)
end

function _prepare_affine_inequality(
    model::Virtual.Model{T}, f, s, g, bounds, discretize, lost; quadratic = true,
) where {T}
    redundant = _affine_bound_is_redundant(bounds, s)
    infeasible = _affine_bound_is_infeasible(bounds, s)
    if !(redundant || infeasible || lost || _affine_bound_near_zero(g, bounds))
        return (; g, bounds, recovered = nothing)
    end
    ignore = Attributes.ignore_feasible_constraints(model)
    if redundant && ignore && _prove_binary_affine_redundancy(model, f, s)
        return (; g, bounds, recovered = nothing)
    end

    raw_q = _parse_set_exact_rational(model, f, s)
    if isnothing(raw_q)
        # In particular, an infinite set endpoint has no rational image.
        return (; g, bounds, recovered = nothing)
    end
    l_q, u_q = _pbf_bounds_rational(raw_q)
    lower_q, upper_q = s isa LT{T} ? (l_q, u_q) : (-u_q, -l_q)
    if upper_q > 0
        if !quadratic
            # These methods depend on the original residual magnitude.
            (redundant || infeasible != (lower_q > 0)) && return nothing
            return (; g, bounds, recovered = nothing)
        end
        if !redundant && infeasible == (lower_q > 0) &&
           !_affine_square_needs_check(T, raw_q, l_q, u_q, discretize) &&
           _matches_exact_affine_bounds(g, bounds, raw_q, discretize)
            return (; g, bounds, recovered = nothing)
        end
        q = _recover_affine_inequality(raw_q, s, lower_q, upper_q)
    elseif ignore
        if redundant
            return (; g, bounds, recovered = nothing)
        end
        # The exact source proves this row redundant. The rounded
        # residual is not needed for omission or for a penalty.
        return _materialize_affine_inequality(T, PBO.PBF{VI,Rational{BigInt}}())
    elseif redundant && !(quadratic && _affine_square_needs_check(T, raw_q, l_q, u_q, discretize)) &&
           _matches_exact_affine_bounds(g, bounds, raw_q, discretize)
        return (; g, bounds, recovered = nothing)
    else
        # Retain a genuinely redundant row if requested. Keep its exact
        # residual so the selected method cannot receive a false bound.
        q = raw_q
    end
    if discretize && !isempty(q)
        q = q / _pbf_all_coeff_gcd(q)
    end
    return _materialize_affine_inequality(T, q)
end

function _matches_exact_affine_bounds(g, (l, u), raw_q, discretize)
    g_q = _pbf_to_rational(g)
    isnothing(g_q) && return false

    # A positive factor is part of discretization. A retained original
    # residual must keep its magnitude when discretization is disabled.
    matches = discretize ? _is_positive_rational_multiple(g_q, raw_q) : g_q == raw_q
    matches || return false
    l_q, u_q = _pbf_bounds_rational(g_q)
    return _exact_rational(l) == l_q && _exact_rational(u) == u_q
end

function _affine_square_needs_check(::Type{T}, q, l, u, discretize) where {T}
    T <: AbstractFloat || return false
    step = _pbf_all_coeff_gcd(q)
    iszero(step) && return false

    # Discretization divides out the common step. Otherwise any odd
    # factor in the integer significands is still present when squaring.
    unit = discretize ? step :
           (BigInt(1) << trailing_zeros(numerator(step))) // denominator(step)
    span = abs(l) + abs(u)
    span >= unit * (BigInt(1) << (precision(T) ÷ 2)) && return true
    discretize && return false

    # A retained row also includes the slack expansion. For a nonnegative
    # slack bounded by the required span, the absolute sum of the augmented
    # coefficients is at most three spans. Round this estimate up by a
    # power of two to catch overflow of cross terms as well as squares.
    return !isfinite(T(4span)^2) || iszero(T(unit)^2)
end

function _affine_bound_is_redundant((l, u), s)
    return s isa LT ? u <= zero(u) : l >= zero(l)
end

function _affine_bound_is_infeasible((l, u), s)
    return s isa LT ? l > zero(l) : u < zero(u)
end

function _prove_binary_affine_redundancy(model::Virtual.Model{T}, f::SAF{T}, s) where {T}
    T <: _FastIEEE || return false
    less_than = s isa LT{T}
    rhs = less_than ? s.upper : s.lower
    exact, endpoint = _ieee_int128_split(f.constant)
    exact || return false
    exact, rhs_int = _ieee_int128_split(rhs)
    exact || return false

    # Bound the original affine expression before subtracting the RHS.
    # Each binary term contributes its own endpoint. This is conservative
    # even when a source variable appears in more than one term.
    for term in f.terms
        _is_binary_source_variable(model, term.variable) || return false
        exact, coefficient = _ieee_int128_split(term.coefficient)
        exact || return false
        part = less_than ? max(zero(Int128), coefficient) : min(zero(Int128), coefficient)
        endpoint, overflow = Base.Checked.add_with_overflow(endpoint, part)
        overflow && return false
    end
    return less_than ? endpoint <= rhs_int : endpoint >= rhs_int
end

function _affine_bound_near_zero(g::PBO.PBF{VI,T}, (l, u)) where {T}
    T <: AbstractFloat || return false

    # Either endpoint can select an incorrect shortcut after cancellation.
    # Use a small endpoint relative to the opposing constant to trigger the
    # exact source check even if the rounded sign looks nonredundant.
    offset = g[nothing]
    isfinite(offset) || return false
    radius = 2 * length(g) * eps(offset)
    return (offset < 0 && abs(u) <= radius) || (offset > 0 && abs(l) <= radius)
end

function _recover_affine_inequality(raw_q, s, lower_q, upper_q)
    # The nonconstant terms are integer multiples of their common step.
    # Round the oriented constant up on that lattice before computing
    # the covering threshold. This preserves the Boolean inequality.
    step = foldl(gcd, (c for (term, c) in raw_q if !isempty(term));
        init = zero(Rational{BigInt}))
    if !iszero(step)
        signed_step = s isa LT ? step : -step
        offset = raw_q[nothing]
        snapped = signed_step * ceil(BigInt, offset / signed_step)
        if snapped != offset
            raw_q = copy(raw_q)
            raw_q[nothing] = snapped
            shift = s isa LT ? snapped - offset : offset - snapped
            lower_q += shift
            upper_q += shift
        end
    else
        step = _pbf_all_coeff_gcd(raw_q)
    end
    complement_upper = step - lower_q
    if upper_q <= complement_upper
        return _cap_affine_inequality(raw_q, s, upper_q)
    end

    # On the exact lattice, the complement of g <= 0 is g >= step.
    # If its threshold is smaller, cap that inequality and then undo
    # the complement so the returned residual has the original sense.
    signed_step = s isa LT ? step : -step
    complement_upper <= 0 && return PBO.PBF{VI,Rational{BigInt}}(signed_step)
    complement = -raw_q
    complement[nothing] += signed_step
    q = -_cap_affine_inequality(complement, s, complement_upper)
    q[nothing] += signed_step
    return q
end

function _cap_affine_inequality(raw_q, s, upper_q)
    # Orient the residual as g <= 0, and write g = U - sum(w_i * z_i)
    # with w_i >= 0 and each z_i a Boolean term or its complement.
    # sum(w_i * z_i) >= U is equivalent after replacing every w_i > U
    # by U. A selected capped term alone reaches the threshold.
    direction = s isa LT ? 1 : -1
    capped = PBO.PBF{VI,Rational{BigInt}}()
    constant = upper_q
    for (term, coefficient) in raw_q
        isempty(term) && continue
        weight = direction * coefficient
        clipped = clamp(weight, -upper_q, upper_q)
        clipped > 0 && (constant -= clipped)
        capped[term] = direction * clipped
    end
    capped[nothing] = direction * constant
    return capped
end

function _materialize_affine_inequality(::Type{T}, q) where {T}
    g = sizehint!(PBO.PBF{VI,T}(), length(q))
    l_q, u_q = _pbf_bounds_rational(q)
    try
        l, u = T(l_q), T(u_q)
        (_exact_rational(l) == l_q && _exact_rational(u) == u_q) || return nothing
        for (term, coefficient) in q
            converted = T(coefficient)
            _exact_rational(converted) == coefficient || return nothing
            g[term] = converted
        end
        return (; g, bounds = (l, u), recovered = q)
    catch err
        (err isa InexactError || err isa OverflowError) || rethrow()
        return nothing
    end
end

function _affine_inequality_precision_error!(model::Virtual.Model{T}, ci, reason) where {T}
    compilation_error!(
        model,
        "Constraint '$(ci)' cannot be encoded in $(T) arithmetic. $(reason)";
        status = "Unrepresentable affine inequality",
    )
end

function _checked_affine_inequality(model, ci, f, s, arch, context)
    quadratic = _is_quadratic_penalty(model, ci)
    residual = _inequality_residual(model, f, s, arch; quadratic)
    if isnothing(residual)
        if context isa _DirectConstraintContext && Attributes.error_infeasible_constraints(model)
            raw_q = _parse_set_exact_rational(model, f, s)
            if !isnothing(raw_q) && _affine_bound_is_infeasible(_pbf_bounds_rational(raw_q), s)
                op, rhs = s isa LT ? ("<=", s.upper) : (">=", s.lower)
                _infeasible_constraint_error!(model, _constraint_message("Infeasible", f, op, rhs))
            end
        end
        reason = quadratic ?
                 "The recovered residual or its bounds cannot be represented exactly." :
                 "The selected penalty method cannot preserve the exact residual and classification."
        _affine_inequality_precision_error!(model, ci, reason)
    end
    return residual
end

function _covers_affine_slack(slack_q, residual_q, s)
    iszero(slack_q[nothing]) || return false
    l, u = _pbf_bounds_rational(residual_q)
    needed = s isa LT ? -l : u
    step = _pbf_all_coeff_gcd(residual_q)
    weights = Rational{BigInt}[]
    for (term, weight) in slack_q
        isempty(term) && continue
        (length(term) == 1 && weight >= 0) || return false
        push!(weights, weight)
    end

    sort!(weights)
    _covers_slack_grid(weights, step, needed) && return true
    # A finer grid can also cover the residual lattice. Keep the first
    # proof because additional weights need not belong to that lattice.
    finer_step = foldl(gcd, weights; init = step)
    return finer_step != step && _covers_slack_grid(weights, finer_step, needed)
end

function _covers_slack_grid(weights, step, needed)
    # The next Boolean weight extends the covered lattice interval only
    # if it leaves no hole between the old interval and its shifted copy.
    covered = zero(step)
    for weight in weights
        isinteger(weight / step) || continue
        weight <= covered + step || break
        covered += weight
        covered >= needed && return true
    end
    return false
end

function _square_affine_inequality(model, ci, g, recovered, slack, s)
    p = g^2
    if !Attributes.ignore_feasible_constraints(model) && any(!isfinite, values(p))
        _affine_inequality_precision_error!(model, ci, "The retained squared penalty is not finite.")
    end
    if !isnothing(recovered)
        slack_q = _pbf_to_rational(Virtual.expansion(slack))
        slack_penalty = Virtual.penaltyfn(slack)
        if isnothing(slack_q) || (!isnothing(slack_penalty) && !isempty(slack_penalty)) ||
           !_covers_affine_slack(slack_q, recovered, s)
            _affine_inequality_precision_error!(
                model, ci, "The selected slack encoding does not certify coverage of the recovered residual.",
            )
        end
        augmented = s isa LT ? recovered + slack_q : recovered - slack_q
        if !_pbf_matches_exact_rational(p, augmented^2)
            _affine_inequality_precision_error!(
                model, ci, "The recovered squared penalty was rounded.",
            )
        end
    end
    return p
end

abstract type _ConstraintFeasibilityContext end

struct _DirectConstraintContext <: _ConstraintFeasibilityContext end
struct _IndicatorConstraintContext <: _ConstraintFeasibilityContext end

const _DIRECT_CONSTRAINT = _DirectConstraintContext()
const _INDICATOR_CONSTRAINT = _IndicatorConstraintContext()

function _constraint_message(kind::AbstractString, f, op::AbstractString, rhs)
    return """
    $(kind) constraint detected:
    $(f) $(op) $(rhs)
    """
end

function _constraint_warning(model::Virtual.Model, message::AbstractString)
    if Attributes.warnings(model)
        @warn message
    end

    return nothing
end

function _infeasible_constraint_error!(model::Virtual.Model, message::AbstractString)
    MOI.set(model, Attributes.CompilationStatus(), MOI.INFEASIBLE)
    MOI.set(model, MOI.RawStatusString(), message)

    compilation_error(message)

    return nothing
end

function _handle_feasible_constraint(model::Virtual.Model, message::AbstractString)::Bool
    _constraint_warning(model, message)

    return Attributes.ignore_feasible_constraints(model)
end

function _handle_infeasible_constraint(
    model::Virtual.Model,
    context::_ConstraintFeasibilityContext,
    message::AbstractString,
)
    _constraint_warning(model, message)

    if context isa _DirectConstraintContext && Attributes.error_infeasible_constraints(model)
        _infeasible_constraint_error!(model, message)
    end

    return nothing
end

@doc raw"""
    constraint(
        ::Virtual.Model{T},
        ::VI,
        ::Union{
            MOI.ZeroOne,
            MOI.Integer,
            MOI.Interval{T},
            MOI.LessThan{T},
            MOI.GreaterThan{T}
        },
        ::AbstractArchitecture
    ) where {T}

This method skips bound constraints over variables.
"""
function constraint(
    ::Virtual.Model{T},
    ::CI,
    ::VI,
    ::Union{
        MOI.ZeroOne,
        MOI.Integer,
        MOI.Interval{T},
        MOI.Semicontinuous{T},
        MOI.Semiinteger{T},
        LT{T},
        GT{T},
    },
    ::AbstractArchitecture,
) where {T}
    return nothing
end

@doc raw"""
    constraint(
        model::Virtual.Model{T}, 
        f::SAF{T}, 
        s::EQ{T}, 
        ::AbstractArchitecture
    ) where {T}

Turns constraints of the form

```math

\begin{array}{rl}
\text{s.t} & \mathbf{a}'\mathbf{x} - b = 0
\end{array}

```

into 

```math

\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = \left(\mathbf{a}'\mathbf{x} - b\right)^{2}

```

If the residual is nonnegative over the encoded domain, the compiler uses the
residual directly instead of squaring it.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::EQ{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::EQ{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    # Scalar Affine Equality Constraint: g(x) = a'x - b = 0
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    # Bounds & Slack Variable 
    l, u = _constraint_bounds(model, g)
    source_verified_zero = false

    if l == zero(T) && u == zero(T) # Always feasible
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        source_verified_zero = true
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, "=", s.value),
        )
            return nothing
        end
    elseif u < zero(T) || l > zero(T) # Infeasible
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, "=", s.value),
        )
    end

    nonnegative = l >= zero(T)
    if _is_quadratic_penalty(model, ci) && nonnegative
        _verify_constraint_sign_definiteness!(
            model, ci, f, s, g, arch, context;
            source_verified = source_verified_zero,
        )
    end

    return _equality_penalty(model, ci, g; nonnegative)
end

@doc raw"""
    constraint(
        model::Virtual.Model{T}, 
        f::SAF{T}, 
        s::LT{T}, 
        ::AbstractArchitecture
    ) where {T}

Turns constraints of the form

```math
\begin{array}{rl}
\text{s.t} & \mathbf{a}'\mathbf{x} - b \le 0
\end{array}
```

into 

```math
\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = (\mathbf{a}'\mathbf{x} - b + z)^{2}

```

when the residual is not already nonnegative. If it is nonnegative over the
encoded domain, the compiler uses the residual directly instead of adding a
slack variable.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::LT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::Union{LT{T},GT{T}},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    residual = _checked_affine_inequality(model, ci, f, s, arch, context)
    return _affine_inequality_penalty(model, ci, f, s, context, residual)
end

function _affine_inequality_penalty(
    model::Virtual.Model{T}, ci, f, s, context, residual,
) where {T}
    g = residual.g
    l, u = residual.bounds
    less_than = s isa LT{T}
    op, rhs = less_than ? ("<=", s.upper) : (">=", s.lower)
    if _affine_bound_is_redundant(residual.bounds, s)
        if _handle_feasible_constraint(model, _constraint_message("Always-feasible", f, op, rhs))
            return nothing
        end
    elseif _affine_bound_is_infeasible(residual.bounds, s)
        _handle_infeasible_constraint(
            model, context, _constraint_message("Infeasible", f, op, rhs),
        )
    end

    if _is_unbalanced_penalty(model, ci)
        return _unbalanced_penalty(model, ci, g, s)
    end

    if _is_augmented_lagrangian(model, ci)
        return _augmented_lagrangian_penalty(model, ci, g, s)
    end

    if less_than ? l >= zero(T) : u <= zero(T)
        return less_than ? g : -g
    end

    S = (zero(T), less_than ? abs(l) : abs(u))
    z = try
        if Attributes.discretize(model)
            variable_ℤ!(model, ci, S)
        else
            variable_ℝ!(model, ci, S)
        end
    catch err
        if isnothing(residual.recovered) || !(err isa Union{InexactError,OverflowError,DomainError})
            rethrow()
        end
        _affine_inequality_precision_error!(
            model, ci, "The selected slack encoding cannot represent $(S). $(sprint(showerror, err))",
        )
    end

    for (term, coefficient) in Virtual.expansion(z)
        g[term] = less_than ? g[term] + coefficient : g[term] - coefficient
    end

    return _square_affine_inequality(model, ci, g, residual.recovered, z, s)
end

@doc raw"""

"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    lt, gt = LT{T}(s.upper), GT{T}(s.lower)
    upper = _checked_affine_inequality(model, ci, f, lt, arch, context)
    lower = _checked_affine_inequality(model, ci, f, gt, arch, context)
    p_upper = _affine_inequality_penalty(model, ci, f, lt, context, upper)
    p_lower = _affine_inequality_penalty(model, ci, f, gt, context, lower)
    p = _combine_penalties(p_upper, p_lower)
    if !isnothing(p_upper) && !isnothing(p_lower) &&
       (!isnothing(upper.recovered) || !isnothing(lower.recovered))
        upper_q, lower_q = _pbf_to_rational(p_upper), _pbf_to_rational(p_lower)
        if isnothing(upper_q) || isnothing(lower_q) ||
           !_pbf_matches_exact_rational(p, upper_q + lower_q)
            _affine_inequality_precision_error!(
                model, ci, "The combined interval penalty was rounded.",
            )
        end
    end
    return p
end

@doc raw"""
    constraint(
        model::Virtual.Model{T}, 
        f::SAF{T}, 
        s::GT{T}, 
        ::AbstractArchitecture
    ) where {T}

Turns constraints of the form

```math
\begin{array}{rl}
\text{s.t} & \mathbf{a}'\mathbf{x} - b \ge 0
\end{array}
```

into 

```math
\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = (\mathbf{a}'\mathbf{x} - b - z)^{2}

```

when the residual is not already nonpositive. If it is nonpositive over the
encoded domain, the compiler uses the negated residual directly instead of
adding a slack variable.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SAF{T},
    s::GT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end


function _is_binary_source_variable(model::Virtual.Model, xi::VI)::Bool
    haskey(model.source, xi) || return false
    v = model.source[xi]
    return Virtual.encoding(v) isa Encoding.Mirror && length(Virtual.target(v)) == 1
end

function _is_binary_target_variable(model::Virtual.Model, yi::VI)::Bool
    haskey(model.target, yi) || return false
    v = model.target[yi]
    return Virtual.encoding(v) isa Encoding.Mirror && length(Virtual.target(v)) == 1
end

_collect_snf_variables!(::Vector{VI}, ::Any) = nothing

function _collect_snf_variables!(vars::Vector{VI}, vi::VI)
    push!(vars, vi)
    return nothing
end

function _collect_snf_variables!(vars::Vector{VI}, f::SAF)
    for t in f.terms
        push!(vars, t.variable)
    end
    return nothing
end

function _collect_snf_variables!(vars::Vector{VI}, f::SQF)
    for t in f.affine_terms
        push!(vars, t.variable)
    end
    for t in f.quadratic_terms
        push!(vars, t.variable_1)
        push!(vars, t.variable_2)
    end
    return nothing
end

function _collect_snf_variables!(vars::Vector{VI}, f::SNF)
    for arg in f.args
        _collect_snf_variables!(vars, arg)
    end
    return nothing
end

function _has_only_binary_variables(
    model::Virtual.Model{T},
    f::SQF{T},
    g::PBO.PBF{VI,T},
)::Bool where {T}
    for q in f.quadratic_terms
        (_is_binary_source_variable(model, q.variable_1) &&
         _is_binary_source_variable(model, q.variable_2)) || return false
    end

    for a in f.affine_terms
        _is_binary_source_variable(model, a.variable) || return false
    end

    for (ω, _) in g
        for y in ω
            _is_binary_target_variable(model, y) || return false
        end
    end

    return true
end

function _has_only_binary_variables(
    model::Virtual.Model{T},
    f::SNF,
    g::PBO.PBF{VI,T},
)::Bool where {T}
    vars = VI[]
    _collect_snf_variables!(vars, f)

    for x in vars
        _is_binary_source_variable(model, x) || return false
    end

    for (ω, _) in g
        for y in ω
            _is_binary_target_variable(model, y) || return false
        end
    end

    return true
end

function _boolean_logic_gadget_penalty(
    model::Virtual.Model{T},
    f::Union{SQF{T},SNF},
    g::PBO.PBF{VI,T},
)::Union{Tuple{PBO.PBF{VI,T},Bool},Nothing} where {T}
    _has_only_binary_variables(model, f, g) || return nothing

    n_terms = length(g)
    (n_terms == 2 || n_terms == 3 || n_terms == 4) || return nothing

    const_coeff = zero(T)
    has_const = false
    linear = Pair{VI,T}[]
    quadratic = Pair{Tuple{VI,VI},T}[]

    for (ω, c) in g
        d = length(ω)
        if d == 0
            has_const = true
            const_coeff = c
        elseif d == 1
            push!(linear, only(ω) => c)
        elseif d == 2
            u, v = ω
            push!(quadratic, (u, v) => c)
        else
            return nothing
        end
    end

    one_t = one(T)
    two_t = T(2)
    three_t = T(3)
    four_t = T(4)

    # 1. NOT pattern: ±(a + b - 1) = 0 -> 1 - a - b + 2ab
    if n_terms == 3 && has_const && length(linear) == 2 && isempty(quadratic)
        (a, ca), (b, cb) = linear
        if a != b && (const_coeff == one_t || const_coeff == -one_t) &&
           ca == -const_coeff && cb == -const_coeff
            return (
                PBO.PBF{VI,T}(
                    one_t,
                    a => -one_t,
                    b => -one_t,
                    [a, b] => two_t,
                ),
                false,
            )
        end
        return nothing
    end

    # Remaining patterns (AND, OR, XOR) have no constant term and exactly one quadratic term
    (!has_const && length(quadratic) == 1) || return nothing
    (a, b), q_ab = only(quadratic)
    a != b || return nothing

    # 2. AND pattern: ±(c - a*b) = 0 -> 3c + ab - 2ac - 2bc
    if n_terms == 2 && length(linear) == 1
        c, cc = only(linear)
        if c != a && c != b && (cc == one_t || cc == -one_t) && q_ab == -cc
            return (
                PBO.PBF{VI,T}(
                    c => three_t,
                    [a, b] => one_t,
                    [a, c] => -two_t,
                    [b, c] => -two_t,
                ),
                false,
            )
        end
        return nothing
    end

    # 3. OR and XOR patterns have 3 linear terms over {a, b, c}
    if n_terms == 4 && length(linear) == 3
        ca = zero(T)
        cb = zero(T)
        c_out = nothing
        cc = zero(T)

        for (v, cv) in linear
            if v == a
                ca = cv
            elseif v == b
                cb = cv
            else
                c_out === nothing || return nothing
                c_out = v
                cc = cv
            end
        end

        c_out === nothing && return nothing
        c = c_out::VI
        (ca == one_t || ca == -one_t) || return nothing
        (cb == ca && cc == -ca) || return nothing

        if q_ab == -ca
            # OR pattern: ±(a + b - a*b - c) = 0 -> a + b + c + ab - 2ac - 2bc
            return (
                PBO.PBF{VI,T}(
                    a => one_t,
                    b => one_t,
                    c => one_t,
                    [a, b] => one_t,
                    [a, c] => -two_t,
                    [b, c] => -two_t,
                ),
                false,
            )
        elseif q_ab == -two_t * ca
            # XOR pattern: ±(a + b - 2*a*b - c) = 0 -> a + b + c - 2ab - 2ac - 2bc + 4abc
            return (
                PBO.PBF{VI,T}(
                    a => one_t,
                    b => one_t,
                    c => one_t,
                    [a, b] => -two_t,
                    [a, c] => -two_t,
                    [b, c] => -two_t,
                    [a, b, c] => four_t,
                ),
                true,
            )
        end
    end

    return nothing
end

@doc raw"""
    constraint(
        model::Virtual.Model{T},
        f::SQF{T},
        s::EQ{T},
        arch::AbstractArchitecture,
    ) where {T}

Turns constraints of the form

```math
\begin{array}{rl}
\text{s.t} & \mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b = 0
\end{array}
```

into

```math
\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = (\mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b)^{2}

```

If the residual is nonnegative over the encoded domain, the compiler uses the
residual directly instead of squaring it. When every involved variable is
binary (`Encoding.Mirror`) and the constraint uses `QuadraticPenalty`, standard
Boolean logic residuals (`NOT`, `AND`, `OR`, and `XOR`) emit minimal penalty
gadgets directly.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::EQ{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::EQ{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    # Scalar Quadratic Equality Constraint: g(x) = x' Q x + a' x - b = 0
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    # Bounds & Slack Variable 
    l, u = _constraint_bounds(model, g)
    source_verified_zero = false

    if l == zero(T) && u == zero(T) # Always feasible
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        source_verified_zero = true
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, "=", s.value),
        )
            return nothing
        end
    elseif l > zero(T) || u < zero(T) # Infeasible
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, "=", s.value),
        )
    end

    nonnegative = l >= zero(T)
    if _is_quadratic_penalty(model, ci)
        if nonnegative
            _verify_constraint_sign_definiteness!(
                model, ci, f, s, g, arch, context;
                source_verified = source_verified_zero,
            )
        else
            gadget = _boolean_logic_gadget_penalty(model, f, g)

            if !isnothing(gadget)
                gadget_pbf, needs_quadratization = gadget

                if needs_quadratization
                    MOI.set(model, Attributes.Quadratize(), true)
                end

                return gadget_pbf
            end

            # Tell the compiler that quadratization is necessary
            MOI.set(model, Attributes.Quadratize(), true)
        end
    end

    return _equality_penalty(model, ci, g; nonnegative)
end


_constraint_set_rhs(s::EQ) = s.value
_constraint_set_rhs(s::LT) = s.upper
_constraint_set_rhs(s::GT) = s.lower

_constraint_function_label(::SAF) = "affine"
_constraint_function_label(::SQF) = "quadratic"
_constraint_function_label(::SNF) = "nonlinear"

_constraint_set_label(::EQ) = "equality"
_constraint_set_label(::Union{LT,GT}) = "inequality"

_classification_kind_label(::Val{:redundancy}) = "redundancy"
_classification_kind_label(::Val{:infeasibility}) = "infeasibility"
_classification_kind_label(::Val{:sign_definiteness}) = "sign definiteness"

function _check_classification_bounds(::Val{:redundancy}, s::EQ, l_q, u_q)
    return (l_q == 0 && u_q == 0),
           "bounds [$(l_q), $(u_q)] != [0, 0]",
           "the rounded residual or bound may hide a source violation"
end

function _check_classification_bounds(::Val{:redundancy}, s::LT, l_q, u_q)
    return (u_q <= 0),
           "upper bound $(u_q) > 0",
           "the rounded bound may hide a source violation"
end

function _check_classification_bounds(::Val{:redundancy}, s::GT, l_q, u_q)
    return (l_q >= 0),
           "lower bound $(l_q) < 0",
           "the rounded bound may hide a source violation"
end

function _check_classification_bounds(::Val{:infeasibility}, s::EQ, l_q, u_q)
    return (l_q > 0 || u_q < 0),
           "bounds [$(l_q), $(u_q)] contain 0",
           "the rounded bound may falsely indicate infeasibility"
end

function _check_classification_bounds(::Val{:infeasibility}, s::LT, l_q, u_q)
    return (l_q > 0),
           "lower bound $(l_q) <= 0",
           "the rounded bound may falsely indicate infeasibility"
end

function _check_classification_bounds(::Val{:infeasibility}, s::GT, l_q, u_q)
    return (u_q < 0),
           "upper bound $(u_q) >= 0",
           "the rounded bound may falsely indicate infeasibility"
end

function _check_classification_bounds(::Val{:sign_definiteness}, s::GT, l_q, u_q)
    return (u_q <= 0),
           "upper bound $(u_q) > 0",
           "the rounded bound may permit a negative linear penalty"
end

function _check_classification_bounds(::Val{:sign_definiteness}, s::Union{EQ,LT}, l_q, u_q)
    return (l_q >= 0),
           "lower bound $(l_q) < 0",
           "the rounded bound may permit a negative linear penalty"
end

function _verify_constraint_classification!(
    model::Virtual.Model{T},
    ci::CI,
    f::Union{SAF{T},SQF{T},SNF},
    s::Union{EQ{T},LT{T},GT{T}},
    arch::AbstractArchitecture,
    ::_ConstraintFeasibilityContext,
    kind::Union{Val{:redundancy},Val{:infeasibility},Val{:sign_definiteness}};
    g::Union{PBO.PBF{VI,T},Nothing} = nothing,
    source_verified::Bool = false,
) where {T}
    arch isa GenericArchitecture || return nothing
    isfinite(_constraint_set_rhs(s)) || return nothing

    fn_label = _constraint_function_label(f)
    set_label = _constraint_set_label(s)
    kind_label = _classification_kind_label(kind)
    status = "$(uppercasefirst(fn_label)) $(set_label) $(kind_label) could not be verified in exact arithmetic"

    # The rounded residual can hide a violation, fabricate infeasibility, or
    # mask a negative residual value during parsing, discretization, or
    # summation. Prove the classification directly from the exact source.
    if !source_verified
        r_q = _parse_set_exact_rational(model, f, s)
        if isnothing(r_q)
            compilation_error!(
                model,
                "Cannot verify $(kind_label) of $(fn_label) $(set_label) $(ci.value) in exact " *
                "arithmetic because the source expression or encoded variable expansions " *
                "could not be converted to exact rationals";
                status = status,
            )
        end

        l_q, u_q = _pbf_bounds_rational(r_q)
        verified, bound_desc, detail = _check_classification_bounds(kind, s, l_q, u_q)
        if !verified
            compilation_error!(
                model,
                "Cannot verify $(kind_label) of $(fn_label) $(set_label) $(ci.value) in exact " *
                "arithmetic (conservative exact $(bound_desc)); $(detail)";
                status = status,
            )
        end
    end

    # When emitting a linear sign-definite penalty g (or -g), also prove that
    # the emitted residual itself is sign-definite in exact arithmetic so float
    # parse loss cannot emit a negative linear penalty even if the source is nonnegative.
    if kind === Val(:sign_definiteness) && !isnothing(g)
        g_q = _pbf_to_rational(g)
        if isnothing(g_q)
            compilation_error!(
                model,
                "Cannot verify $(kind_label) of emitted $(fn_label) $(set_label) $(ci.value) " *
                "residual in exact arithmetic";
                status = status,
            )
        end

        lg_q, ug_q = _pbf_bounds_rational(g_q)
        verified_g, bound_desc_g, detail_g = _check_classification_bounds(kind, s, lg_q, ug_q)
        if !verified_g
            compilation_error!(
                model,
                "Cannot verify $(kind_label) of emitted $(fn_label) $(set_label) $(ci.value) " *
                "residual in exact arithmetic (conservative exact $(bound_desc_g)); $(detail_g)";
                status = status,
            )
        end
    end

    return nothing
end

function _verify_constraint_redundancy!(model, ci, f, s, arch, context)
    return _verify_constraint_classification!(model, ci, f, s, arch, context, Val(:redundancy))
end

function _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
    return _verify_constraint_classification!(model, ci, f, s, arch, context, Val(:infeasibility))
end

function _verify_constraint_sign_definiteness!(
    model,
    ci,
    f,
    s,
    g,
    arch,
    context;
    source_verified::Bool = false,
)
    return _verify_constraint_classification!(
        model, ci, f, s, arch, context, Val(:sign_definiteness);
        g = g,
        source_verified = source_verified,
    )
end

function _verify_native_quadratic_redundancy!(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::Union{LT{T},GT{T}},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    return _verify_constraint_redundancy!(model, ci, f, s, arch, context)
end

@doc raw"""
    constraint(
        model::Virtual.Model{T},
        f::SQF{T},
        s::LT{T},
        arch::AbstractArchitecture,
    ) where {T}

Turns constraints of the form

```math
\begin{array}{rl}
\text{s.t} & \mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b \leq 0
\end{array}
```

into

```math
\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = (\mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b + z)^{2}

```

when the residual is not already nonnegative. If it is nonnegative over the
encoded domain, the compiler uses the residual directly instead of adding a
slack variable.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::LT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::LT{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    # Scalar Quadratic Inequality Constraint: g(x) = x' Q x + a' x - b ≤ 0
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    # Bounds & Slack Variable 
    l, u = _constraint_bounds(model, g)

    if u <= zero(T) # Always feasible
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, "<=", s.upper),
        )
            return nothing
        end
    elseif l > zero(T) # Infeasible
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, "<=", s.upper),
        )
    end

    if _is_unbalanced_penalty(model, ci)
        MOI.set(model, Attributes.Quadratize(), true)

        return _unbalanced_penalty(model, ci, g, s)
    end

    if l >= zero(T)
        _verify_constraint_sign_definiteness!(model, ci, f, s, g, arch, context)
        return g
    end

    # Slack Variable
    S = (zero(T), abs(l))
    z = if Attributes.discretize(model)
        variable_ℤ!(model, ci, S)
    else
        variable_ℝ!(model, ci, S)
    end

    for (ω, c) in Virtual.expansion(z)
        g[ω] += c
    end

    # Tell the compiler that quadratization is necessary
    MOI.set(model, Attributes.Quadratize(), true)

    return g^2
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    return _combine_penalties(
        constraint(model, ci, f, LT{T}(s.upper), arch, context),
        constraint(model, ci, f, GT{T}(s.lower), arch, context),
    )
end

@doc raw"""
    constraint(
        model::Virtual.Model{T},
        f::SQF{T},
        s::GT{T},
        arch::AbstractArchitecture,
    ) where {T}

Turns constraints of the form

```math
\begin{array}{rl}
\text{s.t} & \mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b \geq 0
\end{array}
```

into

```math
\left\Vert(\mathbf{x})\right\Vert_{\left\lbrace{0}\right\rbrace} = (\mathbf{x}'\mathbf{Q}\mathbf{x} + \mathbf{a}'\mathbf{x} - b - z)^{2}

```

when the residual is not already nonpositive. If it is nonpositive over the
encoded domain, the compiler uses the negated residual directly instead of
adding a slack variable.
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::GT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SQF{T},
    s::GT{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    # Scalar Quadratic Inequality Constraint: g(x) = x' Q x + a' x - b ≥ 0
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    # Bounds & Slack Variable 
    l, u = _constraint_bounds(model, g)

    if l >= zero(T) # Always feasible
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, ">=", s.lower),
        )
            return nothing
        end
    elseif u < zero(T) # Infeasible
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, ">=", s.lower),
        )
    end

    if _is_unbalanced_penalty(model, ci)
        MOI.set(model, Attributes.Quadratize(), true)

        return _unbalanced_penalty(model, ci, g, s)
    end

    if u <= zero(T)
        _verify_constraint_sign_definiteness!(model, ci, f, s, g, arch, context)
        return -g
    end

    # Slack Variable
    S = (zero(T), abs(u))
    z = if Attributes.discretize(model)
        variable_ℤ!(model, ci, S)
    else
        variable_ℝ!(model, ci, S)
    end

    for (ω, c) in Virtual.expansion(z)
        g[ω] -= c
    end

    # Tell the compiler that quadratization is necessary
    MOI.set(model, Attributes.Quadratize(), true)

    return g^2
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::EQ{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::EQ{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    l, u = _constraint_bounds(model, g)
    source_verified_zero = false

    if l == zero(T) && u == zero(T)
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        source_verified_zero = true
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, "=", s.value),
        )
            return nothing
        end
    elseif l > zero(T) || u < zero(T)
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, "=", s.value),
        )
    end

    nonnegative = l >= zero(T)
    if _is_quadratic_penalty(model, ci)
        if nonnegative
            _verify_constraint_sign_definiteness!(
                model, ci, f, s, g, arch, context;
                source_verified = source_verified_zero,
            )
        else
            gadget = _boolean_logic_gadget_penalty(model, f, g)

            if !isnothing(gadget)
                gadget_pbf, needs_quadratization = gadget

                if needs_quadratization || PBO.degree(gadget_pbf) > 2
                    MOI.set(model, Attributes.Quadratize(), true)
                end

                return gadget_pbf
            end
        end
    end

    p = _equality_penalty(model, ci, g; nonnegative)

    if PBO.degree(p) > 2
        MOI.set(model, Attributes.Quadratize(), true)
    end

    return p
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::LT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::LT{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    l, u = _constraint_bounds(model, g)

    if u <= zero(T)
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, "<=", s.upper),
        )
            return nothing
        end
    elseif l > zero(T)
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, "<=", s.upper),
        )
    end

    p = if _is_unbalanced_penalty(model, ci)
        _unbalanced_penalty(model, ci, g, s)
    elseif _is_augmented_lagrangian(model, ci)
        _augmented_lagrangian_penalty(model, ci, g, s)
    elseif l >= zero(T)
        _verify_constraint_sign_definiteness!(model, ci, f, s, g, arch, context)
        g
    else
        S = (zero(T), abs(l))
        z = if Attributes.discretize(model)
            variable_ℤ!(model, ci, S)
        else
            variable_ℝ!(model, ci, S)
        end

        for (ω, c) in Virtual.expansion(z)
            g[ω] += c
        end

        g^2
    end

    if PBO.degree(p) > 2
        MOI.set(model, Attributes.Quadratize(), true)
    end

    return p
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::MOI.Interval{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    return _combine_penalties(
        constraint(model, ci, f, LT{T}(s.upper), arch, context),
        constraint(model, ci, f, GT{T}(s.lower), arch, context),
    )
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::GT{T},
    arch::AbstractArchitecture,
) where {T}
    return constraint(model, ci, f, s, arch, _DIRECT_CONSTRAINT)
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::SNF,
    s::GT{T},
    arch::AbstractArchitecture,
    context::_ConstraintFeasibilityContext,
) where {T}
    g = _parse(model, f, s, arch)

    if Attributes.discretize(model)
        _discretize!(model, g)
    end

    l, u = _constraint_bounds(model, g)

    if l >= zero(T)
        _verify_constraint_redundancy!(model, ci, f, s, arch, context)
        if _handle_feasible_constraint(
            model,
            _constraint_message("Always-feasible", f, ">=", s.lower),
        )
            return nothing
        end
    elseif u < zero(T)
        _verify_constraint_infeasibility!(model, ci, f, s, arch, context)
        _handle_infeasible_constraint(
            model,
            context,
            _constraint_message("Infeasible", f, ">=", s.lower),
        )
    end

    p = if _is_unbalanced_penalty(model, ci)
        _unbalanced_penalty(model, ci, g, s)
    elseif _is_augmented_lagrangian(model, ci)
        _augmented_lagrangian_penalty(model, ci, g, s)
    elseif u <= zero(T)
        _verify_constraint_sign_definiteness!(model, ci, f, s, g, arch, context)
        -g
    else
        S = (zero(T), abs(u))
        z = if Attributes.discretize(model)
            variable_ℤ!(model, ci, S)
        else
            variable_ℝ!(model, ci, S)
        end

        for (ω, c) in Virtual.expansion(z)
            g[ω] -= c
        end

        g^2
    end

    if PBO.degree(p) > 2
        MOI.set(model, Attributes.Quadratize(), true)
    end

    return p
end

@doc raw"""
    constraint(
        model::Virtual.Model{T},
        x::MOI.VectorOfVariables,
        ::MOI.SOS1{T},
        ::AbstractArchitecture,
    ) where {T}
"""
function constraint(
    model::Virtual.Model{T},
    ci::CI,
    x::MOI.VectorOfVariables,
    ::MOI.SOS1{T},
    ::AbstractArchitecture,
) where {T}
    if haskey(model.slack, ci)
        v = model.slack[ci]

        if Virtual.encoding(v) isa Encoding.DomainWall
            return _sos1_domain_wall_penalty(T, Virtual.target(v))
        end
    end

    # Special Ordered Set of Type 1: ∑ x ≤ min x
    g = PBO.PBF{VI,T}()
    h = PBO.PBF{VI,T}()

    for xi in x.variables
        vi = model.source[xi]

        if Virtual.encoding(vi) isa Encoding.Mirror
            for (ω, _) in Virtual.expansion(vi)
                g[ω] = one(T)
            end
        elseif Virtual.encoding(vi) isa Encoding.OneHot ||
               Virtual.encoding(vi) isa Encoding.DomainWall
            ξ = Virtual.expansion(vi)
            a = ξ[nothing]

            # Smallest |c + a|; ties broken by the term's variable indices, not by
            # the expansion's hash order.
            ω, c = argmin(p -> (abs(last(p) + a), _term_order_key(first(p))), collect(ξ))

            if !((c + a) ≈ zero(T))
                @warn "Variable $(xi) is always non-zero"
            end

            g[ω] = one(T)
        else
            ξ = Virtual.expansion(vi)

            # Slack variable
            e = Encoding.Mirror{T}()
            w = Encoding.encode!(model, ci, e)
            χ = w * ξ^2

            for (ω, c) in χ
                h[ω] += c
            end

            g[w] = one(T)

            # Tell the compiler that quadratization is necessary
            MOI.set(model, Attributes.Quadratize(), true)
        end
    end

    # Slack variable
    z = variable_𝔹!(model, ci)

    for (ω, c) in Virtual.expansion(z)
        g[ω] += c
    end

    g[nothing] += -one(T)

    return g^2 + h
end

function _domain_wall_indicator_activation(::Type{T}, ξ::PBO.PBF{VI,T}) where {T}
    if !(ξ[nothing] ≈ zero(T))
        return ξ
    end

    positive = VI[]
    negative = VI[]

    for (ω, c) in ξ
        if isempty(ω)
            continue
        elseif length(ω) != 1
            return ξ
        elseif c ≈ one(T)
            push!(positive, only(ω))
        elseif c ≈ -one(T)
            push!(negative, only(ω))
        else
            return ξ
        end
    end

    if length(positive) == 1 && isempty(negative)
        return PBO.PBF{VI,T}(only(positive))
    elseif length(positive) == 1 && length(negative) == 1
        yi = PBO.PBF{VI,T}(only(positive))
        yj = PBO.PBF{VI,T}(only(negative))

        return yi * (one(T) - yj)
    else
        return ξ
    end
end

function _indicator_activation(model::Virtual.Model{T}, xi::VI) where {T}
    vi = model.source[xi]
    ξ = Virtual.expansion(vi)

    if Virtual.encoding(vi) isa Encoding.DomainWall
        return _domain_wall_indicator_activation(T, ξ)
    else
        return ξ
    end
end

function _indicator_variable(f::MOI.VectorAffineFunction)
    for term in f.terms
        if term.output_index == 1
            return term.scalar_term.variable
        end
    end

    error("Indicator constraint missing activation variable")
end

function _indicator_variable(f::MOI.VectorQuadraticFunction)
    for term in f.affine_terms
        if term.output_index == 1
            return term.scalar_term.variable
        end
    end

    error("Indicator constraint missing activation variable")
end

function _indicator_scalar_constant(::Type{T}, constants::AbstractVector{T}) where {T}
    c = zero(T)

    for i in 2:length(constants)
        c += constants[i]
    end

    return c
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::MOI.VectorAffineFunction{T},
    s::MOI.Indicator{A,S},
    arch::AbstractArchitecture,
) where {T,A,S}
    # Indicator Constraint: y = 0|1 => {g(x)}

    xi = _indicator_variable(f)
    yi = _indicator_activation(model, xi)

    g = MOI.ScalarAffineFunction{T}(
        SAT{T}[term.scalar_term for term in f.terms if term.output_index != 1],
        _indicator_scalar_constant(T, f.constants),
    )

    h = constraint(model, ci, g, s.set, arch, _INDICATOR_CONSTRAINT)

    if isnothing(h)
        return nothing
    end

    # Tell the compiler that quadratization is necessary
    MOI.set(model, Attributes.Quadratize(), true)

    if A === MOI.ACTIVATE_ON_ONE
        return yi * h
    elseif A === MOI.ACTIVATE_ON_ZERO
        return (one(T) - yi) * h
    else
        error("Indicator constraint activation type $(A) not supported")
    end

    return nothing
end

function constraint(
    model::Virtual.Model{T},
    ci::CI,
    f::MOI.VectorQuadraticFunction{T},
    s::MOI.Indicator{A,S},
    arch::AbstractArchitecture,
) where {T,A,S}
    # Indicator Constraint: y = 0|1 => {g(x)}

    xi = _indicator_variable(f)
    yi = _indicator_activation(model, xi)

    g = MOI.ScalarQuadraticFunction{T}(
        SQT{T}[
            term.scalar_term for term in f.quadratic_terms if term.output_index != 1
        ],
        SAT{T}[term.scalar_term for term in f.affine_terms if term.output_index != 1],
        _indicator_scalar_constant(T, f.constants),
    )

    h = constraint(model, ci, g, s.set, arch, _INDICATOR_CONSTRAINT)

    if isnothing(h)
        return nothing
    end

    # Tell the compiler that quadratization is necessary
    MOI.set(model, Attributes.Quadratize(), true)

    if A === MOI.ACTIVATE_ON_ONE
        return yi * h
    elseif A === MOI.ACTIVATE_ON_ZERO
        return (one(T) - yi) * h
    else
        error("Indicator constraint activation type $(A) not supported")
    end

    return nothing
end
