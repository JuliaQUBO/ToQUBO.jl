# Deterministic traversal of the compiler's constraint- and variable-keyed maps.
#
# `model.g`, `model.h`, `model.s` and the penalty-factor maps are `Dict`s keyed by
# `MOI.ConstraintIndex` or `MOI.VariableIndex`. Their iteration order follows
# hashes that can differ between Julia versions and precompile caches
# (`MOI.ConstraintIndex` has no custom `hash`). Every result that depends on the
# visiting order (floating-point accumulation into the Hamiltonian, the first
# reported certification failure, recorded penalty-policy lists, the first
# matching candidate of a search) therefore traverses these maps in the order
# below: constraints by index value, then function type, then set type;
# variables by index value.
#
# Types are named canonically (defining module path, type name, parameters), not
# with `string(T)` or `repr`: their display depends on which names are imported
# into `Main`, so it can change between sessions of the same installation.
# Names record defining module paths and tag value parameters with their type,
# so for the built-in parameter structures below (types, unions, binders,
# varargs, enums, numbers, characters, symbols, tuples) they do not depend on
# `Main`'s imports. Other parameter values use a type-tagged `repr` fallback and
# are only as stable as their `show` method. Type variables are identified by
# name and bounds, not by binder identity (distinct same-named variables can
# share a name); concrete MOI constraint types do not contain type variables.
function _canonical_type_name(T::DataType)
    name = join((string.(fullname(parentmodule(T)))..., string(nameof(T))), ".")
    isempty(T.parameters) && return name
    return name * "{" * join(map(_canonical_type_name, T.parameters), ",") * "}"
end

function _canonical_type_name(T::Union)
    return "Union{" * join(sort!(map(_canonical_type_name, Base.uniontypes(T))), ",") * "}"
end

_canonical_type_name(::Type{Union{}}) = "Union{}"

# Binders stay explicit so correlated and independent type variables differ.
_canonical_type_name(T::UnionAll) =
    "UnionAll(" * _canonical_type_name(T.var) * "," * _canonical_type_name(T.body) * ")"

_canonical_type_name(x::TypeVar) =
    "TypeVar(" * string(x.name) * "," * _canonical_type_name(x.lb) * "," * _canonical_type_name(x.ub) * ")"

function _canonical_type_name(x::Core.TypeofVararg)
    isdefined(x, :T) || return "Vararg"
    isdefined(x, :N) || return "Vararg(" * _canonical_type_name(x.T) * ")"
    return "Vararg(" * _canonical_type_name(x.T) * "," * _canonical_type_name(x.N) * ")"
end

# Value parameters (as in `MOI.Indicator{MOI.ACTIVATE_ON_ONE}`): tagged with their
# canonical type; enums by integer value, other values by their literal text.
_canonical_type_name(x::Base.Enum) = _canonical_type_name(typeof(x)) * "(" * string(Integer(x)) * ")"
_canonical_type_name(x::Symbol) = "Core.Symbol(" * repr(string(x)) * ")"
_canonical_type_name(x::Tuple) = "Core.Tuple(" * join(map(_canonical_type_name, x), ",") * ")"
_canonical_type_name(x::Union{Integer,AbstractFloat,AbstractChar}) =
    _canonical_type_name(typeof(x)) * "(" * repr(x) * ")"
# Any other value: tagged by type, text from `repr` (see the contract above).
_canonical_type_name(x) = _canonical_type_name(typeof(x)) * "(" * repr(x) * ")"

_traversal_key(ci::MOI.ConstraintIndex{F,S}) where {F,S} =
    (ci.value, _canonical_type_name(F), _canonical_type_name(S))
_traversal_key(vi::VI) = (vi.value, "", "")

function _ordered_pairs(d::AbstractDict)
    entries = collect(d)
    length(entries) <= 1 && return entries
    order = sortperm(map(entry -> _traversal_key(first(entry)), entries))
    return entries[order]
end

