# Compare two ways of giving GenX's PJM_East and PJM_Rest their hourly load (docs/design/neighbors.md, "Splitting
# PJM"):
# - A: a network for each region, trained as the other neighbors' are (`fit_region`) on the sum of its transmission
#   zones in EIA-930's subregion files and TGW's historical temperatures, which overlap from 18 September 2018 to the
#   end of 2019;
# - B: the PJM network's total times PJM_East's share of it (`fit_share`), fitted on EIA-930's subregions from
#   18 September 2018 to the end of the last complete half-year, without temperature (B0), with PJM_East's
#   temperature minus PJM_Rest's by season (B1, term "season") or with PJM_East's and PJM_Rest's cooling degrees above
#   18 °C (B2, term "cooling").
#
# Usage:
#   julia --project=. scripts/compare_pjm_split.jl train <fold> <EIA-930 load> <FERC 714 load> <TGW zone dir> <out dir>
#   julia --project=. scripts/compare_pjm_split.jl compare <EIA-930 load> <FERC 714 load> <TGW zone dir> \
#       <PJM network> <out dir>
# <EIA-930 load> is download-eia930's output, <FERC 714 load> download-ferc714's, <TGW zone dir> holds
# T2_zones_<experiment>.parquet, and <PJM network> is the network that B splits (neighbor_networks's PJM.network.json).
#
# `train` trains one fold's networks into <out dir>/networks/<fold>/, three seeds each: `holdout`, trained to June 2019
# and tested on July to December 2019; `m7` to `m12`, trained on every month but month m of 2019 and tested on it
# (blocked cross-validation by month); and `final`, A's two networks on all of September 2018 to December 2019. The
# held-out folds also train a PJM network on FERC Form 714's total without the test months, which B splits there.
# Folds can run in parallel. `compare` writes to <out dir>:
# - heldout.csv: errors, bias and peaks of each approach and region on the test months of `holdout` and `m7`-`m12`;
# - historical.csv: for each TGW historical weather year, A's PJM_East + PJM_Rest against the PJM network's total;
# - annual.csv: each experiment's annual energy (TWh) and peak (GW) by approach and region, and futures.csv, their
#   means over each experiment and the changes from the historical experiment's.
# Weather years are predicted as `region-series` predicts them: 8,760 UTC hours, 2019's calendar, year input 2019.
using CSV, DataFrames, Dates, NYLoadModel, Statistics
const N = NYLoadModel

const HISTORICAL = "historical_1980_2019"
const FOLDS = ["holdout"; ["m$k" for k in 7:12]; "final"]
const SEEDS = 0:2
const TZ = N.TimeZone(N.NY_TZ)

"""Training and test hours of a fold (UTC): the test months of 2019 and whether a time is outside them."""
function fold_test(fold)
    fold == "holdout" && return t -> DateTime(2019, 7) <= t < DateTime(2020)
    fold == "final" && return t -> false
    m = parse(Int, fold[2:end])
    return t -> year(t) == 2019 && month(t) == m
end

zone_temps(dir, experiment) = N.read_zone_temperatures(joinpath(dir, "T2_zones_$experiment.parquet"))

function train(fold, eia_path, ferc_path, tgw_dir, out)
    fold in FOLDS || error("fold is one of $FOLDS")
    test = fold_test(fold)
    dir = mkpath(joinpath(out, "networks", fold))
    zt = zone_temps(tgw_dir, HISTORICAL)
    eia = N.read_load(eia_path)
    eia = eia[(eia.time .< DateTime(2020)) .& .!test.(eia.time), :]
    for region in ("PJM_East", "PJM_Rest")
        m = N.fit_region(eia, zt, region; seeds=SEEDS)
        N.save_model(joinpath(dir, "$region.network.json"), m)
    end
    if fold != "final"
        ferc = N.read_load(ferc_path)
        m = N.fit_region(ferc[.!test.(ferc.time), :], zt, "PJM"; seeds=SEEDS)
        N.save_model(joinpath(dir, "PJM.network.json"), m)
    end
end

"""The first hour of the half-year after the last complete one in `times` (UTC half-years)."""
function complete_until(times)
    t = maximum(times) + Hour(1)
    start = DateTime(year(t), month(t) <= 6 ? 1 : 7)
    return t == start ? t : start
end

