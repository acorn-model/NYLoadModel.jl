# Temperatures and networks

The model needs one input to predict: hourly air temperature. The temperatures can come from weather observations, a
reanalysis or a climate model. They must be comparable with the ones the networks were trained on.

## Which files go together

The networks learned how much load goes with each temperature. If a climate model is 2 °C too cold in winter, the
networks read every winter as colder than it was, and predict too much heating load.

TGW stands for Thermodynamic Global Warming, a set of climate simulations for the United States by the IM3 project. They
are the example here because the package's published temperatures come from them.

Two sets of networks are published:

| | Current | Older |
|---|---|---|
| Release | [`inputs-2026-12-22`](https://github.com/acorn-model/NYLoadModel.jl/releases/tag/inputs-2026-12-22) | [`data-2026-12-18`](https://github.com/acorn-model/NYLoadModel.jl/releases/tag/data-2026-12-18) |
| Trained on | ERA5 temperatures | the TGW simulations' historical temperatures, without a correction |
| How to get them | download the release's files | `published_path("ny_networks")` and `published_path("neighbor_networks")` |
| Use them with | observed temperatures, or a climate product's temperatures corrected to ERA5 | the TGW simulations' own temperatures, in release [`inputs-2026-12-18b`](https://github.com/acorn-model/NYLoadModel.jl/releases/tag/inputs-2026-12-18b) |
| Error for New York in 2016, a year left out of the training | 1.8% | 2.2% |

**Use the current set for new work, and don't mix the sets.** The uncorrected winters are colder than ERA5's, so the
current networks predict too much heating from them. The older networks predict too little from the corrected
temperatures.

The two sets were trained on the same load data and years. The releases named `inputs-` hold what you need to make load
series: networks and temperatures. The releases named `data-` hold networks and finished series.

## The current release

Release `inputs-2026-12-22` has these files. An experiment is one TGW simulation: `historical_1980_2019`,
`rcp45cooler_2020_2059`, `rcp45hotter_2020_2059`, `rcp85cooler_2020_2059` or `rcp85hotter_2020_2059`.

The futures repeat the weather of 1980 to 2019 with warming added. `rcp45` and `rcp85` are a lower and a higher
emissions scenario. `cooler` and `hotter` are the two groups of climate models that the warming comes from: those that
respond less to emissions, and those that respond more.

| File | Holds |
|---|---|
| `ny_networks.tar.gz` | `baseline.network.json`, `resstock_up01.network.json` and `comstock_up01_08.network.json` |
| `neighbor_networks.tar.gz` | `ISONE.network.json`, `PJM.network.json`, `IESO.network.json`, and `pjm_share.json`, which splits PJM |
| `ny_temperature_<experiment>.tar.gz` | `zonal_T2C_<experiment>.csv`: New York's 11 zones |
| `neighbor_temperature_<experiment>.tar.gz` | `T2_zones_<experiment>.parquet`: the neighbors' 29 zones |
| `montreal_temperature_<experiment>.tar.gz` | `montreal_T2C_<experiment>.csv`: Montréal-Trudeau airport, which this package doesn't use |

The TGW temperatures in it are corrected to ERA5. The correction works by zone, day of the year and hour, and keeps the
warming of the futures. The four futures for 2060 to 2099 are not in the release, because they have not been corrected.

Each file is an archive with a `NOTICE.md` that lists its sources and their terms. To download and unpack one:

```
curl -LO https://github.com/acorn-model/NYLoadModel.jl/releases/download/inputs-2026-12-22/ny_networks.tar.gz
tar -xzf ny_networks.tar.gz
```

## What `published_path` gives

`NYLoadModel.published_path(name)` downloads one of the files below on first use and returns its folder. They are all
from release `data-2026-12-18`, so they are the older set.

| Name | Holds |
|---|---|
| `ny_networks` | New York's three networks |
| `neighbor_networks` | the neighbors' networks and `pjm_share.json` |
| `ny_load_historical` | New York's baseline, residential and commercial series at full adoption, for the weather of 1982 to 2019 in TGW's historical simulation |
| `neighbor_load_<experiment>` | the neighbors' series for one of TGW's nine experiments, which include the four for 2060 to 2099 |

`NYLoadModel.published_names()` lists the names.

## New York's temperatures

`read_zonal_temperature`, and the `--temperature` option of the New York commands, read a `.csv` or `.parquet` file in
one of two layouts:

- one column of times and one column per zone, named `A` to `K`, as in the published files;
- one row per zone and hour, with the columns `zone`, `time` and `T2C`.

| Item | Requirement |
|---|---|
| Temperature | air temperature at 2 m, in °C |
| Times | the start of each hour, in UTC, such as `2019-01-01 05:00:00`; a time with an offset, such as `2019-01-01T00:00:00-05:00`, is converted |
| Zones | all of A to K |
| Years | all 8,760 hours of a year (29 February doesn't count), or the year can't be built |

Include the day before the first hour you need. Without it, the earlier temperature of the first hours is a mean of
fewer hours.

To match the current networks, average the temperature over each zone's counties, weighted by population, as their ERA5
temperatures were.

If a station record has gaps, `NYLoadModel.fill_gaps` fills them. It interpolates the first six hours of each gap and
takes the rest from the other zones. The commands don't fill gaps.

## Correct a climate product

Climate models can be too warm or too cold in a place or season. Compare a product with observations before you use it,
and correct it if they differ.

The scripts of [temperature-correction](https://github.com/acorn-model/temperature-correction) correct any product to
ERA5. The published TGW temperatures were corrected with them. Before the correction, they were 1.8 to 4.5 °C colder
from December to February than the observation-based dataset nClimGrid-Daily, depending on the New York zone (2010 to
2019, from that repository's README).

If you would rather not correct the product, you can train the networks on its own historical temperatures, as the older
networks were ([Training the networks](training.md)). The product's historical simulation must then follow the actual
weather of each date.

## The neighbors' temperatures

`read_zone_temperatures`, and the `--temperature` option of the neighbor commands, read a `.parquet` or `.csv` file with
a `time` column in UTC and one column per zone, in °C:

| Region | Zones |
|---|---|
| ISO-NE | its eight load zones |
| Ontario | `ON` |
| PJM | 20 transmission zones, such as `PSEG` and `COMED` |

`src/data/neighbor_weights.csv` lists the zones, the counties and places in each, and their populations. Each zone's
temperature is the population-weighted mean over them.

The table also gives the TGW grid cell nearest to each place. The published files were made from TGW's hourly files in
two steps, before the correction. To repeat them, you need a machine that holds those files:

```
julia --project=scripts/tgw -e 'using Pkg; Pkg.instantiate()'
julia --project=scripts/tgw scripts/tgw/extract_tgw_cells.jl <TGW folder> historical_1980_2019 \
    src/data/neighbor_weights.csv data/neighbors/tgw/T2_cells_historical_1980_2019.parquet
julia --project=. -m NYLoadModel neighbor-temperature \
    --cells data/neighbors/tgw/T2_cells_historical_1980_2019.parquet \
    --out data/neighbors/tgw/T2_zones_historical_1980_2019.parquet
```

`<TGW folder>` holds one folder per experiment, with its weekly files in `hourly/`.
`scripts/slurm/neighbor_temperature.sbatch` runs both steps for TGW's nine experiments on a SLURM cluster. The result is
uncorrected.

For another product, write the zone file yourself, or give `neighbor-temperature` a table with one column per cell and
matching `x` and `y` values in `src/data/neighbor_weights.csv`.
