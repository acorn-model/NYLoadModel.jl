"""
    NYLoadModel

Predicts hourly electricity load from temperature for New York's 11 load zones, ISO-NE, PJM and Ontario.

The package exports no names, so call every function with the module's name, as in `NYLoadModel.predict`. The same
tasks can be run from the shell with `julia --project=. -m NYLoadModel <command>` ([`run_command`](@ref)).

# Example
```julia
using NYLoadModel
temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
baseline = NYLoadModel.load_model("data/baseline.network.json")
load = NYLoadModel.predict(baseline, temperature; times=NYLoadModel.standard_hours(1994))
```
"""
module NYLoadModel

using ArgParse
using Artifacts
using LazyArtifacts
using CSV
using DataFrames
using Dates
using Downloads
using JSON
using LinearAlgebra
using Parquet2
using Printf
using Random
using Statistics
using TimeZones
import Lux
import Optimisers
import Zygote

include("timefeatures.jl")
include("weather.jl")
include("series.jl")

# load readers, one module per source
include("nyiso.jl")
include("ieso.jl")
include("pjm.jl")
include("ferc714.jl")
include("eia930.jl")

# networks and the load they predict
include("networks.jl")
include("baseline.jl")
include("buildings.jl")
include("models.jl")
include("allocation.jl")
include("efs.jl")
include("levels.jl")
include("ev.jl")
include("sienna.jl")
include("build.jl")
include("training.jl")
include("regions.jl")
include("pjm_split.jl")
include("published.jl")
include("cli.jl")

end
