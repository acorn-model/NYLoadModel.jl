# NREL's Electrification Futures Study (EFS) load profiles: hourly load by state, sector and subsector in 2012 weather,
# for 2018 and the model years 2020, 2024, 2030, 2040 and 2050. There are nine scenarios, one for each pair of an
# electrification level (Reference, Medium, High) and a pace of technology advancement (Slow, Moderate, Rapid). Each
# scenario is a zip of one CSV for all states (about 315 MB zipped, 2.7 GB unzipped), at
# https://data.nlr.gov/submissions/126 (doi:10.7799/1593122). `download_efs` keeps the rows of one state, or of
# several states in one pass through the zip.
#
# `EFS_END_USES` names the subsectors whose growth each of ACORN's electrification components stands for. Every other
# subsector's growth belongs to the baseline component.

using ZipArchives: ZipReader, zip_names, zip_openentry

const EFS_URL = "https://data.nlr.gov/system/files/126"
const EFS_ELECTRIFICATION = ("Reference", "Medium", "High")
const EFS_TECHNOLOGY = ("Slow", "Moderate", "Rapid")
const EFS_WEATHER_YEAR = 2012
const EFS_BASE_YEAR = 2018
const EFS_END_USES = Dict(
    "res" => [("Residential", "space heating and cooling"), ("Residential", "water heating")],
    "com" => [("Commercial", "space heating and cooling"), ("Commercial", "water heating")],
    "ev" => [("Transportation", "light-duty vehicles")])

efs_zip_name(electrification, technology) = "EFSLoadProfile_$(electrification)_$(technology).zip"
efs_state_name(electrification, technology, state) = "efs_$(lowercase(electrification))_$(lowercase(technology))_" *
                                                     "$(lowercase(state)).csv"

"""
    download_efs(electrification, technology, dir; state="NY", verbose=true) -> String or Dict

Download one scenario of NREL's Electrification Futures Study (EFS) and write the hourly load of one or more states.
The zip file is about 315 MB, and stays in `dir`. Files that exist are kept.

# Arguments
- `electrification`: `"Reference"`, `"Medium"` or `"High"`.
- `technology`: `"Slow"`, `"Moderate"` or `"Rapid"`.
- `dir`: the folder for the zip file and the states' files.
- `state`: a postal code, or a vector of several. EFS covers the 48 contiguous states.

# Returns
The path of the state's file, `efs_<electrification>_<technology>_<state>.csv`. For a vector of states, a `Dict` from
each state to its file.

# Example
```julia
path = NYLoadModel.download_efs("High", "Moderate", "data/efs")
```
"""
function download_efs(electrification::AbstractString, technology::AbstractString, dir::AbstractString;
                      state::Union{AbstractString, AbstractVector{<:AbstractString}}="NY", verbose::Bool=true)
    electrification in EFS_ELECTRIFICATION ||
        throw(ArgumentError("electrification must be one of $EFS_ELECTRIFICATION, not $(repr(electrification))"))
    technology in EFS_TECHNOLOGY ||
        throw(ArgumentError("technology must be one of $EFS_TECHNOLOGY, not $(repr(technology))"))
    states = state isa AbstractString ? [String(state)] : unique(String.(state))
    paths = Dict(s => joinpath(dir, efs_state_name(electrification, technology, s)) for s in states)
    todo = filter(s -> !isfile(paths[s]), states)
    if !isempty(todo)
        name = efs_zip_name(electrification, technology)
        zip = download_first([("$EFS_URL/$name", joinpath(dir, name))]; verbose)
        zip === nothing && error("$EFS_URL/$name: no such file")
        verbose && println("writing the rows of $(join(todo, ", ")) from $(basename(zip))")
        extract_efs_states(zip, Dict(s => paths[s] for s in todo))
    end
    return state isa AbstractString ? paths[only(states)] : paths
end

