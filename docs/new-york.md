# New York's load

This page shows how to build New York's hourly load by zone from temperatures and trained networks, and describes the
files that come out. The examples use the files of the current release, unpacked in `data/` ([Temperatures and
networks](temperatures.md)).

## Write the series

`build` writes one file for each component and weather year:

```
julia --project=. -m NYLoadModel build --temperature data/zonal_T2C_historical_1980_2019.csv --years 1994,2012 \
    --series-dir data/series --config-dir data/load_config \
    --baseline-model data/baseline.network.json \
    --resstock-model data/resstock_up01.network.json --resstock-level 1 \
    --comstock-model data/comstock_up01_08.network.json --comstock-level 1 --ev
```

It writes only the components whose model you give, and the electric vehicles with `--ev`.

`--years` takes a year, a range or a list, such as `1981-2000,2005`, or `all` for every year that the temperatures cover
in full. For the published historical file, `all` gives 1981 to 2019: the first hour of 1980 is missing.

**Set `--resstock-level` and `--comstock-level`.** Their default is 0, which writes series of zeros.

- With a level of 1, the series hold full adoption. You choose the level later, in ACORN's `load_scaling`, and one set
  of series serves every scenario.
- With another level, the series hold the scaled load. It can differ by zone: give a CSV file with the columns `zone`
  and `level`.

Don't apply a level twice. If it is in the series, set ACORN's `load_scaling` to 1 for `res` and `com`.

## Options

| Option | Default | Meaning |
|---|---|---|
| `--temperature` | required | hourly temperature by zone |
| `--years` | required | weather years |
| `--series-dir` | required | folder for the series |
| `--config-dir` | none | folder for the bus tables, which are written only if you give it |
| `--baseline-model`, `--resstock-model`, `--comstock-model` | none | the networks |
| `--resstock-level`, `--comstock-level` | 0 | electrification level: one number, or a CSV file by zone |
| `--calendar-year` | 2019 | year whose weekdays, holidays and, for vehicles, clock changes are used; `own` for each weather year's own |
| `--baseline-year` | last training year | the baseline network's year input |
| `--ev` | off | also write the electric vehicles |
| `--ev-fleet` | 3,000,000 vehicles | the number of vehicles, or a CSV file with the columns `zone` and `vehicles` |
| `--ev-basis` | `trailing24` | the temperature that sets each hour's charging, below |
| `--ev-extrapolation` | `linear` | beyond -20 and 40 °C: `linear` extends the curves, `clamp` holds their end values |
| `--ev-profiles` | the package's | charging profiles in kW per 100,000 vehicles, from `ev-profiles` |

## Electric vehicles

- **Fleet.** One number for `--ev-fleet` is split over the zones in the proportions of `src/data/ev_fleet.csv`.
- **Temperature.** `trailing24` is the mean of the hour and the 23 hours before it, `hourly` the hour's own temperature,
  and `local_day` the mean of its day in Eastern Standard Time. With `local_day` the load can jump at
  midnight, standard time.
- **Mileage.** The package's profiles are for 25 miles a day. To use another mileage, get EVI-Pro Lite's files for it
  from NREL's API and convert them:

```
julia --project=. -m NYLoadModel ev-profiles --dir <folder of EVI-Pro Lite files> --mean-dvmt 35 \
    --out data/ev_profiles_35.csv
```

## The files it writes

**Series**, in `--series-dir`: `load_baseline_<year>.csv`, `load_resstock_<year>.csv`, `load_comstock_<year>.csv` and
`load_ev_<year>.csv`. Each has 8,760 rows.

| Column | Meaning |
|---|---|
| `datetime` | the start of the hour, in UTC, with the dates of 2019 |
| `A` to `K` | load of the zone, in MW |

The rows are the weather year's hours in UTC, without 29 February. Only the date label is from 2019.

**Summary**, `load_summary.csv` in the same folder: `year`, `component`, `twh` (annual energy) and `peak_mw` (highest
hour, summed over the zones).

**Bus tables**, in `--config-dir`: `load_baseline_config.csv`, `load_resstock_config.csv` and
`load_comstock_config.csv`. They spread each zone's load over ACORN's buses, the points of the grid model where load is
drawn.

| Column | Meaning |
|---|---|
| `zone`, `bus_id` | the zone and the bus |
| `participation_factor` | the bus's share of the zone's load; the shares of a zone sum to 1 |
| `total_zonal` | the zone's mean annual energy over the years built, in MWh |
| `load_MW`, or `bus_load_MW` for the buildings | the bus's share of `total_zonal`, in MWh despite the column's name |
| `Name` | a label for the row |

ACORN uses `zone`, `bus_id` and `participation_factor`. There is no table for electric vehicles: an ACORN run keeps its
own `load_ev_config.csv`.

## In ACORN

Put the series in the folder that ACORN's `TIMESERIES_DIR` names, and the bus tables in the run's `config/load/`. Set
the levels in the run's `load_scaling`, whose keys are `base`, `res`, `com` and `ev`. [ACORN's inputs
page](https://github.com/acorn-model/ACORN.jl/blob/main/docs/inputs.md) describes these files.

## From Julia

The same steps, one function at a time:

```julia
using NYLoadModel, DataFrames

temperature = NYLoadModel.read_zonal_temperature("data/zonal_T2C_historical_1980_2019.csv")
hours = NYLoadModel.standard_hours(1994)

baseline = NYLoadModel.load_model("data/baseline.network.json")
homes = NYLoadModel.load_model("data/resstock_up01.network.json")

base = NYLoadModel.predict(baseline, temperature; times=hours, calendar_year=2019)
full = NYLoadModel.predict(homes, temperature; times=hours, calendar_year=2019)
some = NYLoadModel.apply_levels(full, NYLoadModel.statewide(0.4))     # 40% of full adoption in every zone

fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), 1_000_000)    # one million vehicles
cars = NYLoadModel.EVModel(NYLoadModel.ev_curves(), fleet)
charging = NYLoadModel.predict(cars, temperature; times=hours, calendar_year=2019)
```

Each result has a `time` column in UTC and one column per zone, in MW. `NYLoadModel.build` writes ACORN's files.

`predict` uses the weather year's own calendar unless you pass `calendar_year=2019`, as `build` does.