# Deterministic key of a pseudo-Boolean term: its variable indices.
_term_order_key(ω::PBO.Term) = Int[v.value for v in ω.ω]

# Deterministic fractional approximate-GCD reduction matching PBO.mingap's
# tolerance and empty/single-element conventions.
function _stable_fractional_mingap(p::PBO.PBF{VI,T}) where {T<:AbstractFloat}
    tol = T(1e-6)
    if all(isfinite, values(p))
        coefficients = sort!(collect(values(p)))
        isempty(coefficients) && return one(T)
        length(coefficients) == 1 && return first(coefficients)
        return foldl((x, y) -> PBO.relaxedgcd(x, y; tol), coefficients)
    end

    return PBO.mingap(p; tol)
end

const _ExactSumFloat = Union{Float16,Float32,Float64}

function _exact_sum_dyadic(x::T) where {T<:_ExactSumFloat}
    iszero(x) && return Int64(0), 0
    fraction, exponent = frexp(x)
    mantissa = Int64(ldexp(fraction, precision(T)))
    zeros = trailing_zeros(mantissa)
    return mantissa >> zeros, exponent - precision(T) + zeros
end

function _add_exact_dyadic(exact::Tuple{BigInt,Int}, term::_ExactSumFloat)
    iszero(term) && return exact
    n, exponent = exact
    mantissa, term_exponent = _exact_sum_dyadic(term)
    if term_exponent == exponent
        return n + mantissa, exponent
    elseif term_exponent > exponent
        return n + (BigInt(mantissa) << (term_exponent - exponent)), exponent
    else
        return (n << (exponent - term_exponent)) + mantissa, term_exponent
    end
end

