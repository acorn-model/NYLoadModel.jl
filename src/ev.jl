# EV charging load: NREL's EVI-Pro Lite charging profiles as a function of temperature, scaled to each zone's fleet.
#
# A port of acorn-julia's EV model, notebook 04_EV_v2.ipynb, which corrected two errors of 04_EV.ipynb (the notebook
# calls them bugs): summing each hour's four 15-minute steps, and holding the load constant beyond -20 and 40 °C.
# In outline:
# - EVI-Pro Lite's daily-load-profile output for a fleet of 100,000 vehicles that drive 25 miles a day on average, at
#   -20, -10, 0, 10, 20, 30 and 40 °C: one weekday and one weekend day in 15-minute steps, by charging type (home
#   L1 and L2, work L1 and L2, public L2 and public DC fast). Each step's value is the mean load over the 15 minutes
#   starting at its time.
# - The hourly profile sums the six charging types at each step and averages the four steps of each hour.
# - One curve for each hour and day type (weekday, weekend), 48 in all: a natural cubic spline through the seven
#   temperatures, extended linearly below -20 °C and above 40 °C with the slope of the line through the two end
#   points on that side.
# - A zone's load in an hour is its curve at the zone's temperature, in kW per 100,000 vehicles, times the zone's
#   fleet over 100,000, in MW.
#
# EVI-Pro Lite's `temp_c` is "Degrees in Celsius for the day on which load profile shape is desired" (its API
# specification), so each profile is a whole day's shape at one daily temperature. The temperature at which each
# hour's curve is evaluated (`basis`) is one of:
# - `:trailing24` (the default): the mean of the hour and the 23 before it, a day's temperature that changes smoothly
#   from hour to hour. Overnight charging is assumed to replace the energy used in the previous day's driving, so the
#   day that sets an hour's charging is the 24 hours ending at it. Where the record has fewer than 23 earlier hours
#   (its first day), the mean is over the hours it has;
# - `:hourly`: the hour's own temperature, as in the notebook. The coldest overnight hours then fall below -20 °C,
#   where the curves are extrapolated;
# - `:local_day`: the mean of the local standard-time day that holds the hour, the same for all 24 hours. The load
#   then steps at midnight, standard time, when the day's mean temperature changes from one day to the next.
# Beyond -20 and 40 °C the curves are extended linearly (`extrapolation=:linear`, the default) or held at the end
# values (`extrapolation=:clamp`, as 04_EV did).
#
# EVI-Pro Lite's profiles come from drivers' travel, which follows the clock. The curves are evaluated at the hours
# and days of the week of New York's clocks, with daylight saving time, taken from ACORN's 2019 calendar by default,
# as the other components take day of week; the notebook took them from the UTC timestamps. Holidays count as the
# weekdays they fall on, as in the notebook.
#
# The packaged table `src/data/ev_profiles.csv` is the hourly profile from the 100,000-vehicle, 25-mile files, and
# `src/data/ev_fleet.csv` the zonal fleet of acorn-julia's model (`src/data/PROVENANCE.md` gives both sources).

const EV_TEMPERATURES = [-20.0, -10.0, 0.0, 10.0, 20.0, 30.0, 40.0]
const EV_PROFILE_FLEET = 100_000
const EV_PROFILE_DVMT = 25
const EV_DAY_TYPES = ("weekday", "weekend")
const EV_DAY_OFFSET = Hour(-5)       # New York standard time, whose days `:local_day` averages the temperature over
const EV_PROFILE_COLUMNS = ["datetime", "load_kW", "load_type", "is_week_day", "fleet_size", "mean_dvmt", "temp_c"]

"""The name of EVI-Pro Lite's profile file for a fleet, mean daily miles and temperature:
`<fleet_size>_<mean_dvmt>_<temp_c>_.csv`."""
ev_profile_name(fleet_size, mean_dvmt, temp_c) = "$(fleet_size)_$(mean_dvmt)_$(round(Int, temp_c))_.csv"

