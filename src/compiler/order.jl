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

function _stable_maxgap(f::PBO.PBF{VI,T}) where {T<:_ExactSumFloat}
    value = zero(T)
    exact = nothing

    for (ω, c) in f
        isempty(ω) && continue
        mag = abs(c)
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

        value = total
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
