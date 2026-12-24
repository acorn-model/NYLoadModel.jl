# Electrification levels

A level sets how much of a component's load is counted. For homes and commercial buildings, 1 means that every building
that can take the heat pumps has them. For electric vehicles, 1 means the fleet that the series was written for. [How
the load is modeled](model.md) explains the components.

The usual way to work is to write the series once at full adoption, then set the levels in ACORN's `load_scaling`. The
`levels` command writes the four levels: `base`, `res`, `com` and `ev`. Choose one of three ways:

| You know | Use |
|---|---|
| the percentage of full heat pump adoption, and of the series' fleet | percentages |
| a scenario of NREL's Electrification Futures Study (EFS) | levels relative to EFS |
| the total hourly demand to match, such as that of a capacity expansion model | a target load |

## Percentages

```
julia --project=. -m NYLoadModel levels --res 40% --com 25% --ev 60% --out data/levels.json
```

This writes `{"base": 1.0, "res": 0.4, "com": 0.25, "ev": 0.6}`. `--ev 240%` is 2.4 times the series' fleet. `--base`
raises or lowers the baseline: `--base 1.1` adds 10%.

Copy the values into `load_scaling` in the run's `simulation.json`.

## Levels relative to EFS

EFS projects electricity use by state and end use for 2020, 2024, 2030, 2040 and 2050. Download one scenario first. The
zip file is about 315 MB:

```
julia --project=. -m NYLoadModel download-efs --electrification High --technology Moderate --dir data/efs
```

`efs` gives a component the energy that EFS adds from 2018 to `--efs-year`, and `efs:2` gives it twice that energy. A
component that you leave out takes `efs`.

```
julia --project=. -m NYLoadModel levels --efs data/efs/efs_high_moderate_ny.csv --efs-year 2030 --res efs:2 \
    --temperature data/zonal_T2C_historical_1980_2019.csv --baseline-model data/baseline.network.json \
    --resstock-model data/resstock_up01.network.json --comstock-model data/comstock_up01_08.network.json \
    --ev-series data/series/load_ev_2012.csv --out data/levels.json
```

- **End uses.** `res` and `com` stand for space heating and cooling and water heating, `ev` for light-duty vehicles.
  Water heating then follows the hourly pattern of the heat pumps, because the networks don't model it. The baseline
  takes the growth of all other end uses, unless you give `--base`.
- **Weather.** EFS uses the weather of 2012, so the temperatures must cover 2012 and the EV series must be the one for
  2012.
- **Scale.** EFS's energy is first multiplied by a factor that makes its total for 2018 equal the baseline's energy in
  2012 weather. `--scale` sets another factor.

## A target load

With `--target`, the levels make New York's annual energy equal that of an hourly series:

```
julia --project=. -m NYLoadModel levels --target target_load.csv --weather-year 2012 \
    --target-columns upstate,downstate \
    --efs data/efs/efs_high_moderate_ny.csv --efs-year 2040 \
    --temperature data/zonal_T2C_historical_1980_2019.csv --baseline-model data/baseline.network.json \
    --resstock-model data/resstock_up01.network.json --comstock-model data/comstock_up01_08.network.json \
    --ev-series data/series/load_ev_2012.csv --out data/levels.json
```

- `--target` is a CSV file of hourly load in MW, such as the demand in a planning model. `--target-columns` lists the
  columns to add up for New York.
- EFS sets how the target's energy is split among the components. The baseline takes the rest.
- `--ev-twh` sets the energy of the electric vehicles instead, for a target whose vehicles don't come from EFS.

The levels match annual energy. They don't match the target's peak or its hourly shape.

## Levels above 1

- `ev` has no upper limit.
- In `levels`, `res` and `com` stop at 1. A percentage above 100% is an error.
- `calibrate`, below, can give a level above 1, and `build` accepts it. Check its output.
- If EFS or a target asks for more than full adoption, the rest of the energy goes to the baseline and takes its hourly
  shape. With EFS and `--base` set to a number, the rest is dropped.

With EFS or a target, `levels` also prints each component's level, annual energy and peak. Check there whether a level
was cut to 1.

## A level for each zone

`calibrate` finds the level at which one building network adds a given energy in one weather year. Use it to build
levels into the series:

```
julia --project=. -m NYLoadModel calibrate --model data/resstock_up01.network.json \
    --temperature data/zonal_T2C_historical_1980_2019.csv --year 2012 --target-twh 12 --out data/levels_res.csv
```

`--target-twh` is a total for New York in TWh, or a CSV file with the columns `zone` and `twh`. Give the result to
`build --resstock-level`.

`calibrate` uses the weekdays and holidays of the weather year itself, while `build` uses those of 2019. The energy of
the series can therefore differ slightly from the target.
