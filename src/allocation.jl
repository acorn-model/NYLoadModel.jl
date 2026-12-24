# Where each component's load goes: zone shares and each bus's share of its zone (participation factors).
#
# - Baseline: acorn-julia's `baseline_load_to_bus` (src/python/load_model_multizone.py): each bus takes its zone's
#   load in proportion to its load in NPCC's 2019 network (npcc_new.csv, sumLoadP0); in a zone whose buses all have
#   zero load, every bus gets 0.01, i.e. an equal share. Buses with a zero share are left out.
# - Residential and commercial: the electricity an upgrade adds in each county (county_increase.csv, from NREL's
#   per-building annual results for New York), spread over buses as acorn-julia's `assign_loads_to_bus` spreads it
#   (county_buses.csv). A zone's target is the sum over its buses.
#
# The target period is the whole of 2018 for ResStock and January, February and December 2018 for ComStock.
# ComStock's annual increase is the heat pumps' added heating load minus their cooling and fan savings (and, in
# upgrade 31, lighting savings); upgrade 31 saves more than it adds over the year, so its annual increase in New York
# is negative. A county's increase over its target period can be negative (with ComStock upgrade 31, New York County
# and five others are negative in winter). Such a county lowers its buses' targets, and a bus whose target is zero or
# negative gets no share of its zone.
#
# acorn-julia instead splits each building type's statewide load over counties by their number of NREL sample
# buildings of that type, so a county's share does not depend on how much its buildings add compared with buildings of
# the same type in other counties. See data/PROVENANCE.md for where each file comes from.

const TARGET_COLUMN = Dict("resstock" => "annual_mwh", "comstock" => "winter_mwh")
const TARGET_MONTHS = Dict("resstock" => nothing, "comstock" => (1, 2, 12))   # months (standard time); nothing: all

package_table(name) = CSV.read(joinpath(DATA_DIR, name), DataFrame; stringtype=String)

"""
    baseline_participation() -> DataFrame

Give each bus's share of its zone's baseline load, from the loads in a 2019 network model of the Northeast.

# Returns
A table with `zone`, `bus_id` (ACORN's bus numbers) and `participation_factor`. The factors of a zone sum to 1.

# Example
```julia
buses = NYLoadModel.baseline_participation()
sum(buses.participation_factor[buses.zone .== "J"])     # 1.0
```
"""
function baseline_participation()
    n = package_table("npcc_new.csv")
    load = Float64.(n.sumLoadP0)
    zone_total = Dict(z => sum(load[n.zoneID .== z]) for z in unique(n.zoneID))
    load = [zone_total[z] == 0 ? 0.01 : x for (z, x) in zip(n.zoneID, load)]
    share_total = Dict(z => sum(load[n.zoneID .== z]) for z in unique(n.zoneID))
    out = DataFrame("zone" => String.(n.zoneID), "bus_id" => Int.(n.busIdx),
                    "participation_factor" => load ./ [share_total[z] for z in n.zoneID])
    return sort!(out[out.participation_factor .> 0, :], ["zone", "bus_id"])
end

"""county, `bus_id`, zone, weight (the county's share going to the bus; sums to 1 for each county)."""
county_buses() = package_table("county_buses.csv")

"""
    shipped_county_increase(stock, upgrade=nothing)

The shipped county table for an upgrade or, for several upgrades (`upgrade_list`), the sum of their tables. Columns:
county, `annual_mwh`, `heating_mwh`, `winter_mwh`.
"""
function shipped_county_increase(stock::AbstractString, upgrade=nothing)
    upgrades = upgrade_list(stock, upgrade)
    all_rows = package_table("county_increase.csv")
    parts = map(upgrades) do u
        t = all_rows[(all_rows.stock .== stock) .& (all_rows.upgrade .== u), :]
        nrow(t) == 0 && throw(KeyError("no county table for $stock upgrade $u: add it with the county-increase " *
                                       "command"))
        select(t, Not(["stock", "upgrade"]))
    end
    length(parts) == 1 && return only(parts)
    add(x) = all(ismissing, x) ? missing : sum(skipmissing(x))
    return combine(groupby(vcat(parts...), "county"; sort=true), "annual_mwh" => add => "annual_mwh",
                   "heating_mwh" => add => "heating_mwh", "winter_mwh" => add => "winter_mwh")
end

