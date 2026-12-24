# Load networks for New York's neighbors: ISO-NE, IESO (Ontario) and PJM, one network per region. PJM also has a
# network for each of GenX's PJM_East and PJM_Rest, trained on EIA-930's subregions (src/eia930.jl); src/pjm_split.jl
# splits the PJM network's total between them instead.
#
# A region's network is the baseline network (baseline.jl) with a single zone, the region: it predicts the region's
# total load from one temperature, the population-weighted mean over the region's zones in neighbor_weights.csv
# (`region_temperature`), with day of week and holidays in the region's local time. Its other inputs and its year
# input are the baseline network's, so in simulation every weather year is predicted at the load level of the last
# training year. python/scripts/compare_pjm_sources.py (tag python-final) trained PJM's networks this way in Python.
#
# The series for ACORN hold one standard year (8,760 UTC hours, 29 February removed) relabeled onto the 2019
# calendar, with day of week and holidays taken from 2019, as `build` writes New York's.

"""How a region's network is trained: `temperature` names its GenX zone for `region_temperature`, `load` the columns
of its load file that sum to its total, and `years` its default training years."""
struct Region
    temperature::String
    load::Vector{String}
    timezone::String
    holidays::String
    years::Vector{Int}
end

# Default training years, all ending in 2019, the last year of TGW's historical temperatures: for ISO-NE, every year of
# its FERC Form 714 total, which starts in 2006; for IESO, the full calendar years of Ontario Demand, which starts on 1
# May 2002; for PJM, FERC Form 714's years after EKPC joined in June 2013 except 2015, whose monthly totals are too low
# (docs/design/neighbors.md). PJM_East and PJM_Rest sum the transmission zones of EIA-930's
# subregion files, whose usable hours start on 18 September 2018, so they have 2018 and 2019 only.
const PJM_EAST_ZONES = ["AECO", "BGE", "DPL", "JCPL", "PECO", "PEPCO", "PSEG", "RECO"]
const PJM_REST_ZONES = ["AEP", "APS", "ATSI", "COMED", "DAY", "DEOK", "DOM", "DUQ", "EKPC", "METED", "PENELEC", "PPL"]
const REGIONS = Dict(
    "ISONE" => Region("NENG_Rest", ["ISONE"], NY_TZ, "US", collect(2006:2019)),
    "IESO" => Region("IESO", ["ON"], "America/Toronto", "ON", collect(2003:2019)),
    "PJM" => Region("PJM", ["PJM"], NY_TZ, "US", [2014; 2016:2019]),
    "PJM_East" => Region("PJM_East", PJM_EAST_ZONES, NY_TZ, "US", [2018, 2019]),
    "PJM_Rest" => Region("PJM_Rest", PJM_REST_ZONES, NY_TZ, "US", [2018, 2019]))

function region_spec(region::AbstractString)
    haskey(REGIONS, region) ||
        throw(ArgumentError("unknown region $(repr(region)); known: $(join(sort(collect(keys(REGIONS))), ", "))"))
    return REGIONS[region]
end

"""Zone temperatures from `neighbor-temperature` (a table with a `time` column and one column per zone), with the
times in UTC and sorted."""
function read_zone_temperatures(path::AbstractString)
    df = read_table(path)
    df.time = utc.(df.time)
    return sort!(df, "time")
end

"""
    region_load(load, region)

The region's total load: `time` and a column named `region`, the sum of its zones' columns in `load` (a table read by
`read_load`), NaN in any hour in which one of them is missing.
"""
function region_load(load::AbstractDataFrame, region::AbstractString)
    r = region_spec(region)
    missing_cols = setdiff(r.load, names(load))
    isempty(missing_cols) || throw(ArgumentError("no load for $region's zones $missing_cols"))
    total = sum(Float64.(coalesce.(load[!, c], NaN)) for c in r.load)
    return DataFrame("time" => load.time, region => total)
end

"""
    region_temperature_of(zone_temp, region)

The region's temperature (`region_temperature` of its GenX zone) from the zone temperatures of
`neighbor-temperature`, as `time` and a column named `region`.
"""
function region_temperature_of(zone_temp::AbstractDataFrame, region::AbstractString)
    t = region_temperature(zone_temp, region_spec(region).temperature)
    return rename!(t, names(t)[2] => region)
end

"""
    fit_region(load, zone_temp, region; years=nothing, seeds=SEEDS, verbose=true, max_iter=MAX_ITER)

Train the network of `region` (a key of `REGIONS`, such as "ISONE", "IESO", "PJM" or "PJM_East") on its total load
(`region_load`) and its temperature (`region_temperature_of`) in `years` (default: the region's `REGIONS` years).
`zone_temp` is a table of zone temperatures from `neighbor-temperature`. Returns a `BaselineModel` with one zone, the
region.
"""
function fit_region(load::AbstractDataFrame, zone_temp::AbstractDataFrame, region::AbstractString; years=nothing,
                    seeds=SEEDS, verbose::Bool=true, max_iter::Integer=MAX_ITER)
    r = region_spec(region)
    verbose && print("$region ")
    return fit_baseline(region_load(load, region), region_temperature_of(zone_temp, region);
                        years=years === nothing ? r.years : years, seeds, zones=[region], timezone=r.timezone,
                        holidays=r.holidays, verbose, max_iter)
