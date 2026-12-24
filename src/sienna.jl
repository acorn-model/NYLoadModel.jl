# Write load in ACORN's formats.
#
# ACORN (src/FULL_SIMULATION.jl) builds each bus's load as
#     load_scaling[component] x participation_factor x zone series,
# reading <TIMESERIES_DIR>/load_<name>_<year>.csv (a datetime column on the 2019 calendar, then one column per zone in
# MW, 8,760 rows) and <RUN_DIR>/config/load/load_<name>_config.csv (it uses zone, bus_id and participation_factor).
# The electrification level of the building series is either built into them, with load_scaling 1.0 for them, or left
# to load_scaling, with the series written at full adoption (level 1).

const PREFIX = Dict("baseline" => "base", "resstock" => "res", "comstock" => "com", "ev" => "ev")

"""
    write_series(load, name, year, out_dir) -> String

Write one component's load for one weather year as `load_<name>_<year>.csv`, as ACORN reads it. Returns the path.

# Arguments
- `load`: a table with one column per zone, A to K, in MW, for the 8,760 hours of [`standard_hours`](@ref).
- `name`: `"baseline"`, `"resstock"`, `"comstock"` or `"ev"`.
- `year`: the weather year, for the file's name. The rows get the dates of 2019.
- `out_dir`: the folder.

# Example
```julia
hours = NYLoadModel.standard_hours(1994)
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
charging = NYLoadModel.predict(NYLoadModel.EVModel(), temperature; times=hours, calendar_year=2019)
NYLoadModel.write_series(charging, "ev", 1994, "data/series")
```
"""
function write_series(load::AbstractDataFrame, name::AbstractString, year::Integer, out_dir::AbstractString)
    haskey(PREFIX, name) || throw(ArgumentError("unknown component $(repr(name))"))
    df = to_sienna_index(select(load, ZONES))
    any(isnan, Matrix(df[!, ZONES])) && throw(ArgumentError("load_$(name)_$(year): missing values"))
    mkpath(out_dir)
    path = joinpath(out_dir, "load_$(name)_$(year).csv")
    CSV.write(path, df; dateformat="yyyy-mm-dd HH:MM:SS")
    return path
end

"""
    write_config(name, participation, out_dir; zone_energy=nothing) -> String

Write the table that spreads one component's load over buses, `load_<name>_config.csv`, as ACORN reads it. Returns the
path.

# Arguments
- `name`: `"baseline"`, `"resstock"`, `"comstock"` or `"ev"`.
- `participation`: a table with `zone`, `bus_id` and `participation_factor`, whose factors sum to 1 in each zone. See
  [`baseline_participation`](@ref) and [`sector_participation`](@ref).
- `out_dir`: the folder.
- `zone_energy`: each zone's annual energy in MWh, a `Dict`. It only fills two columns for information.

# Example
```julia
NYLoadModel.write_config("baseline", NYLoadModel.baseline_participation(), "data/load_config")
```
"""
function write_config(name::AbstractString, participation::AbstractDataFrame, out_dir::AbstractString;
                      zone_energy=nothing)
    p = sort(participation, ["zone", "bus_id"])
    sums = combine(groupby(p, "zone"), "participation_factor" => sum => "s")
    bad = sums.zone[abs.(sums.s .- 1) .>= 1e-9]
    isempty(bad) || throw(ArgumentError("participation factors do not sum to 1 in zones $bad"))
    total = [zone_energy === nothing ? missing : get(zone_energy, z, missing) for z in p.zone]
    load_col = name == "baseline" ? "load_MW" : "bus_load_MW"
    out = DataFrame("zone" => p.zone, "bus_id" => Int.(p.bus_id), load_col => p.participation_factor .* total,
                    "total_zonal" => total, "participation_factor" => p.participation_factor,
                    "Name" => ["$(PREFIX[name])_$(lpad(i, 2, '0'))" for i in 0:(nrow(p) - 1)])
    mkpath(out_dir)
    path = joinpath(out_dir, "load_$(name)_config.csv")
    CSV.write(path, out)
    return path
end
