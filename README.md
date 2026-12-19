# NYLoadModel.jl

**NYLoadModel**

NYLoadModel builds hourly electricity load from weather for New York's 11 NYISO zones (A to K) and for the neighboring
ISO-NE, PJM and Ontario's IESO, as inputs to the [ACORN](https://github.com/NY-Energy-Transition/ACORN.jl)
production-cost model.

## Purpose

The model predicts hourly load from temperature with neural networks, trained on historical load and on NREL's simulated
building load, so that load can be built for any weather year, historical or from a climate simulation. For New York it
writes ACORN's four load components by zone:

- baseline: electricity use at the level of the last training year (2019), from networks trained on NYISO's zonal
  load;
- residential and commercial: the load that heat pumps add to buildings, from networks trained on NREL's ResStock and
  ComStock load profiles, times an electrification level;
- EV: the charging load of light-duty electric vehicles, from NREL's EVI-Pro Lite profiles at each zone's
  temperature, times a fleet of vehicles.

It also writes the shares that spread each zone's load over ACORN's buses, and computes ACORN's `load_scaling` from a
target load, a scenario of NREL's Electrification Futures Study (EFS) or adoption percentages. For ISO-NE, PJM and
IESO, one network per region gives the region's total hourly load; PJM's is split into PJM_East and PJM_Rest, the
two PJM regions of the GenX cases.

## Journal reference

None yet.

## Data reference

The training data are not stored in this repository: the `download-*` commands fetch the load data, and the zone
temperatures are files of the release `inputs-2026-12-18b`. [docs/data.md](docs/data.md) gives each source's location and
terms, and `src/data/PROVENANCE.md` lists the tables shipped in `src/data/`.

- New York's load: NYISO's hourly real-time load by zone (`download-nyiso`).
- Buildings: Wilson, E., et al. (2021). End-Use Load Profiles for the U.S. Building Stock [Data set]. DOE Open Energy
  Data Initiative (OEDI); National Renewable Energy Laboratory (NREL). https://doi.org/10.25984/1876417
