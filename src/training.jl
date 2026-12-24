# Training the networks with Lux.jl, set up as scikit-learn's MLPRegressor is in the Python package (version 1.9.1):
# two hidden layers of 100 ReLU units and a linear output; weights and biases drawn uniformly within
# ±sqrt(6 / (fan_in + fan_out)); Adam as scikit-learn writes it, with step size 1e-3, on batches of 200 hours,
# reshuffled every epoch; an L2 penalty of 1e-4 on the weights; 10% of the hours held out for early stopping on the
# validation R², which ends training after 11 epochs that each fail to beat the best score by 1e-4, and keeps the best
# epoch's networks. Inputs are standardized and targets are not. A network's random numbers come from Xoshiro(seed),
# so training is reproducible within a Julia version but does not reproduce scikit-learn's networks.
# test/parity/compare_optimizer.jl (tag python-final) checked that, from the same weights and batches, the updates
# are scikit-learn's.

const HIDDEN = (100, 100)
const MAX_ITER = 5000
const SEEDS = (0, 1, 2)
const L2_PENALTY = 1e-4
const STEP_SIZE = 1e-3
const BATCH_SIZE = 200
const VALIDATION_FRACTION = 0.1
const TOL = 1e-4
const EPOCHS_NO_CHANGE = 10

"""Uniform draws within `±sqrt(6 / (fan_in + fan_out))`, as scikit-learn initializes the weights and biases of a ReLU
network."""
glorot_uniform(rng, fan_in, fan_out, dims...) = (2 .* rand(rng, Float64, dims...) .- 1) .* sqrt(6 / (fan_in + fan_out))

"""A Lux multilayer perceptron with ReLU hidden layers of sizes `hidden` and a linear output."""
function mlp(n_in::Integer, n_out::Integer; hidden=HIDDEN)
    sizes = [n_in; collect(hidden); n_out]
    layers = map(1:(length(sizes) - 1)) do k
        fan_in, fan_out = sizes[k], sizes[k + 1]
        Lux.Dense(fan_in => fan_out, k < length(sizes) - 1 ? Lux.relu : identity;
                  init_weight=(rng, o, i) -> glorot_uniform(rng, fan_in, fan_out, o, i),
                  init_bias=(rng, o) -> glorot_uniform(rng, fan_in, fan_out, o))
    end
    return Lux.Chain(layers...)
end

"""The penalized squared error whose gradient scikit-learn uses: half the squared error summed over outputs and
averaged over the batch, plus `L2_PENALTY` / 2 times the sum of squared weights divided by the batch size."""
function penalized_loss(model, ps, st, (x, y))
    p, st = model(x, ps, st)
    n = size(x, 2)
    penalty = sum(map(layer -> sum(abs2, layer.weight), values(ps)))
    return (sum(abs2, p .- y) + L2_PENALTY * penalty) / (2n), st, (;)
end

"""R² of `p` against `y` (outputs in rows), averaged over outputs, as scikit-learn's `r2_score`."""
function r2(p::AbstractMatrix, y::AbstractMatrix)
    ss_res = vec(sum(abs2, y .- p; dims=2))
    ss_tot = vec(sum(abs2, y .- mean(y; dims=2); dims=2))
    return mean(1 .- ss_res ./ ss_tot)
end

"""Lux parameters as a `Network` (weights stored inputs × outputs)."""
to_network(ps) = Network([permutedims(Matrix{Float64}(l.weight)) for l in values(ps)],
                         [Vector{Float64}(vec(l.bias)) for l in values(ps)])

"""A `Network` as the parameters of `mlp`'s Lux chain (weights stored outputs × inputs)."""
lux_parameters(net::Network) =
    NamedTuple{Tuple(Symbol("layer_$k") for k in eachindex(net.weights))}(
        Tuple((weight=permutedims(W), bias=copy(b)) for (W, b) in zip(net.weights, net.biases)))

"""
Adam as scikit-learn's AdamOptimizer (version 1.9.1) writes it: each step is
η sqrt(1 - β₂ᵗ) / (1 - β₁ᵗ) m / (sqrt(v) + ϵ), with m and v the running means of the gradient and of its square.
`Optimisers.Adam` adds ϵ to the bias-corrected sqrt(v) instead, which changes the steps slightly.
"""
struct SklearnAdam <: Optimisers.AbstractRule
    eta::Float64
    beta::Tuple{Float64, Float64}
    epsilon::Float64
