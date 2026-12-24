# Building electrification: the electricity added by an upgrade package, by NYISO zone, at full adoption.
#
# The training data are NREL's End-Use Load Profiles for the U.S. building stock, as aggregates over the NYISO region
# for each building type (2018 weather, 15-minute steps):
# - residential: ResStock 2024 release 2 (AMY2018), default upgrade 1, ENERGY STAR air-source heat pump with electric
#   backup;
# - commercial: ComStock 2024 release 1 (AMY2018), default upgrades 1 and 8 together: variable-speed heat pump rooftop
#   units with electric backup (upgrade 1, for buildings with packaged single-zone air conditioners) and heat pump
#   boilers with electric backup (upgrade 8, for buildings heated by natural gas boilers). No building takes both
#   (docs/design/new-york.md, "Heat pumps for commercial buildings").
#
# A sector can take several upgrades (`upgrade_list`), whose increases are summed; this is right only for upgrades that
# apply to different buildings. The target is the electricity increase over the baseline stock, -(electricity savings),
# summed over building types and upgrades: the load added if every building in the NYISO region took the upgrades that
# apply to it. One network per sector maps temperature and calendar to that increase. It is trained on a NY temperature
# weighted by each zone's share of the increase (`zone_shares`) and applied zone by zone: a zone's load is its scale
# times the network's output for that zone's own temperature. Each zone's scale is set after training so that the zone's
# 2018 total over the target period equals NREL's for the counties in it (`zone_target`). Using a zone's share as its
# scale would count the zone's climate twice, since the share already reflects the zone's 2018 weather and the network
# then responds to the zone's temperature (docs/design/new-york.md, "One network for each building sector").
#
# NREL timestamps are local standard time (UTC-5 all year: the 2018 files have 02:15 on 11 March and a single 01:15 on
# 4 November) and mark the end of each 15-minute step (the first is 00:15 on 1 January).

const OEDI = "https://oedi-data-lake.s3.amazonaws.com/nrel-pds-building-stock/" *
             "end-use-load-profiles-for-us-building-stock"
const RELEASES = Dict("resstock" => "2024/resstock_amy2018_release_2", "comstock" => "2024/comstock_amy2018_release_1")
const DEFAULT_UPGRADE = Dict("resstock" => [1], "comstock" => [1, 8])

"""
    upgrade_list(stock, upgrade=nothing)

The upgrades of a sector as a sorted vector: `nothing` gives the stock's default, an integer a single upgrade, and a
vector or a string such as "1,8" several upgrades. The increases of several upgrades are summed, which is right
only when no building takes more than one.
"""
upgrade_list(stock, ::Nothing) = DEFAULT_UPGRADE[stock]
upgrade_list(stock, upgrade::Integer) = [Int(upgrade)]
upgrade_list(stock, upgrade::AbstractVector) = sort!(unique(Int.(upgrade)))
upgrade_list(stock, upgrade::AbstractString) = upgrade_list(stock, parse.(Int, strip.(split(upgrade, ","))))
upgrade_list(stock) = upgrade_list(stock, nothing)

"""The upgrades as text, e.g. "1+8"."""
upgrade_label(upgrades) = join(upgrades, "+")
const BUILDING_TYPES = Dict(
    "resstock" => ["mobile_home", "single-family_detached", "single-family_attached",
                   "multi-family_with_2_-_4_units", "multi-family_with_5plus_units"],
    "comstock" => ["fullservicerestaurant", "hospital", "largehotel", "largeoffice", "mediumoffice", "outpatient",
                   "primaryschool", "quickservicerestaurant", "retailstandalone", "retailstripmall", "secondaryschool",
                   "smallhotel", "smalloffice", "warehouse"])
const SAVINGS = "out.electricity.total.energy_consumption.kwh.savings"
const STANDARD_OFFSET = Hour(5)     # New York standard time is UTC-5
const NREL_YEAR = 2018              # the weather year of the AMY2018 releases
const WINTER_MONTHS = ("jan", "feb", "dec")

