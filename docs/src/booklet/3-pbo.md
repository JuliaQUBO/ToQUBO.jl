# Pseudo-Boolean Optimization

Internally, problems are represented through a Pseudo-Boolean Optimization (PBO) framework.
The main goal is to represent a given problem using a Pseudo-Boolean Function (PBF) since there is an immediate correspondence between optimization over quadratic PBFs and the QUBO formalism.

## Quadratization

In order to successfully achieve a QUBO formulation, sometimes it is needed to quadratize the resulting PBF, i.e., reduce its degree until reaching the quadratic case. 

A quadratization is a mapping ``\mathcal{Q}: \mathscr{F} \to \mathscr{F}^{2}`` such that

```math
\forall f \in \mathscr{F}, \forall x \in \{0, 1\}^{n}, \min_{y} \mathcal{Q}\left\lbrace{}f\right\rbrace{}(x; y) = f(x)
```

There are many quadratization methods available[^Dattani2019], and `ToQUBO` implements two of them for now.
However, using Julia's multiple dispatch paradigm, it's possible to extend the quadratization method coverage with your own algorithms.

[^Dattani2019]:
    Nikesh S. Dattani, **Quadratization in discrete optimization and quantum mechanics**, *ArXiv*, 2019 [{doi}](https://doi.org/10.48550/arXiv.1901.04405)

### Quadratization Methods

### Stable Quadratization

By default, quadratization can assign different auxiliary indices when the same
pseudo-Boolean terms arrive in a different order. Enable
[`ToQUBO.Attributes.StableQuadratization`](@ref) to process those terms in sorted
order. [`ToQUBO.Attributes.StableCompilation`](@ref) also enables this behavior.
For a fixed expanded polynomial, variable numbering, objective sense and
PseudoBooleanOptimization version, a given built-in method produces the same
Hamiltonian coefficient map regardless of the starting term order.