"""
    read_ev_profiles(dir; fleet_size=100_000, mean_dvmt=25, temperatures=[-20, -10, 0, 10, 20, 30, 40]) -> DataFrame

Read EVI-Pro Lite's charging profiles and average them to hours.

# Arguments
- `dir`: the folder with one file per temperature, named `<fleet_size>_<mean_dvmt>_<temperature>_.csv`.
- `fleet_size`: the number of vehicles in the files' names.
- `mean_dvmt`: the mean daily miles of a vehicle in the files' names.
- `temperatures`: the temperatures to read, in °C.

# Returns
A table with `hour` (0 to 23), `day_type`, `temp_c` and `load_kw` (the whole fleet's load, summed over the types of
charging), for [`ev_curves`](@ref).

# Example
```julia
profiles = NYLoadModel.read_ev_profiles("data/evi_pro_lite"; mean_dvmt=35)
curves = NYLoadModel.ev_curves(profiles)
```
"""
function read_ev_profiles(dir::AbstractString; fleet_size::Integer=EV_PROFILE_FLEET,
                          mean_dvmt::Integer=EV_PROFILE_DVMT, temperatures=EV_TEMPERATURES)
    out = DataFrame(hour=Int[], day_type=String[], temp_c=Float64[], load_kw=Float64[])
    for T in temperatures
        path = joinpath(dir, ev_profile_name(fleet_size, mean_dvmt, T))
        isfile(path) || throw(ArgumentError("no EVI-Pro Lite profile $path"))
        df = CSV.read(path, DataFrame; types=Dict(:datetime => String, :load_type => String))
        missing_cols = setdiff(EV_PROFILE_COLUMNS, names(df))
        isempty(missing_cols) || throw(ArgumentError("$path: no column $(join(missing_cols, ", "))"))
        (all(==(fleet_size), df.fleet_size) && all(==(mean_dvmt), df.mean_dvmt) && all(==(T), df.temp_c)) ||
            throw(ArgumentError("$path: fleet_size, mean_dvmt or temp_c differs from the file name"))
        any(ismissing, df.load_kW) && throw(ArgumentError("$path: missing loads"))
        stamps = DateTime.(df.datetime, dateformat"yyyy-mm-dd HH:MM:SS")
        length(unique(Date.(stamps))) == 1 || throw(ArgumentError("$path: the steps span more than one day"))
        df.step = hour.(stamps) .* 4 .+ minute.(stamps) .÷ 15
        all(m -> m % 15 == 0, minute.(stamps)) || throw(ArgumentError("$path: steps are not 15 minutes apart"))
        types = sort(unique(df.load_type))
        for g in groupby(df, ["is_week_day", "load_type"])
            sort(g.step) == 0:95 || throw(ArgumentError("$path: $(g.load_type[1]) does not have the 96 steps of a day"))
        end
        sort(unique(df.is_week_day)) == [false, true] || throw(ArgumentError("$path: not one weekday and one weekend"))
        steps = combine(groupby(df, ["is_week_day", "step"]), "load_kW" => sum => "kw", nrow => "n")
        all(==(length(types)), steps.n) || throw(ArgumentError("$path: charging types differ between steps"))
        steps.hour = steps.step .÷ 4
        hourly = combine(groupby(steps, ["is_week_day", "hour"]), "kw" => mean => "kw")
        for r in eachrow(hourly)
            push!(out, (r.hour, r.is_week_day ? "weekday" : "weekend", Float64(T), r.kw))
        end
    end
    return sort!(out, ["day_type", "hour", "temp_c"])
end

"""The packaged hourly profile, `src/data/ev_profiles.csv` (kW per 100,000 vehicles, 25 miles a day)."""
ev_profiles() = CSV.read(joinpath(DATA_DIR, "ev_profiles.csv"), DataFrame; types=Dict(:day_type => String))

"""
    write_ev_profiles(path, table)

Write an hourly profile (`read_ev_profiles`) as CSV, with loads rounded to 1e-6 kW. Returns the path.
"""
function write_ev_profiles(path::AbstractString, table::AbstractDataFrame)
    out = select(table, "hour", "day_type", "temp_c" => ByRow(t -> round(Int, t)) => "temp_c",
                 "load_kw" => ByRow(x -> round(x; digits=6)) => "load_kw")
    mkpath(dirname(abspath(path)))
    CSV.write(path, out)
    return path
end

"""
    ev_fleet() -> Dict{String, Float64}

Give the package's fleet: the number of light-duty vehicles in each zone, 3,000,000 in all.

# Example
```julia
NYLoadModel.ev_fleet()["J"]     # the vehicles in New York City
```
"""
function ev_fleet()
    t = CSV.read(joinpath(DATA_DIR, "ev_fleet.csv"), DataFrame; types=Dict(:zone => String))
    return Dict(zip(t.zone, Float64.(t.vehicles)))