function _finish_exact_dyadic(::Type{T}, exact::Tuple{BigInt,Int}) where {T<:_ExactSumFloat}
    n, exponent = exact
    iszero(n) && return zero(T)
    shift = max(0, ndigits(abs(n); base = 2) - precision(T))
    significand = round(BigInt, n // (BigInt(1) << shift))
    return ldexp(T(significand), exponent + shift)
end

@inline function _accumulate_nonneg_dyadic(
    value::T,
    exact,
    mag::T,
) where {T<:_ExactSumFloat}
    total = value + mag

    if exact === missing || !isfinite(mag)
        exact = missing
    elseif exact isa Tuple{BigInt,Int}
        exact = _add_exact_dyadic(exact, mag)
    elseif !(
        isfinite(total) &&
        (value >= mag ? (total - value == mag) : (total - mag == value))
    )
        m, e = _exact_sum_dyadic(value)
        exact = _add_exact_dyadic((BigInt(m), e), mag)
    end

    return total, exact
end

function _combine_bound_dyadic(
    ::Type{T},
    c0::T,
    mag_val::T,
    mag_exact,
    sign::Int,
) where {T<:_ExactSumFloat}
    if isnan(c0) || mag_exact === missing
        return sign > 0 ? c0 + mag_val : c0 - mag_val
    elseif !isfinite(c0)
        return c0
    elseif mag_exact isa Tuple{BigInt,Int}
        exact = sign > 0 ? mag_exact : (-mag_exact[1], mag_exact[2])
        exact = _add_exact_dyadic(exact, c0)
        return _finish_exact_dyadic(T, exact)
    end

    delta = iszero(mag_val) ? zero(T) : (sign > 0 ? mag_val : -mag_val)
    total = c0 + delta
    if isfinite(total) &&
       (abs(c0) >= abs(delta) ? (total - c0 == delta) : (total - delta == c0))
        return total
    end

    m, e = _exact_sum_dyadic(c0)
    exact = _add_exact_dyadic((BigInt(m), e), delta)
    return _finish_exact_dyadic(T, exact)
end

function _exact_pbf_bounds(f::PBO.PBF{VI,T}) where {T<:_ExactSumFloat}
    c0 = zero(T)
    neg_val = zero(T)
    neg_exact = nothing
    pos_val = zero(T)
    pos_exact = nothing

    for (ω, c) in f
        if isnan(c)
            return T(NaN), T(NaN)
        elseif isempty(ω)
            c0 = c
        elseif c < zero(T)
            neg_val, neg_exact = _accumulate_nonneg_dyadic(neg_val, neg_exact, -c)
        elseif c > zero(T)
            pos_val, pos_exact = _accumulate_nonneg_dyadic(pos_val, pos_exact, c)
        end
    end

    l = _combine_bound_dyadic(T, c0, neg_val, neg_exact, -1)
    u = _combine_bound_dyadic(T, c0, pos_val, pos_exact, 1)
    return l, u
end

function _exact_pbf_bounds(f::PBO.PBF{VI,T}) where {T<:AbstractFloat}
    c0 = zero(T)
    l_terms = zero(T)
    u_terms = zero(T)

    for (ω, c) in _ordered_heuristic_terms(f)
        if isnan(c)
            return T(NaN), T(NaN)
        elseif isempty(ω)
            c0 = c
        elseif c < zero(T)
            l_terms += c
        elseif c > zero(T)
            u_terms += c
        end
    end

    return c0 + l_terms, c0 + u_terms
end

_exact_pbf_bounds(f::PBO.PBF) = PBO.bounds(f)

function _constraint_bounds(model::Virtual.Model, g::PBO.PBF)
    if Attributes.stable_compilation(model)
        return _exact_pbf_bounds(g)
    end
    return PBO.bounds(g)
end

function _is_exact_nonnegative(g::PBO.PBF{VI,T})::Bool where {T<:_ExactSumFloat}
    l, _ = _exact_pbf_bounds(g)
    return l >= zero(T)
end

function _is_exact_nonnegative(g::PBO.PBF{VI,T})::Bool where {T}
    g_q = _pbf_to_rational(g)
    isnothing(g_q) && return false
    l_q, _ = _pbf_bounds_rational(g_q)
    return l_q >= 0
end

function _is_exact_nonpositive(g::PBO.PBF{VI,T})::Bool where {T<:_ExactSumFloat}
    _, u = _exact_pbf_bounds(g)
    return u <= zero(T)
end

function _is_exact_nonpositive(g::PBO.PBF{VI,T})::Bool where {T}
    g_q = _pbf_to_rational(g)
    isnothing(g_q) && return false
    _, u_q = _pbf_bounds_rational(g_q)
    return u_q <= 0
end

function _exact_slack_upper_bound(
    g::PBO.PBF{VI,T},
    s::Union{LT{T},GT{T}},
) where {T<:_ExactSumFloat}
    l_exact, u_exact = _exact_pbf_bounds(g)
    return s isa LT{T} ? abs(l_exact) : abs(u_exact)
end

function _exact_slack_upper_bound(
    g::PBO.PBF{VI,T},
    s::Union{LT{T},GT{T}},
) where {T}
    g_q = _pbf_to_rational(g)
    if isnothing(g_q)
        l, u = PBO.bounds(g)
        return s isa LT{T} ? abs(l) : abs(u)
    end
    l_q, u_q = _pbf_bounds_rational(g_q)
    return s isa LT{T} ? _round_up(T, max(zero(l_q), -l_q)) : _round_up(T, max(zero(u_q), u_q))
end

function _stable_maxgap(f::PBO.PBF{VI,T}) where {T<:_ExactSumFloat}
    value = zero(T)
    exact = nothing

    for (ω, c) in f
        isempty(ω) && continue
        value, exact = _accumulate_nonneg_dyadic(value, exact, abs(c))
    end

    return exact isa Tuple{BigInt,Int} ? _finish_exact_dyadic(T, exact) : value
end

function _stable_maxgap(f::PBO.PBF{VI,T}) where {T<:AbstractFloat}
    total = zero(T)
    for (ω, c) in _ordered_heuristic_terms(f)
        isempty(ω) && continue
        total += abs(c)
    end
    return total
end
