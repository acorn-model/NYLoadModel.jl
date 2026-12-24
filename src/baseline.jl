# Baseline load: electricity use by zone as a function of weather and calendar, before the added electrification that
# the building networks model.
#
# One network predicts all of a region's zones at once (NYISO's 11 by default) from:
# - hour and day of year (UTC);
# - each zone's temperature and its mean over the previous 24 hours;
# - day of week in the region's local time (one-hot) and a holiday flag (New York time and the US federal calendar by
#   default; see timefeatures.jl);
# - calendar year, which absorbs trends in load over the training years.
#
# It uses no lagged load, so a weather year is predicted hour by hour with no recursion. (acorn-julia's network takes
# the previous two days' mean load as inputs and feeds its own predictions back in simulation; in a 2016 test that
# recursion lost the weekly cycle and, in two of six networks with day of week, grew without bound.)
#
# In simulation the year input is fixed (by default at the last training year), so every weather year is predicted at
# that year's load level.

baseline_feature_names(zones=ZONES) = ["hour"; "day_of_year"; "T2C_" .* zones; "T24_" .* zones; DOW_COLUMNS;
                                       "holiday"; "year"]

"""
    baseline_features(temp; times=nothing, year=:actual, calendar_year=nothing, zones=ZONES, timezone=NY_TZ,
                      holidays="US")

Inputs for the hours `times` (default: every hour of `temp`), after a `time` column.

`temp` is hourly zonal temperature (UTC). Pass the whole record, not only `times`, so that the first hours of a year
get the previous day's temperatures. `year` is `:actual` for each hour's own year, or a number to fix it. If
`calendar_year` is given, day of week, holidays, hour and day of year are taken from the same position in that year
(see `same_position`), and `times` must be one standard year. `timezone` and `holidays` are the time zone in which day
of week and holidays are taken, and the holiday calendar.
"""
function baseline_features(temp::AbstractDataFrame; times=nothing, year=:actual, calendar_year=nothing, zones=ZONES,
                           timezone::AbstractString=NY_TZ, holidays::AbstractString="US")
    times = times === nothing ? collect(temp.time) : collect(times)
    tin = temperature_inputs(lookback_rows(temp, times); zones)
    X = at_times(tin, times)
    cal_times = calendar_year === nothing ? times : same_position(times, calendar_year)
    cal = calendar_features(cal_times; timezone, holidays)
    out = hcat(DataFrame("time" => times), select(cal, Not("time")), select(X, Not("time")))
    out.year = year === :actual ? Float64.(Dates.year.(times)) : fill(Float64(year), length(times))
    return out
end

"""
    BaselineModel

A trained network for New York's baseline, or for the total load of one neighbor. [`load_model`](@ref) reads one, and
[`fit_baseline`](@ref) and [`fit_region`](@ref) train one.

Its fields are `zones` (the zones or the region it predicts), `ensemble` (the networks), `train_years`, and `timezone`
and `holidays` (where the day of the week and the holidays are taken).
"""
struct BaselineModel
    zones::Vector{String}
    ensemble::Ensemble
    train_years::Vector{Int}
    timezone::String
    holidays::String
end

default_year(m::BaselineModel) = maximum(m.train_years)

"""
    predict(m, temp; times=nothing, calendar_year=nothing) -> DataFrame
    predict(m::BaselineModel, temp; times=nothing, year=nothing, calendar_year=nothing) -> DataFrame

Predict hourly load from temperature with any of the models: a [`BaselineModel`](@ref), a [`SectorModel`](@ref) or an
[`EVModel`](@ref).

# Arguments
- `m`: the model.
- `temp`: hourly temperature by zone, in °C, from [`read_zonal_temperature`](@ref). Pass the whole record, so that the
  first hours have the temperatures of the day before. For a neighbor, it is a table with one column named by the
  region.
- `times`: the hours to predict, in UTC. By default, every hour of `temp`.
- `calendar_year`: take the days of the week and the holidays from this year. `times` must then be the hours of one
  year from [`standard_hours`](@ref). ACORN's series use 2019. By default, each hour's own date counts.
- `year`: for a `BaselineModel`, the year that sets the level of demand. By default it is the last training year. A
  number sets another year, and `:actual` takes each hour's own, for a comparison with observed load.

# Returns
A table with `time` (UTC) and one column per zone, in MW:
- for a `BaselineModel`, the load of each zone or of the region;
- for a `SectorModel`, the load that heat pumps add if every building that can take them has them;
- for an `EVModel`, the charging of the model's fleet.

It stops with an error if a temperature is missing.

# Example
```julia
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
baseline = NYLoadModel.load_model("data/baseline.network.json")
load = NYLoadModel.predict(baseline, temperature; times=NYLoadModel.standard_hours(1994), calendar_year=2019)
maximum(load.J)     # New York City's highest hour, in MW
```
"""
function predict(m::BaselineModel, temp::AbstractDataFrame; times=nothing, year=nothing, calendar_year=nothing)
    y = year === nothing ? default_year(m) : year
    X = baseline_features(temp; times, year=y, calendar_year, zones=m.zones, timezone=m.timezone,
                          holidays=m.holidays)
    any(isnan, Matrix(select(X, Not("time")))) &&
        throw(ArgumentError("missing temperature for some of the requested hours"))
    return hcat(DataFrame("time" => X.time), predict(m.ensemble, X))
end
