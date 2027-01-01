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
    @test res.iter == 50
    @test res.f_calls > 0
    @test all(lb .≤ res.optimized_parameters .≤ ub)

end


@testset "iteration count ($name)" for (name, optimizer) in [
    ("NLopt", NLopt.LN_NELDERMEAD()),
    ("Optim", NelderMead())
]

    # `result.iter` must be the last iteration seen by the `info_hook`, no
    # matter how the optimization ends. The guess is iteration 0.
    info_hook(_, iter) = (iter,)
    optimize_tls(; kwargs...) = optimize(
        tls_problem(; optimizer, info_hook, kwargs...);
        method = ParameterizedQuantumControl
    )

    # ... by reaching `iter_stop`
    res = optimize_tls(; iter_stop = 5)
    @test res.message == "Reached maximum number of iterations"
    @test res.iter == 5
    @test res.records == [(i,) for i = 0:5]
    @test contains(repr(MIME("text/plain"), res), "Number of iterations: 5\n")

    # ... by reaching `iter_stop` in a continued optimization
    res = optimize_tls(; iter_stop = 8, continue_from = res)
    @test res.message == "Reached maximum number of iterations"
    @test res.iter == 8
    @test res.records[7:end] == [(i,) for i = 5:8]

    # ... with `check_convergence`
    res = optimize_tls(; iter_stop = 500, check_convergence)
    @test res.message == "J_T < 10⁻³"
    @test (res.iter,) == res.records[end]

    # ... with an exception
    function failing_hook(_, iter)
        (iter == 3) && error("failure in iteration 3")
        return (iter,)
    end
    res = optimize_tls(; iter_stop = 500, info_hook = failing_hook)
    @test contains(res.message, "Exception")
    @test res.iter == 3

end
