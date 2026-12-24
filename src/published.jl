# The networks and load series published as lazy artifacts of NYLoadModel.jl's GitHub releases (Artifacts.toml).

const ARTIFACTS_TOML = joinpath(dirname(@__DIR__), "Artifacts.toml")

"""
    published_path(name) -> String

Download a set of published files on first use, and return its folder.

The files are those of release `data-2026-12-18`. Their networks were trained on the TGW simulations' temperatures
without a correction, so use them only with such temperatures. The networks of the newer release
`inputs-2026-12-22`, trained on ERA5, are not available through this function (docs/temperatures.md).

# Arguments
- `name`: one of [`published_names`](@ref):
  - `"ny_networks"`: New York's three networks, for [`load_model`](@ref);
  - `"neighbor_networks"`: the neighbors' networks, and `pjm_share.json` for [`load_share`](@ref);
  - `"ny_load_historical"`: New York's series for the weather of 1982 to 2019 in TGW's historical simulation;
  - `"neighbor_load_<experiment>"`: the neighbors' series for one TGW experiment, such as
    `"neighbor_load_rcp85hotter_2060_2099"`.

# Returns
The folder's path. Its `NOTICE.md` gives the sources of the files and their terms.

# Example
```julia
folder = NYLoadModel.published_path("ny_networks")
baseline = NYLoadModel.load_model(joinpath(folder, "baseline.network.json"))
```
"""
function published_path(name::AbstractString)
    Artifacts.artifact_meta(name, ARTIFACTS_TOML) === nothing &&
        throw(ArgumentError("$name is not in $ARTIFACTS_TOML; the published artifacts are " *
                            join(published_names(), ", ")))
    return @artifact_str(name)
end

"""
    published_names() -> Vector{String}

List the names that [`published_path`](@ref) takes, sorted.

# Example
```julia
"ny_networks" in NYLoadModel.published_names()     # true
```
"""
published_names() = sort!(collect(keys(Artifacts.load_artifacts_toml(ARTIFACTS_TOML))))