end

"""The region a network predicts: its only zone, which must be a key of `REGIONS`."""
function model_region(m::BaselineModel)
    length(m.zones) == 1 && haskey(REGIONS, only(m.zones)) ||
        throw(ArgumentError("not a region's network: zones $(m.zones)"))
    return only(m.zones)
end

"""
    region_series(models, zone_temp, y; calendar_year=SIENNA_YEAR, year=nothing)

Each region's load (MW) in the standard hours of weather year `y`: `time`, then one column per model in `models`,
named by its region. `calendar_year` and `year` are as in `build` (`year`: the networks' year input, by default each
network's last training year).
"""
region_series(models::AbstractVector{BaselineModel}, zone_temp::AbstractDataFrame, y::Integer;
              calendar_year=SIENNA_YEAR, year=nothing) =
    region_series(models, region_temperatures(models, zone_temp), y; calendar_year, year)

function region_series(models::AbstractVector{BaselineModel}, temps::AbstractDict, y::Integer;
                       calendar_year=SIENNA_YEAR, year=nothing)
    times = standard_hours(y)
    out = DataFrame("time" => times)
    for m in models
        region = model_region(m)
        temp = temps[region]
        has_full_year(temp, y) || throw(ArgumentError("the temperature record does not cover all of $y"))
        out[!, region] = predict(m, temp; times, year, calendar_year)[!, region]
    end
    return out
end

"""Each model's region temperature (`region_temperature_of`), by region."""
region_temperatures(models, zone_temp::AbstractDataFrame) =
    Dict(r => region_temperature_of(zone_temp, r) for r in model_region.(models))

"""
    write_region_series(models, zone_temp, years, out_dir; calendar_year=SIENNA_YEAR, year=nothing, share=nothing,
                        verbose=true)

Write <out_dir>/neighbor_load_<y>.csv for each weather year `y` in `years` (`nothing`: every year the temperature
covers completely): a `datetime` column on the 2019 calendar, as in ACORN's load series, then one column per model,
in MW. With `share` (a `ShareModel`), the PJM network's column is split into PJM_East and PJM_Rest (`split_pjm`, with
the same calendar). Also writes <out_dir>/neighbor_load_summary.csv with each year's and region's annual energy (TWh)
and peak (MW), which it returns.
"""
function write_region_series(models::AbstractVector{BaselineModel}, zone_temp::AbstractDataFrame, years,
                             out_dir::AbstractString; calendar_year=SIENNA_YEAR, year=nothing, share=nothing,
                             verbose::Bool=true)
    regions = model_region.(models)
    allunique(regions) || throw(ArgumentError("two networks for one region: $regions"))
    columns = regions
    if share !== nothing
        "PJM" in regions || throw(ArgumentError("a share model needs PJM's network"))
        isempty(intersect(regions, SHARE_REGIONS)) ||
            throw(ArgumentError("networks for PJM_East or PJM_Rest and a share model for them"))
        k = findfirst(==("PJM"), regions)
        columns = [regions[1:(k - 1)]; collect(SHARE_REGIONS); regions[(k + 1):end]]
    end
    years === nothing && (years = complete_years(zone_temp))
    temps = region_temperatures(models, zone_temp)
    rows = DataFrame(year=Int[], region=String[], twh=Float64[], peak_mw=Float64[])
    mkpath(out_dir)
    for y in years
        load = region_series(models, temps, y; calendar_year, year)
        if share !== nothing
            parts = split_pjm(select(load, "time", "PJM"), share; zone_temp, calendar_year)
            load = hcat(select(load, Not("PJM")), select(parts, Not("time")))
        end
        df = to_sienna_index(select(load, "time", columns))
        any(isnan, Matrix(df[!, columns])) && throw(ArgumentError("neighbor_load_$y: missing values"))
        CSV.write(joinpath(out_dir, "neighbor_load_$y.csv"), df; dateformat="yyyy-mm-dd HH:MM:SS")
        for r in columns
            push!(rows, (y, r, sum(load[!, r]) / 1e6, maximum(load[!, r])))
        end
        verbose && println("$y: " * join(["$r $(round(sum(load[!, r]) / 1e6; digits=1)) TWh" for r in columns], ", "))
    end
    CSV.write(joinpath(out_dir, "neighbor_load_summary.csv"), rows)
    return rows
end