"""
    extract_efs_state(zip, state, out)

Write the rows of `state` in an EFS zip's CSV to `out`, keeping the columns Year, LocalHourID, Sector, Subsector and
LoadMW, and return `out`.
"""
extract_efs_state(zip::AbstractString, state::AbstractString, out::AbstractString) =
    extract_efs_states(zip, Dict(String(state) => String(out)))[state]

"""The `k`th comma-separated field of `line`."""
function nth_field(line::AbstractString, k::Integer)
    start = firstindex(line)
    for _ in 1:(k - 1)
        i = findnext(',', line, start)
        i === nothing && return SubString(line, 1, 0)
        start = nextind(line, i)
    end
    stop = findnext(',', line, start)
    return SubString(line, start, stop === nothing ? lastindex(line) : prevind(line, stop))
end

"""
    extract_efs_states(zip, outs)

Write the rows of each state in an EFS zip's CSV to its file, in one pass through the zip: `outs` maps a state's
postal code to its file. Each file keeps the columns Year, LocalHourID, Sector, Subsector and LoadMW. Returns `outs`.
A state with no rows is an error, and then no file is written.
"""
function extract_efs_states(zip::AbstractString, outs::AbstractDict{<:AbstractString, <:AbstractString})
    z = ZipReader(read(zip))
    names_ = [n for n in zip_names(z) if endswith(lowercase(n), ".csv")]
    length(names_) == 1 || error("$zip: expected one CSV, found $(length(names_))")
    io = zip_openentry(z, only(names_))
    header = split(replace(readline(io), "\"" => ""), ",")
    col(name) = something(findfirst(==(name), header), 0)
    cols = col.(["Year", "LocalHourID", "State", "Sector", "Subsector", "LoadMW"])
    any(==(0), cols) && error("$zip: unexpected columns $header")
    is, keep = cols[3], cols[[1, 2, 4, 5, 6]]
    files = Dict{String, IO}()
    counts = Dict{String, Int}(s => 0 for s in keys(outs))
    try
        for (s, out) in outs
            mkpath(dirname(abspath(out)))
            files[s] = open(out * ".part", "w")
            println(files[s], "Year,LocalHourID,Sector,Subsector,LoadMW")
        end
        for line in eachline(io)
            s = strip(nth_field(line, is), '"')          # cheap test before splitting the line
            haskey(files, s) || continue
            fields = split(line, ",")
            println(files[s], join((strip(fields[k], '"') for k in keep), ","))
            counts[s] += 1
        end
    finally
        foreach(close, values(files))
        close(io)
    end
    none = sort([s for (s, n) in counts if n == 0])
    if !isempty(none)
        foreach(out -> rm(out * ".part"; force=true), values(outs))
        error("$zip: no rows for state$(length(none) > 1 ? "s" : "") $(join(none, ", "))")
    end
    for out in values(outs)
        mv(out * ".part", out; force=true)
    end
    return outs
end

"""
    read_efs(path) -> DataFrame

Read one state's EFS load from a file of [`download_efs`](@ref).

# Returns
A table with `Year` (the model year), `LocalHourID` (1 to 8,760, in the state's standard time and the weather of 2012),
`Sector`, `Subsector` and `LoadMW`.

# Example
```julia
efs = NYLoadModel.read_efs("data/efs/efs_high_moderate_ny.csv")
```
"""
function read_efs(path::AbstractString)
    t = CSV.read(path, DataFrame; types=Dict(:Sector => String, :Subsector => String))
    for (y, g) in pairs(groupby(t, "Year"))
        n = length(unique(g.LocalHourID))
        n == 8760 || throw(ArgumentError("$path: $(y.Year) has $n hours, not 8760"))
    end
    return t
end