end

"""
    scale_fleet(fleet, vehicles) -> Dict{String, Float64}

Change the total number of vehicles and keep each zone's share.

# Arguments
- `fleet`: a `Dict` from zone to vehicles, such as [`ev_fleet`](@ref)'s.
- `vehicles`: the new total.

# Example
```julia
fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), 1_000_000)
sum(values(fleet))     # one million
```
"""
function scale_fleet(fleet::AbstractDict, vehicles::Real)
    total = sum(values(fleet))
    total > 0 || throw(ArgumentError("the fleet has no vehicles"))
    return Dict(z => v * vehicles / total for (z, v) in fleet)
end

"""
    natural_spline(x, y)

The second derivatives at the knots `x` (increasing) of the natural cubic spline through `y`: zero at both ends,
and the spline's first and second derivatives continuous at the inner knots.
"""
function natural_spline(x::AbstractVector{<:Real}, y::AbstractVector{<:Real})
    n = length(x)
    (n == length(y) && n >= 3) || throw(ArgumentError("a natural spline needs as many values as knots, and three"))
    all(>(0), diff(x)) || throw(ArgumentError("the knots must increase"))
    h = diff(Float64.(x))
    d = [2 * (h[i - 1] + h[i]) for i in 2:(n - 1)]
    rhs = [6 * ((y[i + 1] - y[i]) / h[i] - (y[i] - y[i - 1]) / h[i - 1]) for i in 2:(n - 1)]
    inner = n == 3 ? rhs ./ d : SymTridiagonal(d, h[2:(n - 2)]) \ rhs
    return [0.0; inner; 0.0]
end

"""The value at `t` of the cubic spline with knots `x`, values `y` and second derivatives `m` (`natural_spline`),
for `x[1] <= t <= x[end]`."""
function spline_value(x, y, m, t)
    i = clamp(searchsortedlast(x, t), 1, length(x) - 1)
    h = x[i + 1] - x[i]
    a, b = x[i + 1] - t, t - x[i]
    return (m[i] * a^3 + m[i + 1] * b^3) / (6h) + (y[i] / h - m[i] * h / 6) * a + (y[i + 1] / h - m[i + 1] * h / 6) * b
end

"""
    EVCurves

One charging curve for each hour (0-23, New York clock time) and day type: kW per 100,000 vehicles as a function of
temperature (°C). `ev_curves` builds them from an hourly profile; `ev_curve` evaluates one.
"""
struct EVCurves
    temperatures::Vector{Float64}
    load::Array{Float64, 3}          # temperature x hour x day type (weekday, weekend), kW per 100,000 vehicles
    second::Array{Float64, 3}        # the splines' second derivatives at the temperatures
end

"""
    ev_curves(table=ev_profiles(); fleet_size=100_000) -> EVCurves

Make the charging curves: for each hour and type of day, the load of 100,000 vehicles as a smooth function of
temperature.

# Arguments
- `table`: a table with the columns `hour` (0 to 23), `day_type` (`"weekday"` or `"weekend"`), `temp_c` (°C) and
  `load_kw`, such as [`read_ev_profiles`](@ref)'s. By default, the package's profiles for 25 miles a day.
- `fleet_size`: the number of vehicles that `load_kw` stands for.

# Example
```julia
curves = NYLoadModel.ev_curves()
NYLoadModel.ev_curve(curves, 18, true, 0.0)     # kW of 100,000 vehicles at 18:00 on a weekday at 0 °C
```
"""
function ev_curves(table::AbstractDataFrame=ev_profiles(); fleet_size::Real=EV_PROFILE_FLEET)
    temps = sort(unique(Float64.(table.temp_c)))
    length(temps) >= 3 || throw(ArgumentError("the profile needs at least three temperatures"))
    load = fill(NaN, length(temps), 24, 2)
    for r in eachrow(table)
        k = findfirst(==(r.day_type), EV_DAY_TYPES)
        k === nothing && throw(ArgumentError("unknown day type $(repr(r.day_type))"))
        0 <= r.hour <= 23 || throw(ArgumentError("hour $(r.hour) is not in 0-23"))
        load[searchsortedfirst(temps, r.temp_c), r.hour + 1, k] = r.load_kw * EV_PROFILE_FLEET / fleet_size
    end
    any(isnan, load) && throw(ArgumentError("the profile lacks some hour, day type and temperature"))
    nrow(table) == length(load) || throw(ArgumentError("the profile repeats an hour, day type and temperature"))
    second = similar(load)
    for h in 1:24, k in 1:2
        second[:, h, k] = natural_spline(temps, view(load, :, h, k))
    end
    return EVCurves(temps, load, second)