- Temperature: Jones, A. D., Rastogi, D., Vahmani, P., Stansfield, A., Reed, K., Thurber, T., Ullrich, P., & Rice,
  J. S. (2022). IM3/HyperFACETS Thermodynamic Global Warming (TGW) Simulation Datasets [Data set]. Pacific Northwest
  National Laboratory. https://doi.org/10.57931/1885756. New York's zone temperatures,
  `zonal_T2C_<experiment>.csv`, are written from TGW by [acorn-julia](https://github.com/srikrishnan-lab/acorn-julia)'s
  `scripts/02_load_modeling/01_baseline.ipynb`; the release `inputs-2026-12-18b` holds them as
  `ny_temperature_<experiment>.tar.gz`.
- EV charging: NREL's EVI-Pro Lite profiles, summarized in `src/data/ev_profiles.csv`. Wood, E. (2022). Evi-Pro Lite
  API. https://doi.org/10.15483/1855180
- The neighbors' load: ISO-NE's and PJM's totals from FERC Form 714 as the Public Utility Data Liberation project
  (PUDL) publishes it, IESO's demand reports, and PJM's load by transmission zone from EIA-930.
- Load growth: NREL's EFS load profiles (`download-efs`).

PJM's Data Miner (`download-pjm`) is used only for checks inside the lab: PJM's terms forbid redistributing its data,
or anything derived from it, without a PJM membership.

## Installation

### Dependencies

The package needs Julia 1.12 or later. The versions below are those in `Manifest.toml`.

| Package | Version | Repository Link | DOI |
|---|---|---|---|
| ArgParse.jl | 1.2.0 | [carlobaldassi/ArgParse.jl](https://github.com/carlobaldassi/ArgParse.jl) | -- |
| CSV.jl | 1.3.0 | [JuliaData/CSV.jl](https://github.com/JuliaData/CSV.jl) | -- |
| DataFrames.jl | 1.8.3 | [JuliaData/DataFrames.jl](https://github.com/JuliaData/DataFrames.jl) | [10.18637/jss.v107.i04](https://doi.org/10.18637/jss.v107.i04) |
| JSON.jl | 1.13.4 | [JuliaIO/JSON.jl](https://github.com/JuliaIO/JSON.jl) | -- |
| Lux.jl | 1.33.0 | [LuxDL/Lux.jl](https://github.com/LuxDL/Lux.jl) | -- |
| Optimisers.jl | 0.4.13 | [FluxML/Optimisers.jl](https://github.com/FluxML/Optimisers.jl) | -- |
| Parquet2.jl | 0.2.37 | [ExpandingMan/Parquet2.jl](https://gitlab.com/ExpandingMan/Parquet2.jl) | -- |
| TimeZones.jl | 1.23.0 | [JuliaTime/TimeZones.jl](https://github.com/JuliaTime/TimeZones.jl) | -- |
| URIs.jl | 1.7.3 | [JuliaWeb/URIs.jl](https://github.com/JuliaWeb/URIs.jl) | -- |
| ZipArchives.jl | 2.6.1 | [JuliaIO/ZipArchives.jl](https://github.com/JuliaIO/ZipArchives.jl) | -- |
| Zygote.jl | 0.7.22 | [FluxML/Zygote.jl](https://github.com/FluxML/Zygote.jl) | [10.48550/arXiv.1810.07951](https://doi.org/10.48550/arXiv.1810.07951) |

### Instructions

```
git clone https://github.com/NY-Energy-Transition/NYLoadModel.jl.git
cd NYLoadModel.jl
julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
```

To use a release, check out its tag, such as `v0.3.0`. To write ACORN.jl's load files, install this package on its
own, as above; `build` writes them into an ACORN.jl checkout ("Build New York's series", below).

The package was first written in Python. The Python version, its parity checks and its cluster scripts are at the tag
`python-final`, and [docs/parity.md](docs/parity.md) records the checks' results.

## Getting Started

### Published networks and series

The trained networks and the load series are files of the GitHub release `data-2026-12-18`. `published_path(name)`
downloads the named set on first use and returns its folder:

```julia
using NYLoadModel
dir = NYLoadModel.published_path("ny_networks")
model = NYLoadModel.load_model(joinpath(dir, "baseline.network.json"))
```

| Name | Contents |
|---|---|
| `ny_networks` | New York's networks: baseline, ResStock upgrade 1, and ComStock upgrades 1 and 8 |
| `neighbor_networks` | the networks of ISO-NE, PJM and IESO, and PJM_East's share of PJM's load |
| `ny_load_historical` | New York's baseline, residential and commercial series at full adoption, for TGW's historical weather years 1982-2019 |
| `neighbor_load_<experiment>` | the neighbors' series for one TGW experiment, such as `neighbor_load_rcp85hotter_2060_2099`; columns ISONE, PJM_East, PJM_Rest and IESO |

### Build New York's series

With the published networks and the zone temperatures of TGW's historical experiment
(`zonal_T2C_historical_1980_2019.csv`, in `ny_temperature_historical_1980_2019.tar.gz` of the release
`inputs-2026-12-18b`), this writes into an ACORN.jl checkout the series for every weather year the file covers completely
(1981-2019), at full adoption and with the EV series, and the run's load configs:

```
nets=$(julia --project=. -e 'using NYLoadModel; print(NYLoadModel.published_path("ny_networks"))')
julia --project=. -m NYLoadModel build --temperature zonal_T2C_historical_1980_2019.csv --years all \
    --series-dir <ACORN.jl>/time_series/historical --config-dir <ACORN.jl>/runs/<run>/config/load \
    --baseline-model $nets/baseline.network.json \
    --resstock-model $nets/resstock_up01.network.json --resstock-level 1 \
    --comstock-model $nets/comstock_up01_08.network.json --comstock-level 1 --ev
```

`levels` then writes the values for the run's `load_scaling` (keys base, res, com and ev), here from adoption
percentages: of full adoption for res and com, and of the EV series' fleet for ev:

```
julia --project=. -m NYLoadModel levels --res 40% --com 25% --ev 60% --out levels.json
```

### Commands

| Command | What it does |
|---|---|
| `download-nyiso`, `download-ieso`, `download-ferc714`, `download-eia930`, `download-pjm` | download historical load and write it as hourly UTC tables |
| `download-stock` | download NREL's NYISO aggregates for one or more building upgrades |
| `download-efs` | download one EFS scenario and keep New York's rows, or other states' with `--state` |
| `train-baseline` | train New York's baseline network |
| `train-buildings` | train the residential or commercial network |
| `county-increase` | add or replace one upgrade's rows in the county table (`src/data/county_increase.csv`) |
| `calibrate` | compute each zone's electrification level so that an upgrade adds a target annual energy (TWh) |
| `build` | write ACORN's New York series and load configs for a set of weather years |
| `levels` | write ACORN's `load_scaling` from a target load, EFS or percentages |
| `ev-profiles` | write the hourly EV charging profile from EVI-Pro Lite's files |
| `neighbor-temperature` | write the neighbors' zone temperatures from TGW grid cells |
| `train-region` | train the network of one neighboring region |
| `region-series` | write the neighbors' hourly load for a set of weather years |
| `pjm-share` | fit PJM_East's share of PJM's load |

### Further documentation

- [docs/usage.md](docs/usage.md): electrification levels, the commands with examples, the neighbors and PJM's split,
  the published releases and the code layout;
- [docs/data.md](docs/data.md): the data sources and their terms;
- [docs/design.md](docs/design.md): the decisions behind the model, how it differs from acorn-julia's, its tests
  against observed load, and open items;
- [docs/parity.md](docs/parity.md): the Python version and the checks of the Julia version against it.

## Contribution Guidelines

Please report bugs and ask questions in the repository's
[GitHub issues](https://github.com/NY-Energy-Transition/NYLoadModel.jl/issues), and propose changes as pull requests.

## API Reference

There is no API documentation site yet. The comment or docstring at the top of each file in `src/` describes what it
does, and [docs/usage.md](docs/usage.md) lists the modules.