"""Annual EFS energy (TWh) in `year`, over all subsectors or over the given (sector, subsector) pairs."""
function efs_energy(efs::AbstractDataFrame, year::Integer, pairs=nothing)
    rows = efs[efs.Year .== year, :]
    nrow(rows) > 0 || throw(ArgumentError("EFS has no year $year; it has $(sort(unique(efs.Year)))"))
    pairs === nothing && return sum(rows.LoadMW) / 1e6
    keep = Set(pairs)
    return sum(r.LoadMW for r in eachrow(rows) if (r.Sector, r.Subsector) in keep; init=0.0) / 1e6
end

"""
    efs_growth(efs, year; base_year=2018) -> NamedTuple

Compute the annual energy that an EFS scenario adds in the end uses of each component.

# Arguments
- `efs`: New York's profiles, from [`read_efs`](@ref).
- `year`: the model year: 2020, 2024, 2030, 2040 or 2050.
- `base_year`: the year to count from.

# Returns
- `total`, `base_total`: EFS's energy in `year` and in `base_year`, in TWh.
- `increase`: a `Dict` with the energy added in TWh: `"res"` and `"com"` (space heating and cooling, and water heating)
  and `"ev"` (light-duty vehicles).
- `year`, `base_year`.

# Example
```julia
efs = NYLoadModel.read_efs("data/efs/efs_high_moderate_ny.csv")
NYLoadModel.efs_growth(efs, 2040).increase["ev"]     # about 25 TWh
```
"""
function efs_growth(efs::AbstractDataFrame, year::Integer; base_year::Integer=EFS_BASE_YEAR)
    increase = Dict(c => efs_energy(efs, year, p) - efs_energy(efs, base_year, p) for (c, p) in EFS_END_USES)
    return (total=efs_energy(efs, year), base_total=efs_energy(efs, base_year), increase=increase, year=year,
            base_year=base_year)
end

# The neighbors' EV load from EFS: the increase in each state's light-duty-vehicle load from 2018 to a model year,
# summed over a region's states, as an hourly series on ACORN's calendar. EFS has 8,760 hours from Sunday 1 January to
# 30 December 2012, 29 February included (the weekday pattern of its commercial load runs through February without a
# break).
#
# Its hours are each state's standard time: its total load for New York keeps the same offset from the metered load of
# 2012 in Eastern Standard Time in winter and in summer. The light-duty vehicles' shape doesn't follow that. It is a
# national average by month, hour and day type from the National Household Travel Survey (Mai et al. 2018,
# NREL/TP-6A20-71500, Table E.10), whose hours are those of the drivers' clocks. EFS holds these hours as Eastern
# Standard Time all year and in every state, so its charging comes an hour late in summer, and an hour early in
# Illinois's own time. `efs_hours` puts them back on each state's clocks, as New York's EV load is (`ev_hours`). The
# residential appliances and water heating have the same fault, but only their yearly energy is used (`efs_energy`).

"""The time zone of each state's EV load: the states of New York's neighbor regions and New York itself. Illinois is on
Central time, the others on Eastern."""
const EFS_TIMEZONE = merge(Dict(s => NY_TZ for s in ("NY", "CT", "MA", "ME", "NH", "RI", "VT", "NJ", "DE", "MD", "DC",
                                                     "PA", "OH", "WV", "VA")), Dict("IL" => "America/Chicago"))

