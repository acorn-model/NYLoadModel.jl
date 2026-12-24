# Data sources

This page lists every source, how the package uses it, and its terms. The raw data are not in the repository: the
commands download them. The small tables that the package needs to run are in `src/data/`, and `src/data/PROVENANCE.md`
says how each was made.

| Source | Used for | Command | Terms |
|---|---|---|---|
| NYISO, load by zone | training the baseline | `download-nyiso` | see NYISO's website |
| NREL, End-Use Load Profiles | training the heat pump networks | `download-stock`, `county-increase` | CC BY 4.0 |
| NREL, EVI-Pro Lite | electric vehicles | none; summary in `src/data/` | any purpose, without endorsement |
| NREL, Electrification Futures Study | electrification levels | `download-efs` | see the study's data page |
| FERC Form 714, from PUDL | training ISO-NE's and PJM's networks | `download-ferc714` | CC BY 4.0 |
| IESO, Ontario Demand | training Ontario's network | `download-ieso` | IESO's terms of use |
| EIA, Form EIA-930 | splitting PJM in two | `download-eia930` | public domain |
| PJM Data Miner | nothing in the published model | `download-pjm` | internal use only |
| ERA5 | temperatures of the current networks | none | CC BY 4.0 |
| TGW simulations | example temperatures | none | CC BY 4.0 |

## New York's load

NYISO publishes its hourly load by zone (`palIntegrated`), one zip file a month:
`https://mis.nyiso.com/public/csv/palIntegrated/<YYYYMM01>palIntegrated_csv.zip`.

## Homes and commercial buildings

The heat pump networks use two releases of NREL's End-Use Load Profiles for the U.S. Building Stock, both in the weather
of 2018:

- ResStock 2024 release 2 (`2024/resstock_amy2018_release_2`), upgrade 1;
- ComStock 2024 release 1 (`2024/comstock_amy2018_release_1`), upgrades 1 and 8.

From each, the package reads load every 15 minutes for the NYISO region, and yearly results for New York's sample
buildings:

```
https://oedi-data-lake.s3.amazonaws.com/nrel-pds-building-stock/end-use-load-profiles-for-us-building-stock/<release>/
    timeseries_aggregates/by_iso_rto_region/upgrade%3D<n>/iso_rto_region%3DNYISO/up<n>-nyiso-<building type>.csv
    metadata_and_annual_results/by_state/state%3DNY/parquet/NY_upgrade<n>_metadata_and_annual_results.parquet
```

Newer releases exist: `2025/resstock_amy2018_release_1` and `2024/comstock_amy2018_release_2`, as of December 2026. The
networks have not been trained on them.

> Wilson, E., et al. (2021). End-Use Load Profiles for the U.S. Building Stock [Data set]. DOE Open Energy Data
> Initiative (OEDI); National Renewable Energy Laboratory (NREL). https://doi.org/10.25984/1876417

## Electric vehicles

The charging curves come from [NREL's EVI-Pro Lite API](https://developer.nlr.gov/docs/transportation/evi-pro-lite-v1/):
the load of 100,000 vehicles that drive 25 miles a day on average, every 15 minutes, for a weekday and a weekend day, at
-20 to 40 °C in steps of 10 °C. `src/data/ev_profiles.csv` holds the hourly means, summed over the types of charging.

The API's other settings behind these curves, such as the mix of vehicles and who can charge at home, were not recorded.

No public document gives the source of the number of vehicles by zone in `src/data/ev_fleet.csv`. `build --ev-fleet`
takes your own numbers.

> Wood, E. Evi-Pro Lite API. https://doi.org/10.15483/1855180

The [API's terms](https://developer.nlr.gov/terms/) allow use "for any purpose whatsoever". You may not use the names of
DOE, NLR (NREL's name since December 2025) or the Alliance for Energy Innovation to endorse or promote yourself.

## Electrification scenarios

`download-efs` reads the hourly load profiles of NREL's Electrification Futures Study: https://doi.org/10.7799/1593122.

## The neighbors' load

- **ISO-NE and PJM.** Hourly totals from FERC Form 714, as the Public Utility Data Liberation project (PUDL, Catalyst
  Cooperative) publishes them: table `out_ferc714__hourly_planning_area_demand`, release v2026.12.0, 161 MB. The
  license, CC BY 4.0, requires attribution.
- **Ontario.** IESO's hourly reports, `https://reports-public.ieso.ca/public/Demand/PUB_Demand_<YYYY>.csv`. IESO's terms
  of use, read in December 2026, allow use and copies if each copy carries IESO's copyright notice and a reference to
  the terms.
- **PJM by zone.** The half-yearly files of Form EIA-930, `EIA930_SUBREGION_<year>_<Jan_Jun|Jul_Dec>.csv` at
  `https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/`. Cite them as "Source: U.S. Energy Information
  Administration, Form EIA-930", with the date you downloaded them.

Two sources are not in the published model:

- **PJM Data Miner.** Its API guide (version 15, February 2026) says that its data are "for internal use only" and that
  sharing them, or data "derived from Data Miner is strictly prohibited without a PJM membership". `download-pjm` needs
  your own key.
- **ISO-NE's load by zone.** ISO-NE's website terms warn that "non-personal use may violate copyright".

## Temperatures

The current release has two sources:

> Copernicus Climate Change Service (C3S). ERA5 hourly data on single levels from 1940 to present. Climate Data Store
> (CDS). https://doi.org/10.24381/cds.adbb2d47

> Jones, A. D., Rastogi, D., Vahmani, P., Stansfield, A., Reed, K., Thurber, T., Ullrich, P., & Rice, J. S. (2022).
> IM3/HyperFACETS Thermodynamic Global Warming (TGW) Simulation Datasets [Data set]. Pacific Northwest National
> Laboratory. https://doi.org/10.57931/1885756

Jones et al. (2023, Scientific Data 10, 664, https://doi.org/10.1038/s41597-023-02485-5) describe the TGW simulations.

The older networks used TGW's temperatures, averaged over each New York zone.

The weights of the neighbors' zones come from the Census Bureau's 2010 centers of population, the service territories of
Form EIA-861 for 2019, and GeoNames' `cities15000` table (CC BY 4.0).

## If you publish results

Cite the sources of the components that you use. Each published archive has a `NOTICE.md` with the citations and notices
that belong to its files. Keep it with the files if you share them.