end

const EV_BASES = (:trailing24, :hourly, :local_day)
const EV_EXTRAPOLATIONS = (:linear, :clamp)

"""
    ev_curve(c, hour, weekday, temp; extrapolation=:linear) -> Float64

Give the charging load of 100,000 vehicles, in kW.

# Arguments
- `c`: the curves, from [`ev_curves`](@ref).
- `hour`: the hour of the day on New York's clocks, 0 to 23.
- `weekday`: `true` for a weekday, `false` for a weekend day.
- `temp`: the temperature in °C.
- `extrapolation`: beyond the profiles' temperatures (-20 to 40 °C), `:linear` continues each curve in a straight line,
  and `:clamp` holds its end value.

# Example
```julia
curves = NYLoadModel.ev_curves()
NYLoadModel.ev_curve(curves, 18, true, -10.0) > NYLoadModel.ev_curve(curves, 18, true, 20.0)     # true
```
"""
function ev_curve(c::EVCurves, hour::Integer, weekday::Bool, temp::Real; extrapolation::Symbol=:linear)
    extrapolation in EV_EXTRAPOLATIONS || throw(ArgumentError("extrapolation is :linear or :clamp"))
    x, k = c.temperatures, weekday ? 1 : 2
    y = view(c.load, :, hour + 1, k)
    extrapolation == :clamp && (temp = clamp(temp, x[1], x[end]))
    if temp < x[1]
        return y[1] + (y[2] - y[1]) / (x[2] - x[1]) * (temp - x[1])
    elseif temp > x[end]
        return y[end] + (y[end] - y[end - 1]) / (x[end] - x[end - 1]) * (temp - x[end])
    end
    return spline_value(x, y, view(c.second, :, hour + 1, k), temp)
end

"""
    EVModel(curves=ev_curves(), fleet=ev_fleet(); basis=:trailing24, extrapolation=:linear)

The model of electric vehicle charging, for [`predict`](@ref) and [`build`](@ref).

# Arguments
- `curves`: the charging curves, from [`ev_curves`](@ref).
- `fleet`: a `Dict` from zone to number of vehicles. The default has 3,000,000 vehicles in all.
- `basis`: the temperature that sets each hour's charging: `:trailing24` (the mean of the hour and the 23 before it),
  `:hourly` (the hour's own) or `:local_day` (the mean of its day in Eastern Standard Time).
- `extrapolation`: beyond -20 and 40 °C, `:linear` or `:clamp`, as in [`ev_curve`](@ref).

# Example
```julia
fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), 1_000_000)
cars = NYLoadModel.EVModel(NYLoadModel.ev_curves(), fleet)
```
"""
struct EVModel
    curves::EVCurves
    fleet::Dict{String, Float64}
    basis::Symbol
    extrapolation::Symbol
    function EVModel(curves::EVCurves, fleet::AbstractDict, basis::Symbol, extrapolation::Symbol)
        basis in EV_BASES || throw(ArgumentError("basis is one of $EV_BASES, not $(repr(basis))"))
        extrapolation in EV_EXTRAPOLATIONS ||
            throw(ArgumentError("extrapolation is :linear or :clamp, not $(repr(extrapolation))"))
        all(>=(0), values(fleet)) || throw(ArgumentError("a zone has a negative fleet"))
        return new(curves, Dict{String, Float64}(String(z) => Float64(v) for (z, v) in fleet), basis, extrapolation)
    end
end
EVModel(curves::EVCurves=ev_curves(), fleet::AbstractDict=ev_fleet(); basis::Symbol=:trailing24,
        extrapolation::Symbol=:linear) = EVModel(curves, fleet, basis, extrapolation)

