# Splitting PJM's total load between PJM_East and PJM_Rest by PJM_East's share of the total.
#
# PJM's network predicts PJM's total (regions.jl). EIA-930's subregion files give PJM's load by transmission zone from
# 18 September 2018 (eia930.jl), from which PJM_East's share of the total, East / (East + Rest), is modeled as
#
#     share = cell(month, hour, day type) + level(year) + temperature term
#
# with month, hour and day type (weekday, Saturday, or Sunday or holiday) in Eastern time. The cells and each year's
# level are fitted together by least squares weighted by PJM's total load, so that the split keeps each cell's energy,
# on every hour with both regions' load; no temperature is needed for them, so they use every year of the files. The
# level is that of one year, by default the PJM network's last training year, since PJM_Rest's load has grown faster
# than PJM_East's since 2019 and the network's total is at that year's load level. The optional temperature term is
# one of two, each a sum of coefficients times temperature variables, each variable taken as its departure from its
# mean in the same month and UTC hour over the temperature record's complete years:
# - "cooling" (the default): PJM_East's and PJM_Rest's cooling degrees, each hour's temperature above a base (18 °C
#   by default) or zero, with one coefficient each, the same in every month;
# - "season": ΔT, PJM_East's temperature minus PJM_Rest's (`region_temperature`), with one coefficient for each
#   season (December to March, April and May with October and November, June to September).
# The coefficients are fitted by the same weighted least squares to the cells' residuals on the hours with both load
# and temperature (from 18 September 2018 to the end of TGW's historical run in 2019). PJM_Rest is the total minus
# PJM_East.

const DAY_TYPES = ("weekday", "Saturday", "Sunday or holiday")
const SEASON_OF_MONTH = (1, 1, 1, 2, 2, 3, 3, 3, 3, 2, 2, 1)       # 1 Dec-Mar, 2 Apr-May and Oct-Nov, 3 Jun-Sep
const SHARE_REGIONS = ("PJM_East", "PJM_Rest")
const SHARE_TERMS = ("none", "season", "cooling")
const COOLING_BASE = 18.0

"""`PJM_East`'s share of PJM's load by calendar cell and year, and optionally by temperature (see above)."""
struct ShareModel
    cells::Array{Float64, 3}         # month × hour (0-23, as 1-24) × day type, in the reference year
    levels::Dict{Int, Float64}       # each fitted year's level, relative to the reference (first) year
    year::Int                        # the year whose level the split uses
    timezone::String
    holidays::String
    term::String                     # the temperature term: "none", "season" or "cooling" (see above)
    cooling_base::Float64            # base temperature (°C) of the cooling degrees
    coefficients::Vector{Float64}    # the term's coefficients, share per K of each regressor
    climatology::Array{Float64, 3}   # month × UTC hour × variable: each temperature variable's mean
    info::Dict{String, Any}
end

"""Month, hour (1-24) and day type (1-3) of each UTC time in `timezone`, with holidays from `holidays`."""
function share_cells(times::AbstractVector{DateTime}; timezone::AbstractString=NY_TZ, holidays::AbstractString="US")
    tz = TimeZone(timezone)
    lt = [local_time(t, tz) for t in times]
    dates = Date.(lt)
    hol = isempty(times) ? Set{Date}() : Set(holiday_dates(holidays, minimum(dates), maximum(dates)))
    dtype = map(dates) do d
        (d in hol || dayofweek(d) == Sunday) ? 3 : dayofweek(d) == Saturday ? 2 : 1
    end
    return month.(lt), hour.(lt) .+ 1, dtype, year.(lt)
end

"""
    east_share(load)

`PJM_East`'s and `PJM_Rest`'s load and `PJM_East`'s share of their total, in the hours where every one of their
transmission zones has load: `time`, `PJM_East`, `PJM_Rest`, `total` and `share`. `load` is a table of transmission
zones, such as `EIA930.prepare`'s.
"""
function east_share(load::AbstractDataFrame)
    east = region_load(load, "PJM_East").PJM_East
    rest = region_load(load, "PJM_Rest").PJM_Rest
    out = DataFrame("time" => load.time, "PJM_East" => east, "PJM_Rest" => rest, "total" => east .+ rest)
    out = out[.!isnan.(out.total), :]
    out.share = out.PJM_East ./ out.total
    return out
