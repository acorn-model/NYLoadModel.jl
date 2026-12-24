# Reading and writing trained models as <name>.network.json (see networks.jl).

"""
    load_model(path) -> BaselineModel or SectorModel

Read a trained network from a `.network.json` file.

# Arguments
- `path`: a file of a release's `ny_networks` or `neighbor_networks` folder, or one that [`save_model`](@ref) wrote.

# Returns
A [`BaselineModel`](@ref) for New York's baseline or a neighbor, or a [`SectorModel`](@ref) for homes or commercial
buildings. Pass either to [`predict`](@ref).

# Example
```julia
baseline = NYLoadModel.load_model("data/baseline.network.json")
extrema(baseline.train_years)     # (2002, 2019)
```
"""
function load_model(path::AbstractString)
    d = JSON.parsefile(path)
    e = ensemble_from_dict(d["ensemble"])
    if d["kind"] == "baseline"
        return BaselineModel(String.(d["zones"]), e, Int.(d["train_years"]), d["timezone"], d["holidays"])
    elseif d["kind"] == "buildings"
        tofloat(x) = Dict(String(k) => Float64(v) for (k, v) in x)
        info = Dict{String, Any}(String(k) => v for (k, v) in get(d, "info", Dict()))
        return SectorModel(d["stock"], upgrade_list(d["stock"], d["upgrade"]), tofloat(d["zone_shares"]),
                           tofloat(d["zone_scale"]), e, info)
    end
    throw(ArgumentError("$path: unknown kind of model $(repr(d["kind"]))"))
end

model_dict(m::BaselineModel) = Dict("kind" => "baseline", "zones" => m.zones, "train_years" => m.train_years,
                                    "timezone" => m.timezone, "holidays" => m.holidays)
model_dict(m::SectorModel) = Dict("kind" => "buildings", "stock" => m.stock, "upgrade" => m.upgrade,
                                  "zone_shares" => m.zone_shares, "zone_scale" => m.zone_scale, "info" => m.info)

"""
    save_model(path, m) -> String

Write a trained network to a `.network.json` file, with the date and the Julia version. Returns `path`.

# Arguments
- `path`: the file to write. Its folder is made if needed.
- `m`: a [`BaselineModel`](@ref) or a [`SectorModel`](@ref).

# Example
```julia
baseline = NYLoadModel.load_model("data/baseline.network.json")
NYLoadModel.save_model("models/copy.network.json", baseline)
```
"""
function save_model(path::AbstractString, m::Union{BaselineModel, SectorModel})
    d = merge(model_dict(m), Dict("ensemble" => ensemble_dict(m.ensemble), "saved" => string(today()),
                                  "julia_version" => string(VERSION)))
    mkpath(dirname(abspath(path)))
    open(io -> JSON.json(io, d), path, "w")
    return path
end
