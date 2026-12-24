# The electrification level: how much of the full-adoption building load a scenario takes, by sector and zone.
#
# A level of 1 means every building in the NYISO region has the upgrade package. The level for a model year is set by
# the scenario: a faster pace of electrification is a higher level reached by that year. Levels can be one number per
# sector or one per zone, and `calibrate_levels` derives them from target annual increments. The EFS electrification
# scenarios use 2012 weather, so calibrate to them in the 2012 weather year.
#
# Levels are a Dict from zone to level; full-adoption load is a table with `time` and one column per zone.

"""
    statewide(level, zones=ZONES) -> Dict{String, Float64}

Give every zone the same level, for [`apply_levels`](@ref) and [`build`](@ref).

# Example
```julia
NYLoadModel.statewide(0.4)["J"]     # 0.4
```
"""
statewide(level::Real, zones=ZONES) = Dict(z => Float64(level) for z in zones)

zone_columns(df) = [c for c in names(df) if c != "time"]

"""
    calibrate_levels(full_adoption, target_twh) -> Dict{String, Float64}

Find the levels at which a component adds a given energy.

# Arguments
- `full_adoption`: one year of load at full adoption, in MW, from [`predict`](@ref).
- `target_twh`: the energy to add in that year, in TWh. A number gives every zone the same level. A `Dict` by zone gives
  each zone its own, and a zone that is not in it gets 0.

A level can come out above 1, which is more than full adoption.

# Example
```julia
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
homes = NYLoadModel.load_model("data/resstock_up01.network.json")
full = NYLoadModel.predict(homes, temperature; times=NYLoadModel.standard_hours(2012), calendar_year=2019)
NYLoadModel.calibrate_levels(full, 12)["J"]     # the level that adds 12 TWh in the weather of 2012
```
"""
function calibrate_levels(full_adoption::AbstractDataFrame, target_twh)
    zones = zone_columns(full_adoption)
    energy = Dict(z => sum(full_adoption[!, z]) / 1e6 for z in zones)     # MWh -> TWh
    if target_twh isa Real
        total = sum(values(energy))
        total > 0 || throw(ArgumentError("full-adoption energy is not positive"))
        return statewide(target_twh / total, zones)
    end
    target = Dict(z => Float64(get(target_twh, z, 0.0)) for z in zones)
    bad = [z for z in zones if target[z] > 0 && energy[z] <= 0]
    isempty(bad) || throw(ArgumentError("zones $bad have a target but no full-adoption energy"))
    return Dict(z => energy[z] > 0 ? target[z] / energy[z] : 0.0 for z in zones)
end

"""
    apply_levels(full_adoption, levels) -> DataFrame

Multiply each zone's load by the zone's level.

# Arguments
- `full_adoption`: a table with `time` and one column per zone, in MW, from [`predict`](@ref).
- `levels`: each zone's level, a `Dict`. A zone that is not in it gets no load.

# Example
```julia
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
homes = NYLoadModel.load_model("data/resstock_up01.network.json")
full = NYLoadModel.predict(homes, temperature; times=NYLoadModel.standard_hours(1994))
some = NYLoadModel.apply_levels(full, NYLoadModel.statewide(0.4))
```
"""
function apply_levels(full_adoption::AbstractDataFrame, levels::AbstractDict)
    out = copy(full_adoption)
    for z in zone_columns(out)
        out[!, z] = out[!, z] .* get(levels, z, 0.0)
    end
    return out
end

# ACORN's `load_scaling` levels for its four load components, set three ways:
# - `target_levels`: from a target load series in one weather year, such as a planning model's demand. The levels make
#   the annual energy equal the target's, with the electrification split by end use as in an EFS scenario.
# - `scenario_levels` with `RelativeToEFS`: a multiple of what an EFS scenario adds by a model year.
# - `scenario_levels` with `Adoption`: a level given directly.
# The keys are ACORN's: base (the baseline network at its level of 1), res, com and ev. At a level of 1, res and com
# are at full adoption and ev is the fleet that its series was built for.

const LEVEL_KEYS = ("base", "res", "com", "ev")