"""
    ev_hours(times; calendar_year=nothing)

The hour on New York's clocks (0-23) and whether it is a weekday, for each UTC hour of `times`. With `calendar_year`,
both are taken from the same position in that year (`same_position`), as are the dates on which the clocks change, and
`times` must be one standard year.
"""
function ev_hours(times::AbstractVector{DateTime}; calendar_year=nothing)
    cal = calendar_year === nothing ? times : same_position(times, calendar_year)
    local_ = local_time.(cal, Ref(TimeZone(NY_TZ)))
    return hour.(local_), dayofweek.(local_) .<= 5
end

"""
    trailing_mean(temp, times; zones=ZONES, hours=24)

For each UTC hour of `times`, each zone's mean temperature over that hour and the `hours - 1` before it, from the
rows of `temp` in that window (fewer at the start of the record, and NaN values skipped). Returns `time` and one
column per zone.
"""
function trailing_mean(temp::AbstractDataFrame, times::AbstractVector{DateTime}; zones=ZONES, hours::Integer=24)
    pos = Dict(t => i for (i, t) in enumerate(temp.time))
    X = Matrix{Float64}(temp[!, zones])
    out = DataFrame("time" => collect(times))
    M = fill(NaN, length(times), length(zones))
    for (i, u) in enumerate(times)
        rows = [r for r in (get(pos, u - Hour(k), 0) for k in 0:(hours - 1)) if r > 0]
        for j in eachindex(zones)
            M[i, j] = nanmean(X[r, j] for r in rows)
        end
    end
    for (j, z) in enumerate(zones)
        out[!, z] = M[:, j]
    end
    return out
end

"""
    local_day_mean(temp, times; zones=ZONES)

For each UTC hour of `times`, each zone's mean temperature over the local standard-time day (UTC-5) that contains
it, from the hours of `temp` in that day; `times` must all be in `temp`. The first and last days of a record that
starts or ends inside a local day are averaged over the hours it has. Returns `time` and one column per zone.
"""
function local_day_mean(temp::AbstractDataFrame, times::AbstractVector{DateTime}; zones=ZONES)
    lo, hi = minimum(times) - Day(1), maximum(times) + Day(1)
    rows = (temp.time .>= lo) .& (temp.time .<= hi)
    days = Date.(temp.time[rows] .+ EV_DAY_OFFSET)
    sums = Dict{Date, Vector{Float64}}()
    counts = Dict{Date, Vector{Int}}()
    X = Matrix{Float64}(temp[rows, zones])
    for (i, d) in enumerate(days)
        s, n = get!(() -> zeros(length(zones)), sums, d), get!(() -> zeros(Int, length(zones)), counts, d)
        for j in eachindex(zones)
            isnan(X[i, j]) || (s[j] += X[i, j]; n[j] += 1)
        end
    end
    out = DataFrame("time" => collect(times))
    tdays = Date.(times .+ EV_DAY_OFFSET)
    for (j, z) in enumerate(zones)
        out[!, z] = [haskey(sums, d) && counts[d][j] > 0 ? sums[d][j] / counts[d][j] : NaN for d in tdays]
    end
    return out
end

"""
    predict(m::EVModel, temp; times=nothing, calendar_year=nothing)

The charging load: each zone's curve at its temperature (`m.basis`), times its fleet over 100,000 and divided by
1,000. Hours and days of the week are those of New York's clocks, with daylight saving time.
"""
function predict(m::EVModel, temp::AbstractDataFrame; times=nothing, calendar_year=nothing)
    times = times === nothing ? collect(temp.time) : collect(times)
    zones = [z for z in ZONES if haskey(m.fleet, z)]
    hourly = at_times(select(temp, "time", zones), times)
    any(isnan, Matrix{Float64}(hourly[!, zones])) &&
        throw(ArgumentError("missing temperature for some of the requested hours"))
    T = m.basis == :hourly ? hourly : m.basis == :trailing24 ? trailing_mean(temp, times; zones) :
        local_day_mean(temp, times; zones)
    hours, weekday = ev_hours(times; calendar_year)
    out = DataFrame("time" => times)
    for z in zones
        scale = m.fleet[z] / EV_PROFILE_FLEET / 1000
        out[!, z] = [ev_curve(m.curves, hours[i], weekday[i], T[i, z]; m.extrapolation) * scale
                     for i in eachindex(times)]
    end
    return out
end
