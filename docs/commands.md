# Commands

Every command runs from the package's folder:

```
julia --project=. -m NYLoadModel <command> <options>
```

Add `--help` to a command to list its options, or give `--help` alone to list the commands.

| Task | Commands |
|---|---|
| Make load series | [`build`](#build), [`region-series`](#region-series) |
| Choose electrification levels | [`levels`](#levels), [`calibrate`](#calibrate), [`download-efs`](#download-efs) |
| Prepare inputs | [`neighbor-temperature`](#neighbor-temperature), [`ev-profiles`](#ev-profiles) |
| Download load | [`download-nyiso`, `download-ferc714`, `download-ieso`, `download-eia930`, `download-pjm`](#download-load) |
| Train networks | [`train-baseline`](#train-baseline), [`download-stock`](#download-stock), [`county-increase`](#county-increase), [`train-buildings`](#train-buildings), [`train-region`](#train-region), [`pjm-share`](#pjm-share) |

Years are written as `2012`, `1981-2000` or `1981-2000,2005`. Tables can be `.parquet` or `.csv` files.

## Make load series

### build

Writes New York's load series and bus tables. [New York's load](new-york.md#options) lists the options.

### region-series

Writes the neighbors' load series. [The neighbors' load](neighbors.md#write-the-series) lists the options.

## Choose electrification levels

### levels

Writes ACORN's `load_scaling` values. [Electrification levels](levels.md) explains the three ways to use it.

| Option | Default | Meaning |
|---|---|---|
| `--out` | required | JSON file with the keys `base`, `res`, `com` and `ev` |
| `--res`, `--com` | `efs` if `--efs` is given, otherwise required | a percentage of full adoption such as `40%`, or `efs`, or `efs:<factor>` |
| `--ev` | `efs` if `--efs` is given, otherwise required | a percentage of the series' fleet, or `efs`, or `efs:<factor>` |
| `--base` | `efs` if `--efs` is given, otherwise 1 | a number, or `efs` |
| `--efs` | none | New York's EFS profiles, from `download-efs`; required with `--target`, or with `efs` for `--res`, `--com` or `--ev` |
| `--efs-year` | required with `--efs` | 2020, 2024, 2030, 2040 or 2050 |
| `--scale` | the baseline's energy in 2012 weather over EFS's total for 2018 | factor on EFS's energy |
| `--target` | none | hourly load to match, in MW, `.csv` |
| `--target-columns` | required with `--target` | the columns to add up, joined by commas |
| `--ev-twh` | from EFS | with `--target`: the vehicles' energy in the weather year, in TWh |
| `--weather-year` | 2012 | weather year of the target |
| `--temperature` | required with EFS or a target | New York's temperatures |
| `--baseline-model`, `--resstock-model`, `--comstock-model` | none | the networks, needed with EFS or a target |
| `--ev-series` | none | `load_ev_<year>.csv` for the weather year, needed with EFS or a target |

`--res`, `--com` and `--ev` can't be used with `--target`, which sets every level. `--base` and `--scale` have no effect
with it.

### calibrate

Finds the level, in each zone, at which a building network adds a given energy.

| Option | Default | Meaning |
|---|---|---|
| `--model` | required | a building network |
| `--temperature` | required | New York's temperatures |
| `--year` | required | weather year of the energy |
| `--target-twh` | required | TWh for New York, or a CSV file with the columns `zone` and `twh` |
| `--out` | required | CSV file with the columns `zone` and `level` |

### download-efs

Downloads one scenario of NREL's Electrification Futures Study (about 315 MB) and writes the rows of each state.

| Option | Default | Meaning |
|---|---|---|
| `--electrification` | `High` | `Reference`, `Medium` or `High` |
| `--technology` | `Moderate` | `Slow`, `Moderate` or `Rapid` |
| `--state` | `NY` | postal codes, joined by commas; the 48 contiguous states |
| `--dir` | required | folder for the download and the states' files |

## Prepare inputs

### neighbor-temperature

Averages temperatures at grid cells into the neighbors' zones, with the weights of `src/data/neighbor_weights.csv`.

| Option | Default | Meaning |
|---|---|---|
| `--cells` | required | temperatures with one column per grid cell; `scripts/tgw/extract_tgw_cells.jl` writes them for TGW |
| `--out` | required | temperatures by zone |

### ev-profiles

Converts EVI-Pro Lite's files into hourly charging profiles for `build --ev-profiles`.

| Option | Default | Meaning |
|---|---|---|
| `--dir` | required | folder with the files `<fleet size>_<daily miles>_<temperature>_.csv` |
| `--fleet-size` | 100000 | the fleet size in the file names |
| `--mean-dvmt` | 25 | the daily miles per vehicle in the file names |
| `--out` | required | profiles in kW per 100,000 vehicles, `.csv` |

## Download load

Each command writes hourly load in MW, with a `time` column in UTC.

| Command | Load | Folder option |
|---|---|---|
| `download-nyiso` | New York, by zone | `--zip-dir` |
| `download-ferc714` | total of PJM, or of ISO-NE with `--region ISONE` | `--raw-dir` |
| `download-ieso` | Ontario, or its ten zones with `--kind zonal` | `--raw-dir` |
| `download-eia930` | PJM, by transmission zone, from 18 September 2018 | `--raw-dir` |
| `download-pjm` | PJM, by transmission zone, from Data Miner | `--raw-dir` |

All five take `--years`, the folder for the source's files, and `--out`. All three are required.

`download-pjm` reads your subscription key from the environment variable `PJM_DATAMINER_KEY`, and `--pause` sets the
seconds between requests (10 by default). PJM's terms allow internal use only: don't publish the data or anything
derived from them.

## Train networks

[Training the networks](training.md) shows the order of the steps. `--seeds` is the number of networks to train and
average, from the random seeds 0, 1 and so on.

### train-baseline

| Option | Default | Meaning |
|---|---|---|
| `--load` | required | New York's load, from `download-nyiso` |
| `--temperature` | required | New York's temperatures |
| `--years` | all with load and temperature | training years |
| `--seeds` | 3 | number of networks |
| `--out` | required | the network, `.network.json` |

### download-stock

Downloads NREL's simulated load for New York. `train-buildings` also does this itself.

| Option | Default | Meaning |
|---|---|---|
| `--stock` | required | `resstock` or `comstock` |
| `--upgrade` | `1` for ResStock, `1,8` for ComStock | upgrades, joined by commas |
| `--cache-dir` | required | folder for the files |

### county-increase

Adds or replaces the rows of one upgrade in the table of added load by county.

| Option | Default | Meaning |
|---|---|---|
| `--stock` | required | `resstock` or `comstock` |
| `--upgrade` | required | one upgrade's number |
| `--cache-dir` | required | folder for NREL's files |
| `--table` | required | the table to change, such as `src/data/county_increase.csv` |

### train-buildings

| Option | Default | Meaning |
|---|---|---|
| `--stock` | required | `resstock` or `comstock` |
| `--upgrade` | `1` for ResStock, `1,8` for ComStock | upgrades whose added load is summed; they must apply to different buildings |
| `--cache-dir` | required | folder for NREL's files |
| `--temperature` | required | New York's temperatures, with 2018 |
| `--seeds` | 3 | number of networks |
| `--out` | required | the network, `.network.json` |

### train-region

| Option | Default | Meaning |
|---|---|---|
| `--region` | required | `ISONE`, `IESO`, `PJM`, `PJM_East` or `PJM_Rest` |
| `--load` | required | the region's load, from `download-ferc714`, `download-ieso` or, for PJM's two regions, `download-eia930` |
| `--temperature` | required | temperatures of the neighbors' zones |
| `--years` | ISO-NE 2006-2019, Ontario 2003-2019, PJM 2014 and 2016-2019, PJM's two regions 2018-2019 | training years |
| `--seeds` | 3 | number of networks |
| `--out` | required | the network, `.network.json` |

### pjm-share

Fits `PJM_East`'s share of PJM's load.

| Option | Default | Meaning |
|---|---|---|
| `--load` | required | PJM's load by zone, from `download-eia930` |
| `--temperature` | none | temperatures of the neighbors' zones; without them, the share doesn't depend on temperature |
| `--term` | `cooling` | how temperature enters: `cooling` uses how hot each region is, `season` the difference between the two regions in each season |
| `--cooling-base` | 18 | temperature above which it counts as hot, in °C |
| `--until` | none | first day to leave out, such as `2026-07-01` |
| `--year` | 2019 | year whose level of the share is used |
| `--out` | required | the share, `.json` |