"""
    efs_hours(timezone; calendar_year=SIENNA_YEAR)

For each of `calendar_year`'s standard hours (UTC), the EFS hour (LocalHourID) that holds the light-duty vehicles' load
of the same hour on the clocks of `timezone`, on an EFS day of the same weekday. The clocks change on the dates of
`calendar_year`. LocalHourID is in the state's standard time and the vehicles' hours are in Eastern Standard Time, so a
state on Central time takes the EFS hour before.

Day d of the calendar year (counting from 0) takes EFS's day d + s, where s (0 to 6) is the number of days from 1
January 2012 to the first day of 2012 with the weekday of the calendar year's 1 January; past 30 December 2012, it takes
the day a week earlier. The local hours before 1 January wrap around the year, as the other series do.
"""
function efs_hours(timezone::AbstractString; calendar_year::Integer=SIENNA_YEAR)
    isleapyear(calendar_year) &&
        throw(ArgumentError("$calendar_year is a leap year, whose standard hours skip a day of the week"))
    shift = mod(dayofweek(Date(calendar_year, 1, 1)) - dayofweek(Date(EFS_WEATHER_YEAR, 1, 1)), 7)
    tz = TimeZone(timezone)
    times = standard_hours(calendar_year)
    winter = first(times)
    behind = Hour(local_time(winter, TimeZone(NY_TZ)) - local_time(winter, tz)).value       # 1 for Central time
    return map(times) do t
        clock = local_time(t, tz)
        d = year(clock) < calendar_year ? 364 : dayofyear(clock) - 1        # 31 December of the year before wraps
        e = d + shift
        e >= 365 && (e -= 7)                                # EFS ends on 30 December 2012, day 364
        return mod1(24e + hour(clock) + 1 - behind, 8760)
    end
end

"""
    efs_ev_increase(efs, year; base_year=EFS_BASE_YEAR)

One state's EFS light-duty-vehicle load (`EFS_END_USES`' ev) in `year` less that in `base_year`, in MW, by EFS hour
(LocalHourID 1 to 8,760). `efs` is the state's profiles (`read_efs`).
"""
function efs_ev_increase(efs::AbstractDataFrame, year::Integer; base_year::Integer=EFS_BASE_YEAR)
    for y in (year, base_year)
        any(==(y), efs.Year) || throw(ArgumentError("EFS has no year $y; it has $(sort(unique(efs.Year)))"))
    end
    ev = Set(EFS_END_USES["ev"])
    out = zeros(8760)
    for r in eachrow(efs)
        (r.Sector, r.Subsector) in ev || continue
        r.Year == year && (out[r.LocalHourID] += r.LoadMW)
        r.Year == base_year && (out[r.LocalHourID] -= r.LoadMW)
    end
    return out
end

"""
    neighbor_ev(efs, states, year; base_year=2018, pinned=String[], calendar_year=2019) -> NamedTuple

Compute the growth of the neighbors' electric vehicle load from EFS, hour by hour.

A region's load is the increase of light-duty vehicles from `base_year` to `year`, summed over its states. It has the
days of the week of `calendar_year`. Charging follows each state's clocks, with daylight saving time.

# Arguments
- `efs`: a `Dict` from each state's postal code to its profiles: a table of [`read_efs`](@ref), or the path of a file.
  With `pinned`, it must hold New York.
- `states`: pairs of a region and its states, such as `"ISONE" => ["CT", "MA"]`. The states can be those of New England,
  NY, NJ, DE, MD, PA, OH, WV, VA and IL.
- `year`, `base_year`: EFS's model years.
- `pinned`: regions that EFS doesn't cover, such as `["IESO"]`. They take New York's increase in proportion to their own
  load.

# Returns
- `mw`: a table with `datetime` and one column per region of `states`, in MW.
- `per_unit`: a table with `datetime` and one column per region of `pinned`, as a share of the region's mean load.

Pass the result to [`write_neighbor_ev`](@ref).

# Example
```julia
states = ["ISONE" => ["CT", "MA", "ME", "NH", "RI", "VT"]]
profiles = Dict(s => "data/efs/efs_high_moderate_\$(lowercase(s)).csv" for s in ["NY"; last(states[1])])
ev = NYLoadModel.neighbor_ev(profiles, states, 2040; pinned=["IESO"])
maximum(ev.mw.ISONE)     # the highest hour, in MW
```
"""
function neighbor_ev(efs::AbstractDict, states, year::Integer; base_year::Integer=EFS_BASE_YEAR,
                     pinned=String[], calendar_year::Integer=SIENNA_YEAR)
    profiles(s) = (haskey(efs, s) || throw(ArgumentError("no EFS profiles for state $s"));
                   efs[s] isa AbstractString ? read_efs(efs[s]) : efs[s])
    function utc_increase(s, p)
        haskey(EFS_TIMEZONE, s) || throw(ArgumentError("no time zone for state $s (EFS_TIMEZONE)"))
        return efs_ev_increase(p, year; base_year)[efs_hours(EFS_TIMEZONE[s]; calendar_year)]
    end
    times = standard_hours(calendar_year)
    mw = DataFrame("datetime" => times)
    for (region, sts) in states
        mw[!, region] = sum(utc_increase(s, profiles(s)) for s in sts)
    end
    per_unit = DataFrame("datetime" => times)
    if !isempty(pinned)
        ny = profiles("NY")
        base_mean = efs_energy(ny, base_year) * 1e6 / 8760               # MW
        unit = utc_increase("NY", ny) ./ base_mean
        for region in pinned
            per_unit[!, region] = copy(unit)
        end
    end
    return (mw=mw, per_unit=per_unit)