end

"""
    temperature_variables(zone_temp, term, cooling_base)

The UTC times of `zone_temp` and a matrix of the temperature variables of `term` at them, one column per variable:
ΔT, `PJM_East`'s temperature minus `PJM_Rest`'s, for "season"; `PJM_East`'s and `PJM_Rest`'s cooling degrees above
`cooling_base` (°C) for "cooling".
"""
function temperature_variables(zone_temp::AbstractDataFrame, term::AbstractString, cooling_base::Real)
    e = region_temperature(zone_temp, "PJM_East")
    r = region_temperature(zone_temp, "PJM_Rest")
    e.time == r.time || throw(ArgumentError("PJM_East's and PJM_Rest's temperatures have different hours"))
    term == "season" && return e.time, reshape(e.PJM_East .- r.PJM_Rest, :, 1)
    term == "cooling" && return e.time, hcat(max.(e.PJM_East .- cooling_base, 0.0),
                                             max.(r.PJM_Rest .- cooling_base, 0.0))
    throw(ArgumentError("no temperature variables for the term \"$term\""))
end

"""Each temperature variable's mean by month and UTC hour over the complete years of `zone_temp`."""
function variable_climatology(zone_temp::AbstractDataFrame, term::AbstractString, cooling_base::Real)
    t, x = temperature_variables(zone_temp, term, cooling_base)
    keep = in(Set(complete_years(zone_temp))).(year.(t))
    any(keep) || throw(ArgumentError("the temperature record has no complete year"))
    c = zeros(12, 24, size(x, 2))
    n = zeros(Int, 12, 24)
    for i in findall(keep)
        a, b = month(t[i]), hour(t[i]) + 1
        n[a, b] += 1
        c[a, b, :] .+= x[i, :]
    end
    return c ./ n
end

"""The temperature variables' departures from `clim` at each of `times`; rows are NaN where `zone_temp` has none."""
function variable_anomaly(zone_temp::AbstractDataFrame, clim::AbstractArray{<:Real, 3}, term::AbstractString,
                          cooling_base::Real, times::AbstractVector{DateTime})
    t, x = temperature_variables(zone_temp, term, cooling_base)
    row = Dict(v => i for (i, v) in enumerate(t))
    out = fill(NaN, length(times), size(x, 2))
    for (k, v) in enumerate(times)
        i = get(row, v, 0)
        i == 0 || (out[k, :] .= x[i, :] .- clim[month(v), hour(v) + 1, :])
    end
    return out
end

"""The term's regressors: for "cooling", the anomalies; for "season", ΔT's anomaly in one column per season, zero
outside that season."""
function term_regressors(term::AbstractString, anom::AbstractMatrix, times::AbstractVector{DateTime})
    term == "season" || return anom
    season = [SEASON_OF_MONTH[month(t)] for t in times]
    return hcat([anom[:, 1] .* (season .== k) for k in 1:3]...)
end