"""
    RelativeToEFS(factor)

A level for [`scenario_levels`](@ref): `factor` times the energy that a scenario of the Electrification Futures Study
(EFS) adds from 2018 to its model year.

# Example
```julia
NYLoadModel.RelativeToEFS(2)     # twice what EFS adds
```
"""
struct RelativeToEFS
    factor::Float64
end

"""
    Adoption(fraction)

A level for [`scenario_levels`](@ref), given directly. For homes and commercial buildings it is the share of full
adoption, from 0 to 1. For electric vehicles it is a multiple of the series' fleet, 0 or more.

# Example
```julia
NYLoadModel.Adoption(0.4)     # 40% of full adoption
```
"""
struct Adoption
    fraction::Float64
    function Adoption(fraction::Real)
        fraction >= 0 || throw(ArgumentError("a level given directly must be 0 or more, not $fraction"))
        return new(Float64(fraction))
    end
end

"""The electrification components whose level is a share of full adoption, and so at most 1 (at 1, every building
that can take the upgrade has it). The ev level, a multiple of the fleet the EV series is for, has no upper limit."""
const CAPPED = ("res", "com")

"""
    full_adoption_series(temp, weather_year; baseline=nothing, resstock=nothing, comstock=nothing, ev=nothing,
                         calendar_year=2019) -> Dict{String, Vector{Float64}}

Compute New York's hourly load of each component at a level of 1, for [`scenario_levels`](@ref) and
[`target_levels`](@ref).

# Arguments
- `temp`: hourly temperature by zone, from [`read_zonal_temperature`](@ref).
- `weather_year`: the weather year, 2012 for levels relative to EFS.
- `baseline`, `resstock`, `comstock`: the networks, from [`load_model`](@ref).
- `ev`: the charging load, as a vector or as a table with one column per zone, in MW.
- `calendar_year`: the year whose days of the week and holidays are used.

# Returns
Each component's load summed over the zones, in MW, with the keys `"base"`, `"res"`, `"com"` and `"ev"`.

# Example
```julia
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
full = NYLoadModel.full_adoption_series(temperature, 2012;
                                        baseline=NYLoadModel.load_model("data/baseline.network.json"),
                                        resstock=NYLoadModel.load_model("data/resstock_up01.network.json"))
maximum(full["res"])     # the highest hour of the heat pumps' load, in MW
```
"""
function full_adoption_series(temp::AbstractDataFrame, weather_year::Integer; baseline=nothing, resstock=nothing,
                              comstock=nothing, ev=nothing, calendar_year=SIENNA_YEAR)
    has_full_year(temp, weather_year) ||
        throw(ArgumentError("the temperature record does not cover all of $weather_year"))
    times = standard_hours(weather_year)
    statewide(load) = vec(sum(Matrix{Float64}(load[!, ZONES]); dims=2))
    out = Dict{String, Vector{Float64}}()
    baseline === nothing || (out["base"] = statewide(predict(baseline, temp; times, calendar_year)))
    resstock === nothing || (out["res"] = statewide(predict(resstock, temp; times, calendar_year)))
    comstock === nothing || (out["com"] = statewide(predict(comstock, temp; times, calendar_year)))
    ev === nothing || (out["ev"] = ev isa AbstractVector ? Float64.(ev) :
                                   vec(sum(Matrix{Float64}(ev[!, [c for c in ZONES if c in names(ev)]]); dims=2)))
    return out
end

"""Annual energy (TWh) of an hourly series, scaled to 8,760 hours so that a leap year's 8,784 compare evenly."""
annual_twh(x::AbstractVector) = sum(x) / length(x) * 8760 / 1e6

function need(full, keys...)
    missing_ = [k for k in keys if !haskey(full, k)]
    isempty(missing_) || throw(ArgumentError("no full-adoption series for $(join(missing_, ", "))"))
end

"""The level at which a component has energy `twh`, given its energy `full_twh` at a level of 1, and the energy
above `full_twh`, which goes to the baseline. With `cap=true` (the default) the level is at most 1; with `cap=false` it
has no upper limit and the excess is 0."""
function capped_level(twh, full_twh; cap::Bool=true)
    full_twh > 0 || throw(ArgumentError("full-adoption energy is not positive"))
    level = max(twh, 0.0) / full_twh
    return !cap || level <= 1 ? (level, 0.0) : (1.0, twh - full_twh)
end