"""Candidate file names. The releases write upgrades below 10 differently (ResStock up01-, ComStock up1-, per the
2024 ResStock release README), so both spellings are tried."""
aggregate_names(upgrade, building_type) = ["up$(lpad(upgrade, 2, '0'))-nyiso-$building_type.csv",
                                           "up$upgrade-nyiso-$building_type.csv"]

aggregate_url(stock, upgrade, name) = "$OEDI/$(RELEASES[stock])/timeseries_aggregates/by_iso_rto_region/" *
                                      "upgrade%3D$upgrade/iso_rto_region%3DNYISO/$name"

"""The server's Content-Length for `url`, or `nothing` if it has no such file (status 403 or 404)."""
function content_length(url)
    r = Downloads.request(url; method="HEAD", throw=false, timeout=60)
    r isa Downloads.RequestError && throw(r)
    r.status in (403, 404) && return nothing
    200 <= r.status < 300 || error("HEAD $url: HTTP status $(r.status)")
    for (k, v) in r.headers
        lowercase(k) == "content-length" && return parse(Int, v)
    end
    return -1
end

"""Download the first of the URLs that exists on the server to its destination, unless a complete copy is there
already (a file counts as complete when its size equals the server's Content-Length). Returns the destination, or
`nothing` if the server has none of the URLs."""
function download_first(urls_and_dests; verbose=true)
    for (url, dest) in urls_and_dests
        size = content_length(url)
        size === nothing && continue
        isfile(dest) && filesize(dest) == size && return dest
        verbose && println("downloading $(basename(dest)) ($(round(Int, size / 1e6)) MB)")
        mkpath(dirname(dest))
        part = dest * ".part"
        Downloads.download(url, part)
        filesize(part) == size || error("$(basename(dest)): got $(filesize(part)) bytes, expected $size")
        mv(part, dest; force=true)
        return dest
    end
    return nothing
end

"""
    download_aggregates(stock, upgrade, cache_dir; building_types=nothing, verbose=true) -> Vector{String}

Download NREL's simulated load for the NYISO region, one file per type of building. A complete file that is already
there is not downloaded again.

# Arguments
- `stock`: `"resstock"` or `"comstock"`.
- `upgrade`: the number of NREL's upgrade, or a vector of several.
- `cache_dir`: the folder. The files go to `<stock>/upgrade=<n>/` in it.
- `building_types`: NREL's names of the types to download, by default all.

# Returns
The files' paths, for [`read_increase`](@ref).

# Example
```julia
files = NYLoadModel.download_aggregates("resstock", 1, "data/nrel")
```
"""
download_aggregates(stock, upgrades::AbstractVector, cache_dir; kw...) =
    reduce(vcat, [download_aggregates(stock, u, cache_dir; kw...) for u in upgrades])

function download_aggregates(stock, upgrade::Integer, cache_dir; building_types=nothing, verbose=true)
    out = joinpath(cache_dir, stock, "upgrade=$upgrade")
    paths = String[]
    for bt in something(building_types, BUILDING_TYPES[stock])
        names = aggregate_names(upgrade, bt)
        dest = download_first([(aggregate_url(stock, upgrade, n), joinpath(out, n)) for n in names]; verbose)
        dest === nothing && error("no aggregate for $stock upgrade $upgrade, $bt: tried $names")
        push!(paths, dest)
    end
    return paths
end

"""Candidate names of New York's metadata-and-annual-results file (upgrade 0 is the baseline stock)."""
annual_names(upgrade) = upgrade == 0 ? ["NY_baseline_metadata_and_annual_results.parquet"] :
                        ["NY_upgrade$(lpad(upgrade, 2, '0'))_metadata_and_annual_results.parquet",
                         "NY_upgrade$(upgrade)_metadata_and_annual_results.parquet"]

"""
    download_annual(stock, upgrade, cache_dir; verbose=true)

Download New York's per-building annual results for one upgrade (0: baseline) to `<cache_dir>/<stock>/annual/`.
ResStock's files hold annual totals; ComStock's also hold monthly electricity consumption.
"""
function download_annual(stock, upgrade, cache_dir; verbose=true)
    names = annual_names(upgrade)
    urls = [("$OEDI/$(RELEASES[stock])/metadata_and_annual_results/by_state/state%3DNY/parquet/$n",
             joinpath(cache_dir, stock, "annual", n)) for n in names]
    dest = download_first(urls; verbose)
    dest === nothing && error("no New York annual results for $stock upgrade $upgrade: tried $names")
    return dest
