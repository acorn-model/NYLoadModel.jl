# Load networks for New York's neighbors: ISO-NE, IESO (Ontario) and PJM, one network per region. PJM also has a
# network for each of PJM_East and PJM_Rest, trained on EIA-930's subregions (src/eia930.jl); src/pjm_split.jl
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

"""How a region's network is trained: `temperature` names its rows for `region_temperature`, `load` the columns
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

"""
    read_zone_temperatures(path) -> DataFrame

Read hourly temperatures of the neighbors' zones from a `.parquet` or `.csv` file.

# Arguments
- `path`: a file with a column `time` and one column per zone, in °C. Times without an offset are taken as UTC. The
  zones' names are those of [`read_neighbor_weights`](@ref).

# Returns
The table, sorted by time in UTC.

# Example
```julia
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
```
"""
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
    region_temperature_of(zone_temp, region) -> DataFrame

Average the zones' temperatures into one temperature for a neighbor, weighted by population.

# Arguments
- `zone_temp`: temperatures of the neighbors' zones, from [`read_zone_temperatures`](@ref).
- `region`: `"ISONE"`, `"IESO"`, `"PJM"`, `"PJM_East"` or `"PJM_Rest"`.

# Returns
A table with `time` and one column named by the region, in °C. It is the temperature that [`predict`](@ref) needs for
the region's network.

# Example
```julia
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
NYLoadModel.region_temperature_of(zones, "ISONE")
```
"""
function region_temperature_of(zone_temp::AbstractDataFrame, region::AbstractString)
    t = region_temperature(zone_temp, region_spec(region).temperature)
    return rename!(t, names(t)[2] => region)
end

"""
    fit_region(load, zone_temp, region; years=nothing, seeds=(0, 1, 2), verbose=true, max_iter=5000) -> BaselineModel

Train the network of one neighbor on its total load.

# Arguments
- `load`: hourly load in MW, from [`read_load`](@ref). Its columns must include the region's: `ISONE`, `PJM`, `ON` for
  Ontario, or the transmission zones of `PJM_East` or `PJM_Rest`.
- `zone_temp`: temperatures of the neighbors' zones, from [`read_zone_temperatures`](@ref).
- `region`: `"ISONE"`, `"IESO"`, `"PJM"`, `"PJM_East"` or `"PJM_Rest"`.
- `years`: the training years, by default the region's own (docs/neighbors.md).
- `seeds`: one network is trained from each random seed, and their predictions are averaged.
- `verbose`: print the progress.
- `max_iter`: the most passes over the data.

# Example
```julia
load = NYLoadModel.read_load("data/ferc714/isone.parquet")
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
isone = NYLoadModel.fit_region(load, zones, "ISONE"; years=2017:2019, seeds=0:0)
```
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
    region_series(models, zone_temp, y; calendar_year=2019, year=nothing) -> DataFrame

Predict the load of one or more neighbors in one weather year.

# Arguments
- `models`: a vector of the neighbors' networks, from [`load_model`](@ref).
- `zone_temp`: temperatures of the neighbors' zones, from [`read_zone_temperatures`](@ref).
- `y`: the weather year.
- `calendar_year`: the year whose days of the week and holidays are used. `nothing` takes the weather year's own.
- `year`: the year that sets the level of demand, by default each network's last training year.

# Returns
A table with `time` (UTC, 8,760 hours) and one column per region, in MW.

# Example
```julia
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
pjm = NYLoadModel.load_model("data/PJM.network.json")
NYLoadModel.region_series([pjm], zones, 1994)
```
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
    write_region_series(models, zone_temp, years, out_dir; calendar_year=2019, year=nothing, share=nothing,
                        verbose=true) -> DataFrame

Write the neighbors' load as ACORN's files, `neighbor_load_<year>.csv`: a `datetime` column with the dates of 2019,
then one column per region, in MW.

# Arguments
- `models`, `zone_temp`, `calendar_year`, `year`: as for [`region_series`](@ref).
- `years`: the weather years, or `nothing` for every year that the temperatures cover in full.
- `out_dir`: the folder.
- `share`: `PJM_East`'s share, from [`load_share`](@ref). It splits PJM's column into `PJM_East` and `PJM_Rest`.
- `verbose`: print a line for each year.

# Returns
A table with `year`, `region`, `twh` (annual energy) and `peak_mw`, also written to `neighbor_load_summary.csv`.

# Example
```julia
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
models = [NYLoadModel.load_model("data/\$region.network.json") for region in ("ISONE", "PJM", "IESO")]
share = NYLoadModel.load_share("data/pjm_share.json")
NYLoadModel.write_region_series(models, zones, [1994], "data/neighbors"; share)
```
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
