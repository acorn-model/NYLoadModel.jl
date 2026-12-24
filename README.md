# NYLoadModel.jl

[![Documentation, latest version](https://img.shields.io/badge/docs-stable-blue.svg)](https://acorn-model.github.io/NYLoadModel.jl/stable/)
[![Documentation, main branch](https://img.shields.io/badge/docs-dev-blue.svg)](https://acorn-model.github.io/NYLoadModel.jl/dev/)
[![Tests](https://github.com/acorn-model/NYLoadModel.jl/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/acorn-model/NYLoadModel.jl/actions/workflows/tests.yml)
[![Coverage](https://codecov.io/gh/acorn-model/NYLoadModel.jl/branch/main/graph/badge.svg)](https://codecov.io/gh/acorn-model/NYLoadModel.jl)

NYLoadModel.jl predicts hourly electricity load from air temperature. It covers the 11 load zones of the New York
Independent System Operator (NYISO) and three neighboring systems: New England (ISO-NE), PJM and Ontario (IESO).

Use it to get the load of a weather year at the level of heat pump and electric vehicle adoption you choose. A weather
year is the hourly weather of one calendar year, observed or from a climate model. You can use the trained neural
networks as they are, or train them again on other data.

## What goes in and what comes out

| You give | You get |
|---|---|
| Hourly temperature of each New York zone, in °C | Hourly load of each zone, in MW, in four components: baseline, residential, commercial and electric vehicles |
| The level of heat pump adoption, from 0 to 1, and the number of electric vehicles | The same four components at those levels |
| Hourly temperature of the neighbors' zones, in °C | Hourly load of ISO-NE, Ontario and PJM, in MW, with PJM whole or in two regions |

The package also writes these series as the files that the grid model
[ACORN.jl](https://github.com/acorn-model/ACORN.jl) reads.

## How it works

New York's electricity load is modeled as the sum of four components, each with its own model:

| Component | What it is | Where it comes from |
|---|---|---|
| Baseline | All electricity use, with demand as in 2019 | A neural network trained on NYISO's load by zone, 2002 to 2019 |
| Residential | The load that heat pumps add in homes | A network trained on NREL's ResStock simulations |
| Commercial | The load that heat pumps add in commercial buildings | A network trained on NREL's ComStock simulations |
| Electric vehicles | The charging of light-duty vehicles | Charging curves from NREL's EVI-Pro Lite |

The networks take the hour's temperature, the mean temperature of the 24 hours before it, the time of day and year, the
day of the week and holidays. They take no past load, so a weather year needs only its temperatures.

The heat pump networks predict the load if every building that can take the heat pumps had them. An electrification
level between 0 and 1 scales that load. For electric vehicles, you set the number of vehicles.

Each neighbor has one network for its total load, trained as New York's baseline is. [How the load is
modeled](docs/model.md) says more. [Accuracy](docs/accuracy.md) gives the tests: with 2016 left out of the training, the
mean absolute error of New York's hourly load in 2016 is 1.8%.

## Which temperatures to use

Use a network only with temperatures like the ones it was trained on. The current networks are in release
[`inputs-2026-12-22`](https://github.com/acorn-model/NYLoadModel.jl/releases/tag/inputs-2026-12-22). They were trained
on temperatures from ERA5, a reanalysis: a record of past weather that combines a weather model with observations. Use
them with observed temperatures, or with a climate model's temperatures corrected to ERA5.

The release also holds corrected temperatures from the Thermodynamic Global Warming (TGW) simulations, as an example:
1980 to 2019, and four futures for 2020 to 2059.

The function `published_path` downloads the older networks of release `data-2026-12-18`, which were trained on TGW's
temperatures without a correction. [Temperatures and networks](docs/temperatures.md) says which files go together.

## What it does not model

- Changes after 2019 other than heat pumps and light-duty electric vehicles, such as data centers, efficiency and new
  rooftop solar. Demand in the baseline stays as in 2019.
- Heat pump water heaters, and electric trucks and buses.
- Weather other than temperature, such as humidity, wind and sunlight.
- Charging or heating that responds to prices or to the state of the grid.

## Install

Install Julia 1.12, then:

```
git clone https://github.com/acorn-model/NYLoadModel.jl.git
cd NYLoadModel.jl
julia --project=. -e 'using Pkg; Pkg.instantiate()'
```

## Example

This example predicts New York's baseline load for the weather of 1994. Download the networks (1 MB) and the
temperatures (11 MB) of the current release:

```
curl -LO https://github.com/acorn-model/NYLoadModel.jl/releases/download/inputs-2026-12-22/ny_networks.tar.gz
curl -LO https://github.com/acorn-model/NYLoadModel.jl/releases/download/inputs-2026-12-22/ny_temperature_historical_1980_2019.tar.gz
mkdir -p data
tar -xzf ny_networks.tar.gz -C data
tar -xzf ny_temperature_historical_1980_2019.tar.gz -C data
```

Then start Julia in the same folder with `julia --project=.`:

```julia
using NYLoadModel

temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
baseline = NYLoadModel.load_model("data/baseline.network.json")
load = NYLoadModel.predict(baseline, temperature; times=NYLoadModel.standard_hours(1994))
```

`load` is a table with a `time` column in UTC and one column per zone, A to K, in MW.

To write all four components as ACORN's files, run this in the shell:

```
julia --project=. -m NYLoadModel build --temperature data/zonal_T2C_historical_1980_2019.csv --years 1994 \
    --series-dir data/series --config-dir data/load_config \
    --baseline-model data/baseline.network.json \
    --resstock-model data/resstock_up01.network.json --resstock-level 1 \
    --comstock-model data/comstock_up01_08.network.json --comstock-level 1 --ev
```

The [tutorial](notebooks/tutorial.ipynb) goes through these steps with plots.

## With ACORN and the other packages

NYLoadModel.jl works without ACORN. For ACORN it writes New York's four load series, the tables that spread three of
them over ACORN's buses (the points of the grid model where load is drawn), and the neighbors' load.
[GridWeather.jl](https://github.com/acorn-model/GridWeather.jl) makes the wind and solar series. Give both packages the
same dataset and hours, whichever dataset that is.
[temperature-correction](https://github.com/acorn-model/temperature-correction) corrects a climate model's temperatures
to ERA5, which the current networks were trained on.

## Documentation

The [documentation site](https://acorn-model.github.io/NYLoadModel.jl/) holds these pages and the API reference.

- [Tutorial](notebooks/tutorial.ipynb): from temperature to load for a cold week and a hot week, with heat pumps and
  electric vehicles.
- [How the load is modeled](docs/model.md): the four components, the networks and the electrification levels.
- [Temperatures and networks](docs/temperatures.md): the temperatures the model reads, and the published files.
- [New York's load](docs/new-york.md): how to build the series, and the files that come out.
- [Electrification levels](docs/levels.md): how to choose a level, or match a target load or a scenario.
- [The neighbors' load](docs/neighbors.md): ISO-NE, PJM and Ontario.
- [Training the networks](docs/training.md): how to download the load data and train.
- [Accuracy](docs/accuracy.md): how the model was tested, and its errors.
- [Commands](docs/commands.md): every command and option.
- [Data sources](docs/data.md): each source and its terms.
- Design notes, in `docs/design/`: the reasoning behind [New York's load](docs/design/new-york.md), the [electric
  vehicles](docs/design/ev.md), the [neighbors' load](docs/design/neighbors.md) and the [training
  method](docs/design/training.md).

## Sources and license

The networks are trained on NYISO's load, on NREL's End-Use Load Profiles for the U.S. Building Stock
(https://doi.org/10.25984/1876417), and on the neighbors' load from FERC Form 714 and IESO. The charging curves come
from NREL's EVI-Pro Lite (https://doi.org/10.15483/1855180). The temperatures are ERA5's
(https://doi.org/10.24381/cds.adbb2d47) and the TGW simulations' (Jones et al. 2022, https://doi.org/10.57931/1885756).
[Data sources](docs/data.md) gives the full citations and the terms.

To report a bug or propose a change, open an issue or a pull request at https://github.com/acorn-model/NYLoadModel.jl.

NYLoadModel.jl is licensed under the MIT License (`LICENSE`).