end

sum_skipnan(v) = sum(x for x in v if !isnan(x); init=0.0)
values_or_nan(col) = [ismissing(x) ? NaN : Float64(x) for x in col]

"""
    county_increase(stock, upgrade_file; baseline_file=nothing)

Electricity an upgrade adds in each New York county (NYISO region) at full adoption, summed over NREL's sample
buildings with their weights. Columns: county, then MWh in 2018: `annual_mwh` (all end uses), `heating_mwh` (the heating
end uses), `winter_mwh` (all end uses, January, February and December; ComStock only, from the upgrade's and the
baseline's monthly consumption, so `baseline_file` is needed, matched building by building on `bldg_id`). Counties are
named as in the Census county files (without " County"), and sorted.
"""
function county_increase(stock::AbstractString, upgrade_file::AbstractString; baseline_file=nothing)
    u = DataFrame(Parquet2.Dataset(upgrade_file); copycols=false)
    if "in.iso_rto_region" in names(u)
        u = u[coalesce.(u[!, "in.iso_rto_region"] .== "NYISO", false), :]
    end
    county = replace.(replace.(String.(u[!, "in.county_name"]), " County" => ""), "NY, " => "")
    w = Float64.(u.weight)
    if stock == "resstock"
        heating_cols = [c for c in names(u) if startswith(c, "out.electricity.heating") &&
                                               endswith(c, ".energy_consumption.kwh.savings")]
        total = values_or_nan(u[!, SAVINGS])
        heating = [sum_skipnan(r) for r in eachrow(reduce(hcat, [values_or_nan(u[!, c]) for c in heating_cols]))]
    else
        total = values_or_nan(u[!, "out.electricity.total.energy_savings"])
        heating = values_or_nan(u[!, "out.electricity.heating.energy_savings"])
    end
    nan0(x) = isnan(x) ? 0.0 : x
    rows = DataFrame("county" => county, "annual_mwh" => -nan0.(total) .* w ./ 1000,
                     "heating_mwh" => -nan0.(heating) .* w ./ 1000, "winter_mwh" => fill(NaN, length(w)))
    if stock == "comstock"
        baseline_file === nothing && throw(ArgumentError("ComStock's winter increase needs the baseline file"))
        months = ["out.electricity.total.$m.energy_consumption..kwh" for m in WINTER_MONTHS]
        b = DataFrame(Parquet2.Dataset(baseline_file); copycols=false)
        pos = Dict(id => i for (i, id) in enumerate(b.bldg_id))
        all(id -> haskey(pos, id), u.bldg_id) || throw(ArgumentError("buildings missing from the baseline file"))
        r = [pos[id] for id in u.bldg_id]
        D = reduce(hcat, [values_or_nan(u[!, m]) .- values_or_nan(b[!, m])[r] for m in months])
        any(m -> any(isnan, values_or_nan(b[!, m])[r]), months) &&
            throw(ArgumentError("buildings missing from the baseline file"))
        rows.winter_mwh = [sum_skipnan(row) for row in eachrow(D)] .* w ./ 1000
    end
    out = combine(groupby(rows, "county"; sort=true), "annual_mwh" => sum => "annual_mwh",
                  "heating_mwh" => sum => "heating_mwh", "winter_mwh" => sum => "winter_mwh")
    return out
end