end
SklearnAdam() = SklearnAdam(STEP_SIZE, (0.9, 0.999), 1e-8)
Optimisers.init(o::SklearnAdam, x::AbstractArray{T}) where {T} = (zero(x), zero(x), T.(o.beta))
function Optimisers.apply!(o::SklearnAdam, state, x::AbstractArray{T}, dx) where {T}
    m, v, βt = state
    β1, β2 = T.(o.beta)
    @. m = β1 * m + (1 - β1) * dx
    @. v = β2 * v + (1 - β2) * abs2(dx)
    step = T(o.eta) * sqrt(1 - βt[2]) / (1 - βt[1])
    return (m, v, βt .* (β1, β2)), @. step * m / (sqrt(v) + T(o.epsilon))
end

"""A Lux training state for `model` from parameters `ps`, with SklearnAdam."""
train_state(model, ps; rng=Xoshiro(0)) =
    Lux.Training.TrainState(model, ps, Lux.initialstates(rng, model), SklearnAdam())

"""One pass over the columns `rows` of `Zt` and `Yt` (one column per hour), in that order, in batches of `batch`;
returns the updated training state."""
function train_epoch(state, Zt::AbstractMatrix, Yt::AbstractMatrix, rows, batch::Integer)
    for b in Iterators.partition(rows, batch)
        _, _, _, state = Lux.Training.single_train_step!(Lux.AutoZygote(), penalized_loss, (Zt[:, b], Yt[:, b]),
                                                         state)
    end
    return state
end

"""
    train_network(Z, Y, seed; hidden=HIDDEN, max_iter=MAX_ITER)

Train one network on standardized inputs `Z` (hours × inputs) and targets `Y` (hours × outputs). From Xoshiro(seed)
it draws the validation hours (10%, rounded up), the starting weights and each epoch's order of the training hours,
then trains with `fit_early_stopping`. Returns the network of the epoch with the best validation R², the number of
epochs run and that R².
"""
function train_network(Z::AbstractMatrix{Float64}, Y::AbstractMatrix{Float64}, seed::Integer; hidden=HIDDEN,
                       max_iter::Integer=MAX_ITER)
    rng = Xoshiro(seed)
    n = size(Z, 1)
    n_val = ceil(Int, VALIDATION_FRACTION * n)
    n_val < 2 && throw(ArgumentError("$n hours leave too few for validation"))
    order = randperm(rng, n)
    val, train = order[1:n_val], order[(n_val + 1):end]
    ps, _ = Lux.setup(rng, mlp(size(Z, 2), size(Y, 2); hidden))
    return fit_early_stopping(Z, Y, to_network(ps), train, val, () -> shuffle(rng, train); max_iter)
end

"""
    fit_early_stopping(Z, Y, start, train, val, next_order; max_iter=MAX_ITER)

Train the network `start` on the rows `train` of `Z` and `Y`, one epoch at a time in batches of 200 (or all of `train`
if fewer), taking the rows in the order `next_order()` gives for each epoch. After each epoch, the R² on the rows
`val` is the validation score; training ends after 11 epochs that each fail to beat the best score by TOL, or after
`max_iter` epochs. Returns the network of the epoch with the best score, the number of epochs run and that score.
"""
function fit_early_stopping(Z::AbstractMatrix{Float64}, Y::AbstractMatrix{Float64}, start::Network, train, val,
                            next_order; max_iter::Integer=MAX_ITER)
    Zt, Yt = permutedims(Z), permutedims(Y)                     # Lux takes one column per hour
    Zv, Yv = Zt[:, val], Yt[:, val]
    model = mlp(size(Z, 2), size(Y, 2); hidden=Tuple(length(b) for b in start.biases[1:(end - 1)]))
    state = train_state(model, lux_parameters(start))
    batch = min(BATCH_SIZE, length(train))
    best_score, best, no_change, epochs = -Inf, start, 0, 0
    for epoch in 1:max_iter
        epochs = epoch
        state = train_epoch(state, Zt, Yt, next_order(), batch)
        score = r2(first(model(Zv, state.parameters, Lux.testmode(state.states))), Yv)
        no_change = score < best_score + TOL ? no_change + 1 : 0
        if score > best_score
            best_score, best = score, to_network(state.parameters)
        end
        no_change > EPOCHS_NO_CHANGE && break
    end
    return best, epochs, best_score
end