"""
    target_levels(target, full, growth; fixed_twh=Dict()) -> NamedTuple

Find the levels that make New York's annual energy equal that of a target load.

EFS sets how the target's energy is split. First, EFS's total for its model year is scaled to the target's energy. Each
electrification component then gets the scaled energy that EFS adds in its end uses. The baseline gets the rest. The
levels of homes and commercial buildings stop at 1, and the energy above goes to the baseline.

# Arguments
- `target`: New York's hourly load in MW, in the same weather year as `full`.
- `full`: all four components at a level of 1, from [`full_adoption_series`](@ref).
- `growth`: what EFS adds, from [`efs_growth`](@ref).
- `fixed_twh`: the energy in TWh of any of `"res"`, `"com"` and `"ev"`, for a target that doesn't take them from EFS.
  The others share the rest as in EFS.

# Returns
- `levels`: a `Dict` with the keys `"base"`, `"res"`, `"com"` and `"ev"`.
- `table`: each component's level, energy (TWh), peak (MW) and scaled EFS energy.
- `scale`: the factor on EFS's energy.
- `excess_twh`: the energy above full adoption, in TWh.

# Example
```julia
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
hours = NYLoadModel.standard_hours(2012)
charging = NYLoadModel.predict(NYLoadModel.EVModel(), temperature; times=hours, calendar_year=2019)
full = NYLoadModel.full_adoption_series(temperature, 2012; ev=charging,
                                        baseline=NYLoadModel.load_model("data/baseline.network.json"),
                                        resstock=NYLoadModel.load_model("data/resstock_up01.network.json"),
                                        comstock=NYLoadModel.load_model("data/comstock_up01_08.network.json"))
growth = NYLoadModel.efs_growth(NYLoadModel.read_efs("data/efs/efs_high_moderate_ny.csv"), 2040)
target = 1.3 .* full["base"]     # stands for your own hourly load
NYLoadModel.target_levels(target, full, growth).levels
```
"""
function target_levels(target::AbstractVector, full::AbstractDict, growth;
                       fixed_twh::AbstractDict=Dict{String, Float64}())
    need(full, LEVEL_KEYS...)
    bad = setdiff(keys(fixed_twh), ("res", "com", "ev"))
    isempty(bad) || throw(ArgumentError("only res, com and ev can have a fixed energy, not $(join(bad, ", "))"))
    all(>=(0), values(fixed_twh)) || throw(ArgumentError("a fixed energy must be 0 or more"))
    target_twh = annual_twh(target)
    fixed_total = sum(values(fixed_twh); init=0.0)
    fixed_total < target_twh ||
        throw(ArgumentError("the fixed energies ($(round(fixed_total; digits=2)) TWh) are not below the target's"))
    scale = (target_twh - fixed_total) / (growth.total - sum((growth.increase[c] for c in keys(fixed_twh)); init=0.0))
    levels, excess = Dict{String, Float64}(), 0.0
    for c in ("res", "com", "ev")
        twh = haskey(fixed_twh, c) ? Float64(fixed_twh[c]) : scale * growth.increase[c]
        levels[c], extra = capped_level(twh, annual_twh(full[c]); cap=c in CAPPED)
        excess += extra
    end
    rest = target_twh - sum(levels[c] * annual_twh(full[c]) for c in ("res", "com", "ev"))
    levels["base"] = rest / annual_twh(full["base"])
    table = level_table(levels, full, growth, scale; fixed=keys(fixed_twh))
    push!(table, ("target", missing, target_twh, maximum(target), missing))
    return (levels=levels, table=table, scale=scale, excess_twh=excess)
end