"""
    read_increase(paths) -> DataFrame

Read the electricity that an upgrade adds in the NYISO region, hour by hour, from NREL's files.

# Arguments
- `paths`: the files of [`download_aggregates`](@ref). Their loads are summed.

# Returns
A table with `time` (UTC) and `increase_MW`. A positive value is more load. Hours at the ends of the year that lack a
15-minute step are left out.

# Example
```julia
files = NYLoadModel.download_aggregates("resstock", 1, "data/nrel")
increase = NYLoadModel.read_increase(files)
sum(increase.increase_MW) / 1e6     # about 58.4 TWh in 2018
```
"""
function read_increase(paths)
    total = nothing
    for p in paths
        d = CSV.read(p, DataFrame; select=["timestamp", SAVINGS], types=Dict("timestamp" => String),
                     missingstring=MISSING_STRINGS)
        hour = floor.(utc.(d.timestamp) .- Minute(15), Hour) .+ STANDARD_OFFSET
        g = combine(groupby(DataFrame("hour" => hour, "v" => values_or_nan(d[!, SAVINGS])), "hour"),
                    "v" => (v -> count(!isnan, v) == 4 ? sum(v) : NaN) => "v")
        s = Dict(zip(g.hour, g.v))
        total = total === nothing ? s :
                Dict(h => get(total, h, NaN) + get(s, h, NaN) for h in union(keys(total), keys(s)))
    end
    hours = sort([h for (h, v) in total if !isnan(v)])
    return DataFrame("time" => hours, "increase_MW" => [-total[h] / 1000 for h in hours])   # kWh in an hour / 1000
end

building_feature_names() = ["hour"; "day_of_year"; "T2C"; "T24"; DOW_COLUMNS; "holiday"]

"""
    building_features(time, t2c; times=nothing, calendar_year=nothing)

Inputs from one temperature series (`t2c` at the UTC hours `time`; pass the whole record so the first hours have a
previous day) for the hours `times` (default: all of `time`), after a `time` column.
"""
function building_features(time::AbstractVector{DateTime}, t2c::AbstractVector{<:Real}; times=nothing,
                           calendar_year=nothing)
    frame = DataFrame("time" => collect(time), "T2C" => Float64.(t2c))
    times = times === nothing ? copy(frame.time) : collect(times)
    frame = lookback_rows(frame, times)
    frame.T24 = previous_mean(frame).T2C
    X = at_times(frame, times)
    cal = calendar_features(calendar_year === nothing ? times : same_position(times, calendar_year))
    return hcat(DataFrame("time" => times), select(cal, Not("time")), select(X, Not("time")))
end

"""
    target_hours(months=nothing; year=NREL_YEAR)

The hours of `year` in New York standard time, in the given months (all if `nothing`), as UTC hour starts.
"""
function target_hours(months=nothing; year::Integer=NREL_YEAR)
    local_hours = standard_hours(year)
    months === nothing || (local_hours = filter(t -> month(t) in months, local_hours))
    return local_hours .+ STANDARD_OFFSET
end

"""
    SectorModel

A trained network for the load that heat pumps add in homes (`stock` is `"resstock"`) or in commercial buildings
(`"comstock"`). [`load_model`](@ref) reads one and [`fit_sector`](@ref) trains one.

Its other fields are `upgrade` (NREL's upgrades whose load is summed), `zone_shares` (each zone's share of the added
load), `zone_scale` (each zone's factor), `ensemble` (the networks) and `info` (hours and totals of the training).
"""
struct SectorModel
    stock::String
    upgrade::Vector{Int}              # the upgrades, whose increases are summed
    zone_shares::Dict{String, Float64}    # zone -> share of the added load (sums to 1); weights training temperature
    zone_scale::Dict{String, Float64}     # zone -> multiplier of the network's output
    ensemble::Ensemble
    info::Dict{String, Any}
end

"""The network's output (MW) for each zone's own temperature, before the zone's scale, after a `time` column."""
function unscaled(m::SectorModel, temp::AbstractDataFrame; times=nothing, calendar_year=nothing)
    out = nothing
    for z in ZONES
        X = building_features(temp.time, temp[!, z]; times, calendar_year)
        any(isnan, Matrix(select(X, Not("time")))) &&
            throw(ArgumentError("missing temperature in zone $z for some of the requested hours"))
        out === nothing && (out = DataFrame("time" => X.time))
        out[!, z] = predict(m.ensemble, X).y
    end
    return out
end

"""
    predict(m::SectorModel, temp; times=nothing, calendar_year=nothing)

The load added at full adoption: each zone's factor times the network's output for the zone's own temperature.
"""
function predict(m::SectorModel, temp::AbstractDataFrame; times=nothing, calendar_year=nothing)
    out = unscaled(m, temp; times, calendar_year)
    for z in ZONES
        out[!, z] .*= m.zone_scale[z]
    end
    return out
end