"""
    fit_share(load; zone_temp=nothing, term="cooling", cooling_base=18.0, year=2019, timezone="America/New_York",
              holidays="US") -> ShareModel

Fit `PJM_East`'s share of PJM's load. The share has a value for each month, hour and type of day (weekday, Saturday, or
Sunday and holiday), a level for each year, and a part that depends on temperature.

# Arguments
- `load`: PJM's hourly load by transmission zone in MW, from [`read_load`](@ref). Only hours with every zone count, and
  every month, hour and type of day must occur.
- `zone_temp`: temperatures of the neighbors' zones. Without them, the share doesn't depend on temperature.
- `term`: how temperature enters. `"cooling"` uses each region's degrees above `cooling_base`. `"season"` uses the
  difference between the two regions' temperatures, by season.
- `cooling_base`: in °C.
- `year`: the year whose level the share uses. It must be in `load`.
- `timezone`, `holidays`: where the hour, the type of day and the holidays are taken.

# Example
```julia
load = NYLoadModel.read_load("data/eia930/pjm_zones.parquet")
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
share = NYLoadModel.fit_share(load; zone_temp=zones)
```
"""
function fit_share(load::AbstractDataFrame; zone_temp=nothing, term::AbstractString="cooling",
                   cooling_base::Real=COOLING_BASE, year::Integer=maximum(REGIONS["PJM"].years),
                   timezone::AbstractString=NY_TZ, holidays::AbstractString="US")
    term in SHARE_TERMS || throw(ArgumentError("the temperature term is one of $SHARE_TERMS"))
    zone_temp === nothing && (term = "none")
    s = east_share(load)
    nrow(s) > 0 || throw(ArgumentError("no hours with load in every transmission zone"))
    m, h, d, y = share_cells(s.time; timezone, holidays)
    years = sort(unique(y))
    year in years || throw(ArgumentError("no hours in $year, whose level the split would use; fitted: $years"))
    # weighted least squares for 864 cells and a level for each year after the first
    ncell = 12 * 24 * 3
    cell = LinearIndices((12, 24, 3))[CartesianIndex.(m, h, d)]
    ypos = Dict(v => k for (k, v) in enumerate(years))
    p = ncell + length(years) - 1
    A, b = zeros(p, p), zeros(p)
    for (c, yy, w, x) in zip(cell, y, s.total, s.share)
        A[c, c] += w
        b[c] += w * x
        k = ypos[yy]
        k == 1 && continue
        j = ncell + k - 1
        A[c, j] += w; A[j, c] += w; A[j, j] += w
        b[j] += w * x
    end
    empty = findall(iszero, diag(A)[1:ncell])
    isempty(empty) || throw(ArgumentError("$(length(empty)) of the month, hour and day-type cells have no hours"))
    beta = Symmetric(A) \ b
    cells = reshape(beta[1:ncell], 12, 24, 3)
    levels = Dict(v => k == 1 ? 0.0 : beta[ncell + k - 1] for (k, v) in enumerate(years))
    fitted = beta[cell] .+ [levels[v] for v in y]
    info = Dict{String, Any}("hours" => nrow(s), "first_hour" => string(first(s.time)),
                             "last_hour" => string(last(s.time)),
                             "annual_share" => Dict(string(v) => sum(s.PJM_East[y .== v]) / sum(s.total[y .== v])
                                                    for v in years),
                             "rms_error" => sqrt(sum(s.total .* (s.share .- fitted) .^ 2) / sum(s.total)))
    coefficients, clim = Float64[], zeros(12, 24, 0)
    if term != "none"
        clim = variable_climatology(zone_temp, term, cooling_base)
        anom = variable_anomaly(zone_temp, clim, term, cooling_base, s.time)
        ok = vec(all(!isnan, anom; dims=2))
        count(ok) > 0 || throw(ArgumentError("no hours with both load and temperature"))
        X = term_regressors(term, anom[ok, :], s.time[ok])
        w = s.total[ok]
        G = X' * (w .* X)
        empty = findall(iszero, diag(G))
        isempty(empty) || throw(ArgumentError(term == "season" ?
                                              "no hours with load and temperature in season $(first(empty))" :
                                              "a temperature variable is constant over the hours fitted"))
        coefficients = Symmetric(G) \ (X' * (w .* (s.share .- fitted)[ok]))
        info["temperature_hours"] = count(ok)
    end
    return ShareModel(cells, levels, year, timezone, holidays, term, Float64(cooling_base), coefficients, clim,
                      info)
end

"""
    predict_share(m, times; zone_temp=nothing, calendar_year=nothing, year=m.year)

`PJM_East`'s share at the UTC hours `times`, at the level of `year`. With `calendar_year`, the calendar cells come from
the same positions in that year (`same_position`, as the series do), and `times` must be one standard year. A model
with a temperature term needs `zone_temp`, whose temperatures at `times` it uses.
"""
function predict_share(m::ShareModel, times::AbstractVector{DateTime}; zone_temp=nothing, calendar_year=nothing,
                       year::Integer=m.year)
    haskey(m.levels, year) || throw(ArgumentError("no level for $year; fitted: $(sort(collect(keys(m.levels))))"))
    cal = calendar_year === nothing ? times : same_position(times, calendar_year)
    mo, h, d, _ = share_cells(cal; timezone=m.timezone, holidays=m.holidays)
    share = [m.cells[a, b, c] for (a, b, c) in zip(mo, h, d)] .+ m.levels[year]
    if m.term != "none"
        zone_temp === nothing && throw(ArgumentError("this share model needs zone temperatures"))
        anom = variable_anomaly(zone_temp, m.climatology, m.term, m.cooling_base, times)
        any(isnan, anom) && throw(ArgumentError("missing temperature for some of the requested hours"))
        share .+= term_regressors(m.term, anom, times) * m.coefficients
    end
    return share
end

"""
    split_pjm(total, m; zone_temp=nothing, calendar_year=nothing) -> DataFrame

Split PJM's load into `PJM_East` and `PJM_Rest`.

# Arguments
- `total`: a table with `time` (UTC) and `PJM`, in MW, from [`region_series`](@ref).
- `m`: `PJM_East`'s share, from [`load_share`](@ref) or [`fit_share`](@ref).
- `zone_temp`: temperatures of the neighbors' zones. Needed if the share depends on temperature, as the published ones
  do.
- `calendar_year`: the year whose days of the week and holidays are used. Give the same one as for `total`.

# Returns
A table with `time`, `PJM_East` and `PJM_Rest`, in MW. The two add up to `total`.

# Example
```julia
zones = NYLoadModel.read_zone_temperatures("data/T2_zones_historical_1980_2019.parquet")
total = NYLoadModel.region_series([NYLoadModel.load_model("data/PJM.network.json")], zones, 1994)
share = NYLoadModel.load_share("data/pjm_share.json")
NYLoadModel.split_pjm(total, share; zone_temp=zones, calendar_year=2019)
```
"""
function split_pjm(total::AbstractDataFrame, m::ShareModel; zone_temp=nothing, calendar_year=nothing)
    s = predict_share(m, total.time; zone_temp, calendar_year)
    east = total.PJM .* s
    return DataFrame("time" => total.time, "PJM_East" => east, "PJM_Rest" => total.PJM .- east)
end

"""
    save_share(path, m) -> String

Write `PJM_East`'s share to a JSON file, for [`load_share`](@ref). Returns `path`.

# Arguments
- `path`: the file to write.
- `m`: the share, from [`fit_share`](@ref).

# Example
```julia
share = NYLoadModel.load_share("data/pjm_share.json")
NYLoadModel.save_share("models/copy_of_share.json", share)
```
"""
function save_share(path::AbstractString, m::ShareModel)
    d = Dict("kind" => "pjm_share", "cells" => [[collect(m.cells[a, :, c]) for a in 1:12] for c in 1:3],
             "levels" => Dict(string(k) => v for (k, v) in m.levels), "year" => m.year, "timezone" => m.timezone,
             "holidays" => m.holidays, "term" => m.term, "cooling_base" => m.cooling_base,
             "coefficients" => m.coefficients,
             "climatology" => [[collect(m.climatology[a, :, v]) for a in 1:12] for v in axes(m.climatology, 3)],
             "info" => m.info,
             "day_types" => collect(DAY_TYPES), "saved" => string(today()), "julia_version" => string(VERSION))
    mkpath(dirname(abspath(path)))
    open(io -> JSON.json(io, d), path, "w")
    return path
end

"""
    load_share(path) -> ShareModel

Read `PJM_East`'s share of PJM's load from a JSON file, such as a release's `pjm_share.json`.

# Example
```julia
share = NYLoadModel.load_share("data/pjm_share.json")
share.year     # 2019, the year whose level of the share is used
```
"""
function load_share(path::AbstractString)
    d = JSON.parsefile(path)
    get(d, "kind", nothing) == "pjm_share" || throw(ArgumentError("$path is not a PJM share model"))
    cells = zeros(12, 24, 3)
    for c in 1:3, a in 1:12
        cells[a, :, c] = Float64.(d["cells"][c][a])
    end
    clim = zeros(12, 24, length(d["climatology"]))
    for (v, c) in enumerate(d["climatology"]), a in 1:12
        clim[a, :, v] = Float64.(c[a])
    end
    return ShareModel(cells, Dict(parse(Int, String(k)) => Float64(v) for (k, v) in d["levels"]), Int(d["year"]),
                      d["timezone"], d["holidays"], d["term"], Float64(d["cooling_base"]),
                      Float64.(d["coefficients"]), clim,
                      Dict{String, Any}(String(k) => v for (k, v) in d["info"]))
end
