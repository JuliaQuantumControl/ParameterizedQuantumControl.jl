using Test
using IOCapture: IOCapture
using ComponentArrays: ComponentArrays, ComponentVector, Axis
using QuantumControl: ControlProblem, Trajectory, hamiltonian, optimize
using QuantumControl.Controls: ParameterizedFunction
using QuantumControl.Functionals: J_T_sm
using QuantumPropagators: ExpProp
using ParameterizedQuantumControl
using Optimization
using OptimizationNLopt
using OptimizationOptimJL: OptimizationOptimJL, NelderMead
import NLopt


struct GaussianControl <: ParameterizedFunction
    parameters::ComponentVector{Float64,Vector{Float64},Tuple{Axis{(A = 1, t₀ = 2, σ = 3)}}}
    GaussianControl(; kwargs...) = new(ComponentVector(; kwargs...))
end

function (control::GaussianControl)(t)
    (; A, t₀, σ) = control.parameters
    return A * exp(-(t - t₀)^2 / (2 * σ^2))
end


# State-to-state transfer in a two-level system with a control that depends on
# three parameters
function tls_problem(; kwargs...)
    ϵ = GaussianControl(A = 0.6, t₀ = 2.0, σ = 1.0)
    H = hamiltonian(ComplexF64[-0.5 0; 0 0.5], (ComplexF64[0 1; 1 0], ϵ))
    tlist = collect(range(0, 5, length = 101))
    trajectories = [Trajectory(ComplexF64[1, 0], H; target_state = ComplexF64[0, 1])]
    return ControlProblem(
        trajectories,
        tlist;
        prop_method = ExpProp,
        J_T = J_T_sm,
        backend = Optimization,
        kwargs...
    )
end


function check_convergence(res)
    if res.J_T < 1e-3
        res.converged = true
        res.message = "J_T < 10⁻³"
    end
end


@testset "$name" for (name, optimizer) in
                     [("NLopt", NLopt.LN_NELDERMEAD()), ("Optim", NelderMead())]

    problem = tls_problem(; optimizer, check_convergence, iter_stop = 500)
    captured = IOCapture.capture(; rethrow = Union{}) do
        optimize(problem; method = ParameterizedQuantumControl)
    end
    @test !captured.error
    res = captured.value
    @test res.message == "J_T < 10⁻³"
    @test res.converged
    @test 0 < res.iter < 500
    @test res.J_T < 1e-3
    @test res.guess_parameters == [0.6, 2.0, 1.0]
    @test res.optimized_parameters ≠ res.guess_parameters
    @test contains(captured.output, "iter.")

end


@testset "box constraints" begin

    lb = ComponentVector(A = 0.1, t₀ = 1.5, σ = 0.5)
    ub = ComponentVector(A = 0.7, t₀ = 3.0, σ = 1.1)
    optimizer = NLopt.LN_NELDERMEAD()
    problem = tls_problem(; optimizer, lb, ub, iter_stop = 50)
    captured = IOCapture.capture(; rethrow = Union{}) do
        optimize(problem; method = ParameterizedQuantumControl)
    end
    @test !captured.error
    res = captured.value
    @test res.message == "Reached maximum number of iterations"
    @test res.f_calls > 0
    @test all(lb .≤ res.optimized_parameters .≤ ub)

end