"""Mean and standard deviation (population) of each input, with 1 in place of a standard deviation of 0, as
scikit-learn's StandardScaler."""
function standardization(X::AbstractMatrix{Float64})
    m = vec(mean(X; dims=1))
    s = vec(std(X; dims=1, corrected=false))
    s[s .< 10 * eps(Float64)] .= 1.0
    return m, s
end

"""
    fit_ensemble(X, features, targets; seeds=SEEDS, hidden=HIDDEN, max_iter=MAX_ITER, verbose=true)

Train one network per seed on the columns `features` of `X` to predict its columns `targets`, with the inputs
standardized over all of `X`; predictions are the mean over seeds.
"""
function fit_ensemble(X::AbstractDataFrame, features, targets; seeds=SEEDS, hidden=HIDDEN,
                      max_iter::Integer=MAX_ITER, verbose::Bool=true)
    A = Matrix{Float64}(X[!, features])
    Y = Matrix{Float64}(X[!, targets])
    m, s = standardization(A)
    Z = (A .- permutedims(m)) ./ permutedims(s)
    nets = Network[]
    for seed in seeds
        net, epochs, score = train_network(Z, Y, seed; hidden, max_iter)
        epochs == max_iter && @warn "seed $seed: stopped at $max_iter epochs before the validation score settled"
        verbose && println("  seed $seed: $epochs epochs, validation R² $(round(score; digits=4))")
        push!(nets, net)
    end
    return Ensemble(collect(String, features), collect(String, targets), m, s, nets)
end

"""Rows of `a` and `b` (each with a `time` column) at their common times, in `a`'s order, with `b`'s other columns
after `a`'s."""
join_times(a::AbstractDataFrame, b::AbstractDataFrame) = innerjoin(a, b; on="time", order=:left)

"""Rows with no missing or NaN value in the columns `cols`."""
function complete_rows(df::AbstractDataFrame, cols)
    keep = trues(nrow(df))
    for c in names(df, cols)
        keep .&= map(x -> !ismissing(x) && !(x isa AbstractFloat && isnan(x)), df[!, c])
    end
    return df[keep, :]
end

"""
    fit_baseline(load, temp; years=nothing, seeds=(0, 1, 2), zones=ZONES, timezone="America/New_York", holidays="US",
                 verbose=true, max_iter=5000) -> BaselineModel

Train the baseline network on the hours that have both load and temperature.

# Arguments
- `load`: hourly load in MW, a table with `time` (UTC) and one column per zone, from [`read_load`](@ref).
- `temp`: hourly temperature in °C, a table of the same form, from [`read_zonal_temperature`](@ref).
- `years`: the training years, by default all. The last one sets the level of demand of the predictions.
- `seeds`: one network is trained from each random seed, and their predictions are averaged.
- `zones`: the zones to predict.
- `timezone`, `holidays`: where the day of the week and the holidays are taken. `holidays` is `"US"` or `"ON"`.
- `verbose`: print the progress.
- `max_iter`: the most passes over the data. Training usually stops earlier.

# Example
```julia
load = NYLoadModel.read_load("data/nyiso/load.parquet")
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
baseline = NYLoadModel.fit_baseline(load, temperature; years=2017:2019, seeds=0:0)     # a small test
```
"""
function fit_baseline(load::AbstractDataFrame, temp::AbstractDataFrame; years=nothing, seeds=SEEDS, zones=ZONES,
                      timezone::AbstractString=NY_TZ, holidays::AbstractString="US", verbose::Bool=true,
                      max_iter::Integer=MAX_ITER)
    zones = collect(String, zones)
    X = baseline_features(temp; zones, timezone, holidays)
    data = join_times(X, rename(select(load, "time", zones), (z => "load_$z" for z in zones)...))
    years === nothing || (data = data[in(Set(years)).(Dates.year.(data.time)), :])
    data = complete_rows(data, Not("time"))
    nrow(data) > 0 || throw(ArgumentError("no hours with both load and temperature"))
    train_years = sort(unique(Dates.year.(data.time)))
    verbose && println("baseline: $(thousands(nrow(data))) hours, $(first(train_years))-$(last(train_years))")
    e = fit_ensemble(data, baseline_feature_names(zones), ["load_$z" for z in zones]; seeds, max_iter, verbose)
    e = Ensemble(e.features, zones, e.mean, e.scale, e.networks)
    return BaselineModel(zones, e, train_years, timezone, holidays)