"""
    update_county_table(path, stock, upgrade, t)

Replace the rows of `stock` and `upgrade` in the county table at `path` with `t` (from `county_increase`), written with
one decimal. The other rows are left as they are.
"""
function update_county_table(path, stock::AbstractString, upgrade::Integer, t::AbstractDataFrame)
    header = "stock,upgrade,county,annual_mwh,heating_mwh,winter_mwh"
    lines = isfile(path) ? readlines(path) : [header]
    first(lines) == header || throw(ArgumentError("$path: expected the header $header"))
    keep = filter(l -> !startswith(l, "$stock,$upgrade,"), lines[2:end])
    fmt(x) = ismissing(x) || isnan(x) ? "" : @sprintf("%.1f", x)
    new = ["$stock,$upgrade,$(r.county),$(fmt(r.annual_mwh)),$(fmt(r.heating_mwh)),$(fmt(r.winter_mwh))"
           for r in eachrow(t)]
    write(path, join([header; keep; new], "\n") * "\n")
    return path
end

target_months(stock) = TARGET_MONTHS[stock]

"""zone, `bus_id`, mwh: the upgrade's added electricity over the target period, by bus."""
function bus_target(stock::AbstractString, upgrade=nothing)
    t = shipped_county_increase(stock, upgrade)
    target = Dict(zip(t.county, Float64.(coalesce.(t[!, TARGET_COLUMN[stock]], NaN))))
    cb = county_buses()
    missing_counties = sort(collect(setdiff(keys(target), cb.county)))
    isempty(missing_counties) || throw(ArgumentError("counties with no bus: $missing_counties"))
    cb.mwh = cb.weight .* [let v = get(target, c, NaN); isnan(v) ? 0.0 : v end for c in cb.county]
    return combine(groupby(cb, ["zone", "bus_id"]; sort=true), "mwh" => sum => "mwh")
end

"""
    zone_target(stock, upgrade=nothing) -> Dict{String, Float64}

Give the electricity that an upgrade adds in each zone at full adoption, in MWh, from NREL's simulations of 2018.
[`fit_sector`](@ref) scales each zone to it.

# Arguments
- `stock`, `upgrade`: as for [`sector_participation`](@ref).

For homes it is the whole year. For commercial buildings it is January, February and December, since the savings in
cooling hide the added heating over a whole year.

# Example
```julia
sum(values(NYLoadModel.zone_target("resstock"))) / 1e6     # about 58.4 TWh
```
"""
function zone_target(stock::AbstractString, upgrade=nothing)
    b = bus_target(stock, upgrade)
    z = Dict(zone => sum(b.mwh[b.zone .== zone]; init=0.0) for zone in ZONES)
    bad = [zone for zone in ZONES if z[zone] <= 0]
    isempty(bad) || throw(ArgumentError("$stock upgrade $(upgrade_label(upgrade_list(stock, upgrade))): no added " *
                                        "load over the target period in zones $bad"))
    return z
end

"""Each zone's share of the upgrade's added electricity over the target period (sums to 1)."""
function zone_shares(stock::AbstractString, upgrade=nothing)
    z = zone_target(stock, upgrade)
    total = sum(values(z))
    return Dict(k => v / total for (k, v) in z)
end

"""
    sector_participation(stock, upgrade=nothing) -> DataFrame

Give each bus's share of the load that heat pumps add in its zone, from the electricity that NREL's buildings add in
each county.

# Arguments
- `stock`: `"resstock"` for homes or `"comstock"` for commercial buildings.
- `upgrade`: NREL's upgrade, or several, as a number, a vector or a string such as `"1,8"`. The default is 1 for homes,
  and 1 and 8 for commercial buildings.

# Returns
A table with `zone`, `bus_id` and `participation_factor`. The factors of a zone sum to 1.

# Example
```julia
NYLoadModel.sector_participation("resstock")
```
"""
function sector_participation(stock::AbstractString, upgrade=nothing)
    b = bus_target(stock, upgrade)
    b = b[b.mwh .> 0, :]
    zone_total = Dict(z => sum(b.mwh[b.zone .== z]) for z in unique(b.zone))
    out = DataFrame("zone" => b.zone, "bus_id" => b.bus_id,
                    "participation_factor" => b.mwh ./ [zone_total[z] for z in b.zone])
    return sort!(out, ["zone", "bus_id"])
end
