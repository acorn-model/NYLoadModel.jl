# The neighbors' load

New York trades with New England (ISO-NE), PJM and Ontario (IESO). This page shows how to build the hourly load of each
from temperatures and trained networks.

## Regions

| Region | Trained on | Years |
|---|---|---|
| `ISONE` | ISO-NE's total load, FERC Form 714 | 2006 to 2019 |
| `PJM` | PJM's total load, FERC Form 714 | 2014, and 2016 to 2019 |
| `IESO` | IESO's Ontario Demand | 2003 to 2019 |

Each region has one network, which takes one temperature: the mean over the region's zones, weighted by population. The
weekdays are in Eastern time. The holidays are the US federal ones, or Ontario's for `IESO`.

The year stays at 2019 when you predict, so demand is as in 2019 in every weather year.

PJM's training leaves out the years before 2014, when its territory was still growing, and 2015, whose reported load is
too low.

## Write the series

Download and unpack `neighbor_networks.tar.gz` and `neighbor_temperature_<experiment>.tar.gz` from the current release
([Temperatures and networks](temperatures.md)). Use the same dataset and hours as for New York, whichever dataset that
is. Then:

```
julia --project=. -m NYLoadModel region-series \
    --temperature data/T2_zones_historical_1980_2019.parquet --years 1994 \
    --model data/ISONE.network.json data/PJM.network.json data/IESO.network.json \
    --pjm-share data/pjm_share.json --out-dir data/neighbors
```

| Option | Default | Meaning |
|---|---|---|
| `--temperature` | required | hourly temperatures of the neighbors' zones |
| `--model` | required | one or more region networks; their columns come out in this order |
| `--years` | required | weather years, or `all` |
| `--out-dir` | required | folder for the files |
| `--pjm-share` | none | splits PJM into `PJM_East` and `PJM_Rest` |
| `--calendar-year` | 2019 | year whose weekdays and holidays are used; `own` for each weather year's own |
| `--network-year` | each network's last training year | the networks' year input |

It writes, for each weather year, `neighbor_load_<year>.csv`: a `datetime` column in UTC with the dates of 2019, then
one column per region, in MW. `neighbor_load_summary.csv` holds each year's energy (TWh) and peak (MW).

A run of ACORN with modeled neighbors (`neighbors: "modeled"`) reads the columns `ISONE`, `PJM_East`, `PJM_Rest` and
`IESO`.

## PJM in two regions

PJM is split in two because only its eastern part borders New York.

- **`PJM_East`**: the transmission zones AECO, BGE, DPL, JCPL, PECO, PEPCO, PSEG and RECO.
- **`PJM_Rest`**: the other 12.

With `--pjm-share`, `PJM_East`'s load is PJM's total times a share, and `PJM_Rest` is the remainder. The share depends on
the month, the hour, the type of day and how hot each region is. It was fitted on the load by transmission zone that EIA
publishes (Form EIA-930), and is that of 2019. `PJM_East`'s part has shrunk since, from 25.1% of the energy in 2019 to
23.3% in 2025.

`pjm-share` fits the share again, for example for another year:

```
julia --project=. -m NYLoadModel download-eia930 --years 2018-2026 --raw-dir data/eia930 \
    --out data/eia930/pjm_zones.parquet
julia --project=. -m NYLoadModel pjm-share --load data/eia930/pjm_zones.parquet --until 2026-07-01 \
    --temperature <neighbor temperatures> --year 2025 --out data/pjm_share_2025.json
```

You can also train a network for each of the two regions, with `train-region --region PJM_East` and `PJM_Rest`. In tests
on July to December 2019, the share did better for `PJM_East`: its hourly error was 4.0%, against 4.9% for a separate
network ([the neighbors' design notes](design/neighbors.md)).

## The neighbors' electric vehicles

The networks hold no growth in charging after 2019. `neighbor_ev` and `write_neighbor_ev` write it as separate files,
from NREL's Electrification Futures Study (EFS). They are Julia functions, without a command.

First download the profiles of the states, New York included:

```
julia --project=. -m NYLoadModel download-efs --dir data/efs \
    --state NY,CT,MA,ME,NH,RI,VT,NJ,DE,MD,PA,OH,WV,VA,IL
```

Then, in Julia, write the files beside each `neighbor_load_<year>.csv`:

```julia
using NYLoadModel

states = [
    "ISONE" => ["CT", "MA", "ME", "NH", "RI", "VT"],
    "PJM_East" => ["NJ", "DE", "MD"],
    "PJM_Rest" => ["PA", "OH", "WV", "VA", "IL"],
]
everyone = ["NY"; reduce(vcat, last.(states))]
profiles = Dict(s => "data/efs/efs_high_moderate_$(lowercase(s)).csv" for s in everyone)

ev = NYLoadModel.neighbor_ev(profiles, states, 2040; pinned=["IESO"])
NYLoadModel.write_neighbor_ev(ev, "data/neighbors", [1994], "data/neighbors")
```

`PJM_East` and `PJM_Rest` don't follow state borders, so this grouping is approximate. Check that it suits your study.

A region's load is the increase that EFS projects for light-duty vehicles from 2018 to the model year, here 2040. It is
the same in every weather year, and follows each state's clocks, with daylight saving time
([why](design/neighbors.md#the-hours-of-efss-charging)).

EFS doesn't cover Ontario. A region in `pinned` takes New York's increase as a fraction of New York's mean load in 2018,
times the region's own mean load in the weather year.

The files are `neighbor_ev_<year>.csv`, with the columns of `neighbor_load_<year>.csv` in MW, and
`neighbor_ev_summary.csv`. ACORN adds them to the modeled neighbors' load with `neighbor_ev: true`.