end

"""
    write_neighbor_ev(ev, load_dir, years, out_dir; verbose=true) -> DataFrame

Write the neighbors' electric vehicle load as `neighbor_ev_<year>.csv`, with the columns of `neighbor_load_<year>.csv`.

# Arguments
- `ev`: the result of [`neighbor_ev`](@ref). It needs every region in the load files.
- `load_dir`: the folder with the files `neighbor_load_<year>.csv`, from [`write_region_series`](@ref).
- `years`: the weather years.
- `out_dir`: the folder for the new files.
- `verbose`: print a line for each year.

# Returns
A table with `year`, `region`, `twh` and `peak_mw`, also written to `neighbor_ev_summary.csv`.

# Example
```julia
states = ["ISONE" => ["CT", "MA", "ME", "NH", "RI", "VT"], "PJM_East" => ["NJ", "DE", "MD"],
          "PJM_Rest" => ["PA", "OH", "WV", "VA", "IL"]]
profiles = Dict(s => "data/efs/efs_high_moderate_\$(lowercase(s)).csv" for s in ["NY"; reduce(vcat, last.(states))])
ev = NYLoadModel.neighbor_ev(profiles, states, 2040; pinned=["IESO"])
NYLoadModel.write_neighbor_ev(ev, "data/neighbors", [1994], "data/neighbors")
```
"""
function write_neighbor_ev(ev, load_dir::AbstractString, years, out_dir::AbstractString; verbose::Bool=true)
    rows = DataFrame(year=Int[], region=String[], twh=Float64[], peak_mw=Float64[])
    mkpath(out_dir)
    for y in years
        path = joinpath(load_dir, "neighbor_load_$y.csv")
        isfile(path) || throw(ArgumentError("no $path: write the neighbors' load first"))
        load = CSV.read(path, DataFrame)
        nrow(load) == 8760 || throw(ArgumentError("$path has $(nrow(load)) rows, not 8760"))
        df = DataFrame("datetime" => ev.mw.datetime)
        for r in names(load)
            r == "datetime" && continue
            if r in names(ev.mw)
                df[!, r] = ev.mw[!, r]
            elseif r in names(ev.per_unit)
                df[!, r] = ev.per_unit[!, r] .* (sum(load[!, r]) / nrow(load))
            else
                throw(ArgumentError("$path: no EV load for $r (neither from EFS nor pinned to New York's)"))
            end
            push!(rows, (y, r, sum(df[!, r]) / 1e6, maximum(df[!, r])))
        end
        CSV.write(joinpath(out_dir, "neighbor_ev_$y.csv"), df; dateformat="yyyy-mm-dd HH:MM:SS")
        verbose && println("$y: EV " * join(["$(r.region) $(round(r.twh; digits=1)) TWh"
                                             for r in eachrow(rows) if r.year == y], ", "))
    end
    CSV.write(joinpath(out_dir, "neighbor_ev_summary.csv"), rows)
    return rows
end