"""Errors of `pred` against `obs` at `times` (hours where `obs` is known): the bias, mean absolute percentage error,
RMSE (MW) and R² of the hourly load; the errors (%) of daily peaks (Eastern days), of the 10 days with the highest
observed peaks and of monthly peaks (UTC months), also month by month; and the highest predicted and observed loads
(GW)."""
function errors(times, obs, pred)
    ok = .!isnan.(obs)
    t, o, p = times[ok], obs[ok], pred[ok]
    days = Date.(N.local_time.(t, Ref(TZ)))
    d = combine(groupby(DataFrame(day=days, o=o, p=p), "day"), "o" => maximum => "o", "p" => maximum => "p")
    mo = sort(combine(groupby(DataFrame(m=month.(t), o=o, p=p), "m"), "o" => maximum => "o", "p" => maximum => "p"),
              "m")
    top = first(sort(d, "o"; rev=true), 10)
    pct(a, b) = 100 .* (a .- b) ./ b
    by_month = NamedTuple(Symbol("peak_pct_m$m") => e for (m, e) in zip(mo.m, pct(mo.p, mo.o)))
    return merge((hours=length(o), bias_pct=100 * (mean(p) - mean(o)) / mean(o), mape_pct=mean(abs.(pct(p, o))),
                  rmse_mw=sqrt(mean(abs2, p .- o)), r2=1 - sum(abs2, p .- o) / sum(abs2, o .- mean(o)),
                  daily_peak_mape_pct=mean(abs.(pct(d.p, d.o))), daily_peak_bias_pct=mean(pct(d.p, d.o)),
                  top10_mean_pct=mean(pct(top.p, top.o)), top10_min_pct=minimum(pct(top.p, top.o)),
                  top10_max_pct=maximum(pct(top.p, top.o)), monthly_peak_mape_pct=mean(abs.(pct(mo.p, mo.o))),
                  monthly_peak_bias_pct=mean(pct(mo.p, mo.o)), peak_gw=maximum(p) / 1e3, obs_peak_gw=maximum(o) / 1e3),
                 by_month)
end

"""Each approach's predictions for the test hours of one fold, with the observed load."""
function fold_predictions(fold, eia, ferc_obs, zt, out, share_until)
    test = fold_test(fold)
    dir = joinpath(out, "networks", fold)
    obs = N.east_share(eia)
    obs = obs[test.(obs.time), :]
    times = obs.time
    pred = DataFrame(time=times, obs_East=obs.PJM_East, obs_Rest=obs.PJM_Rest)
    for region in ("PJM_East", "PJM_Rest")
        m = N.load_model(joinpath(dir, "$region.network.json"))
        pred[!, "A_$(region[5:end])"] = N.predict(m, N.region_temperature_of(zt, region); times)[!, region]
    end
    total = N.predict(N.load_model(joinpath(dir, "PJM.network.json")), N.region_temperature_of(zt, "PJM"); times)
    fit_hours = eia[(eia.time .< share_until) .& .!test.(eia.time), :]
    observed_total = DataFrame(time=times, PJM=obs.total)
    for (name, temp, term) in (("B0", nothing, "none"), ("B1", zt, "season"), ("B2", zt, "cooling"))
        s = N.fit_share(fit_hours; zone_temp=temp, term)
        b = N.split_pjm(total, s; zone_temp=temp)
        pred[!, "$(name)_East"], pred[!, "$(name)_Rest"] = b.PJM_East, b.PJM_Rest
        # the share's own error: the observed total split by the share model
        o = N.split_pjm(observed_total, s; zone_temp=temp)
        pred[!, "$(name)share_East"], pred[!, "$(name)share_Rest"] = o.PJM_East, o.PJM_Rest
    end
    pred.FERC_total = N.at_times(ferc_obs, times).PJM
    pred.network_total = total.PJM
    return pred
end

function heldout_table(eia, ferc, zt, out, share_until)
    rows = DataFrame()
    for (design, folds) in (("holdout", ["holdout"]), ("monthly", ["m$k" for k in 7:12]))
        trained = [isfile(joinpath(out, "networks", f, "PJM.network.json")) for f in folds]
        all(trained) || (println("skipping $design: no networks for folds $(folds[.!trained])"); continue)
        p = vcat([fold_predictions(f, eia, ferc, zt, out, share_until) for f in folds]...)
        sort!(p, "time")
        N.write_table(joinpath(out, "heldout_$design.parquet"), p)
        for approach in ("A", "B0", "B1", "B2", "B0share", "B1share", "B2share"), region in ("East", "Rest")
            e = errors(p.time, p[!, "obs_$region"], p[!, "$(approach)_$region"])
            push!(rows, merge((design=design, approach=approach, region="PJM_$region"), e); cols=:union)
        end
        tot = p.obs_East .+ p.obs_Rest
        push!(rows, merge((design=design, approach="A", region="PJM"), errors(p.time, tot, p.A_East .+ p.A_Rest));
              cols=:union)
        push!(rows, merge((design=design, approach="B", region="PJM"), errors(p.time, tot, p.network_total));
              cols=:union)
        push!(rows, merge((design=design, approach="FERC", region="PJM"), errors(p.time, tot, p.FERC_total));
              cols=:union)
    end
    return rows
end