end

"""
    fit_sector(stock, upgrade, increase, temp, zone_target; target_months=nothing, seeds=(0, 1, 2), verbose=true,
               max_iter=5000) -> SectorModel

Train the network of the load that heat pumps add in homes or commercial buildings, then scale each zone to NREL's
total for it.

# Arguments
- `stock`: `"resstock"` or `"comstock"`.
- `upgrade`: NREL's upgrade, or several.
- `increase`: the added load in the NYISO region, from [`read_increase`](@ref).
- `temp`: hourly temperature by zone, from [`read_zonal_temperature`](@ref). It must cover 2018.
- `zone_target`: the energy that the upgrade adds in each zone, in MWh, from [`zone_target`](@ref).
- `target_months`: the months of 2018 that `zone_target` covers, or `nothing` for all. For commercial buildings, use
  `(1, 2, 12)`.
- `seeds`, `verbose`, `max_iter`: as for [`fit_baseline`](@ref).

# Example
```julia
increase = NYLoadModel.read_increase(NYLoadModel.download_aggregates("resstock", 1, "data/nrel"))
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
homes = NYLoadModel.fit_sector("resstock", 1, increase, temperature, NYLoadModel.zone_target("resstock"); seeds=0:0)
```
"""
function fit_sector(stock::AbstractString, upgrade, increase::AbstractDataFrame, temp::AbstractDataFrame,
                    zone_target::AbstractDict; target_months=nothing, seeds=SEEDS, verbose::Bool=true,
                    max_iter::Integer=MAX_ITER)
    target = Dict(z => Float64(get(zone_target, z, 0.0)) for z in ZONES)
    total = sum(values(target))
    shares = Dict(z => target[z] / total for z in ZONES)
    t = weighted(select(temp, "time", ZONES), shares)
    X = building_features(temp.time, t)
    data = complete_rows(join_times(X, rename(select(increase, "time", "increase_MW"), "increase_MW" => "y")),
                         Not("time"))
    nrow(data) > 0 ||
        throw(ArgumentError("no hours where the building data and the temperature overlap (2018 is needed)"))
    upgrades = upgrade_list(stock, upgrade)
    verbose && println("$stock upgrade $(upgrade_label(upgrades)): $(thousands(nrow(data))) hours, " *
                       "$(round(sum(data.y) / 1e6; digits=1)) TWh at full adoption")
    e = fit_ensemble(data, building_feature_names(), ["y"]; seeds, max_iter, verbose)
    m = SectorModel(String(stock), upgrades, shares, Dict(z => 1.0 for z in ZONES), e, Dict{String, Any}())
    calibrate_scale!(m, temp, target; target_months)
    hours = target_hours(target_months)
    period = at_times(select(increase, "time", "increase_MW"), hours).increase_MW
    merge!(m.info, Dict{String, Any}(
        "train_hours" => nrow(data), "train_twh" => sum(data.y) / 1e6,
        "train_start" => string(first(data.time)), "train_end" => string(last(data.time)),
        "target_months" => target_months === nothing ? nothing : collect(target_months),
        "target_twh" => total / 1e6, "target_period_twh_aggregates" => sum(period) / 1e6,
        "fitted_2018_twh" => sum(Matrix(predict(m, temp; times=target_hours())[!, ZONES])) / 1e6))
    if verbose
        scales = join(["$z $(round(m.zone_scale[z]; digits=3))" for z in ZONES], ", ")
        println("  scales $scales; 2018 at full adoption $(round(m.info["fitted_2018_twh"]; digits=2)) TWh " *
                "(NREL $(round(m.info["train_twh"]; digits=2)))")
    end
    return m
end

"""Set each zone's scale, in place, to its target (MWh over the target period of 2018) divided by the network's
output for the zone's own temperature, summed over those hours."""
function calibrate_scale!(m::SectorModel, temp::AbstractDataFrame, zone_target::AbstractDict; target_months=nothing)
    out = unscaled(m, temp; times=target_hours(target_months))
    sums = Dict(z => sum(out[!, z]) for z in ZONES)
    bad = [z for z in ZONES if sums[z] <= 0]
    isempty(bad) || throw(ArgumentError("the network adds no load over the target period in zones $bad"))
    for z in ZONES
        m.zone_scale[z] = Float64(get(zone_target, z, 0.0)) / sums[z]
    end
    return m.zone_scale
end