"""
    scenario_levels(; res, com, ev, base=nothing, full=nothing, growth=nothing, scale=nothing) -> NamedTuple

Set the level of each component, directly or relative to EFS.

# Arguments
- `res`, `com`, `ev`: the levels of homes, commercial buildings and electric vehicles, each an [`Adoption`](@ref) or a
  [`RelativeToEFS`](@ref).
- `base`: the baseline's level, a number. By default it follows EFS's growth in all other end uses if `growth` is given,
  and is 1 otherwise.
- `full`: the components at a level of 1 in the weather of 2012, from [`full_adoption_series`](@ref). Needed for any
  level relative to EFS.
- `growth`: what EFS adds, from [`efs_growth`](@ref). Needed for any level relative to EFS.
- `scale`: a factor on EFS's energy. By default it makes EFS's total for 2018 equal the baseline's energy.

A level relative to EFS stops at 1 for homes and commercial buildings. The energy above goes to the baseline, unless you
set `base`.

# Returns
The same as [`target_levels`](@ref). `table` is `nothing` without `full`.

# Example
```julia
levels = NYLoadModel.scenario_levels(res=NYLoadModel.Adoption(0.4), com=NYLoadModel.Adoption(0.25),
                                     ev=NYLoadModel.Adoption(0.6)).levels
levels["res"]     # 0.4
```
"""
function scenario_levels(; res, com, ev, base=nothing, full=nothing, growth=nothing, scale=nothing)
    specs = Dict("res" => res, "com" => com, "ev" => ev)
    uses_efs = any(s -> s isa RelativeToEFS, values(specs)) || (base === nothing && growth !== nothing)
    if uses_efs
        growth === nothing && throw(ArgumentError("a level relative to EFS needs EFS's growth (`growth`)"))
        full === nothing && throw(ArgumentError("a level relative to EFS needs the full-adoption series (`full`)"))
        need(full, "base", [c for (c, s) in specs if s isa RelativeToEFS]...)
        scale === nothing && (scale = annual_twh(full["base"]) / growth.base_total)
    end
    levels, excess = Dict{String, Float64}(), 0.0
    for (c, s) in specs
        if s isa Adoption
            c in CAPPED && s.fraction > 1 &&
                throw(ArgumentError("$c: a level given directly must be at most 1 (100%), not $(s.fraction)"))
            levels[c] = s.fraction
        elseif s isa RelativeToEFS
            levels[c], extra = capped_level(s.factor * scale * growth.increase[c], annual_twh(full[c]);
                                            cap=c in CAPPED)
            excess += extra
        else
            throw(ArgumentError("$c: give an Adoption or a RelativeToEFS, not $(repr(s))"))
        end
    end
    levels["base"] = if base !== nothing
        Float64(base)
    elseif growth === nothing
        1.0
    else
        (scale * (growth.total - sum(values(growth.increase))) + excess) / annual_twh(full["base"])
    end
    full === nothing && return (levels=levels, table=nothing, scale=scale, excess_twh=excess)
    return (levels=levels, table=level_table(levels, full, growth, scale), scale=scale, excess_twh=excess)
end

"""Each component's level, energy (TWh) and peak (MW) at that level, and the EFS increase (TWh, rescaled) it stands
for (missing for a component whose energy is fixed); then the total."""
function level_table(levels, full, growth, scale; fixed=())
    t = DataFrame(component=String[], level=Union{Missing, Float64}[], twh=Float64[], peak_mw=Float64[],
                  efs_increase_twh=Union{Missing, Float64}[])
    total = zeros(length(first(values(full))))
    for c in LEVEL_KEYS
        haskey(full, c) || continue
        x = levels[c] .* full[c]
        total .+= x
        inc = growth === nothing || c == "base" || c in fixed ? missing : scale * growth.increase[c]
        push!(t, (c, levels[c], annual_twh(x), maximum(x), inc))
    end
    push!(t, ("total", missing, annual_twh(total), maximum(total), missing))
    return t
end

"""
    write_levels_json(path, levels) -> String

Write levels to a JSON file in the form of ACORN's `load_scaling`, rounded to four digits. Returns `path`.

# Arguments
- `path`: the file to write.
- `levels`: a `Dict` with the keys `"base"`, `"res"`, `"com"` and `"ev"`, from [`scenario_levels`](@ref) or
  [`target_levels`](@ref).

# Example
```julia
levels = Dict("base" => 1.0, "res" => 0.4, "com" => 0.25, "ev" => 0.6)
NYLoadModel.write_levels_json("data/levels.json", levels)
```
"""
function write_levels_json(path::AbstractString, levels::AbstractDict)
    mkpath(dirname(abspath(path)))
    open(path, "w") do f
        JSON.json(f, Dict(k => round(levels[k]; digits=4) for k in LEVEL_KEYS if haskey(levels, k)); pretty=true)
        println(f)
    end
    return path
end