"""Annual energy (TWh) and peak (GW) of each series in each complete weather year of one experiment."""
function experiment_annual(experiment, zt, a_east, a_rest, pjm, shares)
    rows = DataFrame()
    temps = Dict(r => N.region_temperature_of(zt, r) for r in ("PJM_East", "PJM_Rest", "PJM"))
    years = N.complete_years(zt)
    experiment == HISTORICAL && (years = years[years .>= 1981])
    for y in years
        s = N.region_series([a_east, a_rest, pjm], temps, y)
        series = Dict("A_East" => s.PJM_East, "A_Rest" => s.PJM_Rest, "A_sum" => s.PJM_East .+ s.PJM_Rest,
                      "PJM" => s.PJM)
        for (name, (m, temp)) in shares
            b = N.split_pjm(select(s, "time", "PJM"), m; zone_temp=temp, calendar_year=N.SIENNA_YEAR)
            series["$(name)_East"], series["$(name)_Rest"] = b.PJM_East, b.PJM_Rest
        end
        for (k, v) in series
            push!(rows, (experiment=experiment, year=y, series=k, twh=sum(v) / 1e6, peak_gw=maximum(v) / 1e3))
        end
        if experiment == HISTORICAL
            d = s.PJM_East .+ s.PJM_Rest .- s.PJM
            push!(rows, (experiment=experiment, year=y, series="A_sum_minus_PJM_rms", twh=NaN,
                         peak_gw=sqrt(mean(abs2, d)) / 1e3))
        end
    end
    return rows
end

"""Print a table with its numbers rounded to four significant digits."""
function show_rounded(t)
    cols = names(t, Real)
    show(stdout, MIME("text/plain"), transform(t, cols .=> (x -> round.(x; sigdigits=4)) .=> cols);
         summary=false, eltypes=false, allrows=true, allcols=true)
    println()
end

function compare(eia_path, ferc_path, tgw_dir, pjm_path, out)
    eia = N.read_load(eia_path)
    ferc = N.read_load(ferc_path)
    zt = zone_temps(tgw_dir, HISTORICAL)
    share_until = complete_until(eia.time)
    println("share fitted on EIA-930 hours before $share_until")
    held = heldout_table(eia, ferc, zt, out, share_until)
    CSV.write(joinpath(out, "heldout.csv"), held)
    show_rounded(held)
    # final models
    a_east = N.load_model(joinpath(out, "networks", "final", "PJM_East.network.json"))
    a_rest = N.load_model(joinpath(out, "networks", "final", "PJM_Rest.network.json"))
    pjm = N.load_model(pjm_path)
    N.model_region(pjm) == "PJM" || error("$pjm_path is not PJM's network")
    fit_hours = eia[eia.time .< share_until, :]
    b0 = N.fit_share(fit_hours)
    b1 = N.fit_share(fit_hours; zone_temp=zt, term="season")
    b2 = N.fit_share(fit_hours; zone_temp=zt, term="cooling")
    N.save_share(joinpath(out, "share_B0.json"), b0)
    N.save_share(joinpath(out, "share_B1.json"), b1)
    N.save_share(joinpath(out, "share_B2.json"), b2)
    println("B1 coefficients (share per K of the East-minus-Rest anomaly): Dec-Mar, Apr-May and Oct-Nov, Jun-Sep ",
            round.(b1.coefficients; digits=5))
    println("B2 coefficients (share per K of PJM_East's and PJM_Rest's cooling-degree anomalies): ",
            round.(b2.coefficients; digits=5))
    annual = DataFrame()
    for f in sort(filter(f -> startswith(f, "T2_zones_") && endswith(f, ".parquet"), readdir(tgw_dir)))
        experiment = f[10:end-8]
        z = experiment == HISTORICAL ? zt : zone_temps(tgw_dir, experiment)
        shares = Dict("B0" => (b0, nothing), "B1" => (b1, z), "B2" => (b2, z))
        append!(annual, experiment_annual(experiment, z, a_east, a_rest, pjm, shares))
        println("$experiment done")
    end
    CSV.write(joinpath(out, "annual.csv"), annual)
    hist = annual[(annual.experiment .== HISTORICAL), :]
    h = unstack(select(hist, "year", "series", "twh"), "series", "twh")
    p = unstack(select(hist, "year", "series", "peak_gw"), "series", "peak_gw")
    historical = DataFrame(year=h.year, A_sum_twh=h.A_sum, PJM_twh=h.PJM,
                           energy_diff_pct=100 .* (h.A_sum ./ h.PJM .- 1), A_sum_peak_gw=p.A_sum, PJM_peak_gw=p.PJM,
                           peak_diff_pct=100 .* (p.A_sum ./ p.PJM .- 1), hourly_rms_diff_gw=p.A_sum_minus_PJM_rms)
    CSV.write(joinpath(out, "historical.csv"), historical)
    show_rounded(historical)
    a = annual[annual.series .!= "A_sum_minus_PJM_rms", :]
    means = combine(groupby(a, ["experiment", "series"]), "twh" => mean => "twh", "peak_gw" => mean => "peak_gw")
    base = Dict(r.series => r for r in eachrow(means[means.experiment .== HISTORICAL, :]))
    means.twh_change_pct = [100 * (r.twh / base[r.series].twh - 1) for r in eachrow(means)]
    means.peak_change_pct = [100 * (r.peak_gw / base[r.series].peak_gw - 1) for r in eachrow(means)]
    CSV.write(joinpath(out, "futures.csv"), means)
    show_rounded(means)
end

if ARGS[1] == "train"
    train(ARGS[2:6]...)
elseif ARGS[1] == "compare"
    compare(ARGS[2:6]...)
else
    error("the first argument is train or compare")
end
