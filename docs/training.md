# Training the networks

You need this page only to train networks yourself: on another set of temperatures, on other years, or for another
building upgrade. To use the published networks, see [Temperatures and networks](temperatures.md).

Training needs load and temperature for the same hours. The temperatures must follow the actual weather of each date, so
use observations, a reanalysis, or a climate simulation that reproduces the past weather. Predict later with
temperatures of the same kind.

The current networks were trained on ERA5. The scripts of
[temperature-correction](https://github.com/acorn-model/temperature-correction) extract ERA5's temperature for the same
zones. In the examples, `<NY temperatures>` stands for a file of the zones A to K, and `<neighbor temperatures>` for one
of the neighbors' zones.

## New York's baseline

Download NYISO's load and train the network on the years that have both load and temperature:

```
julia --project=. -m NYLoadModel download-nyiso --years 2002-2019 --zip-dir data/nyiso/zips \
    --out data/nyiso/load.parquet
julia --project=. -m NYLoadModel train-baseline --load data/nyiso/load.parquet \
    --temperature <NY temperatures> --out models/baseline.network.json
```

`--years` trains on fewer years, for example to keep one for testing. The last training year sets the level of demand
that the network predicts.

## Homes and commercial buildings

The networks train on NREL's simulated load for the weather of 2018, so the temperatures must cover 2018. The command
downloads NREL's files to `--cache-dir` on first use:

```
julia --project=. -m NYLoadModel train-buildings --stock resstock --cache-dir data/nrel \
    --temperature <NY temperatures> --out models/resstock_up01.network.json
julia --project=. -m NYLoadModel train-buildings --stock comstock --cache-dir data/nrel \
    --temperature <NY temperatures> --out models/comstock_up01_08.network.json
```

**Another upgrade.** NREL simulates many upgrades, such as other heat pumps or better insulation. Choose one with
`--upgrade`. Before you train, add its rows to the table of added load by county:

```
julia --project=. -m NYLoadModel county-increase --stock comstock --upgrade <n> --cache-dir data/nrel \
    --table src/data/county_increase.csv
```

The table already holds ResStock upgrade 1 and ComStock upgrades 1, 8, 31 and 32. `--upgrade 1,8` adds the load of two
upgrades. Join only upgrades that apply to different buildings, or some buildings count twice.

## The neighbors

```
julia --project=. -m NYLoadModel download-ferc714 --years 2006-2019 --raw-dir data/ferc714 --region ISONE \
    --out data/ferc714/isone.parquet
julia --project=. -m NYLoadModel download-ferc714 --years 2006-2019 --raw-dir data/ferc714 \
    --out data/ferc714/pjm.parquet
julia --project=. -m NYLoadModel download-ieso --years 2002-2019 --raw-dir data/ieso --out data/ieso/ontario.parquet

julia --project=. -m NYLoadModel train-region --region ISONE --load data/ferc714/isone.parquet \
    --temperature <neighbor temperatures> --out models/ISONE.network.json
julia --project=. -m NYLoadModel train-region --region PJM --load data/ferc714/pjm.parquet \
    --temperature <neighbor temperatures> --out models/PJM.network.json
julia --project=. -m NYLoadModel train-region --region IESO --load data/ieso/ontario.parquet \
    --temperature <neighbor temperatures> --out models/IESO.network.json
```

By default each network trains on the years in [the neighbors' table](neighbors.md#regions). For the split of PJM, see
[PJM in two regions](neighbors.md#pjm-in-two-regions).

`download-pjm` reads PJM's load by zone from its Data Miner service. You don't need it for the model. PJM's terms allow
internal use only, so its data, and networks trained on them, must not be published.

## How a network is trained

- Two hidden layers of 100 units, trained with the Adam method.
- A random tenth of the hours is held back, and training stops when the fit to them no longer improves.
- Three networks are trained from different random starts, and their predictions are averaged. `--seeds` sets the
  number.

The files are `.network.json`: plain text with the weights, the inputs, the training years and the date.
`NYLoadModel.load_model` reads them.

## Test a network on a year it hasn't seen

`scripts/holdout_baseline.jl` trains the baseline without one year and prints its errors for that year, for New York and
for each zone:

```
julia --project=. scripts/holdout_baseline.jl data/nyiso/load.parquet <NY temperatures> 2016
```

[Accuracy](accuracy.md) gives the results for the published networks.

## Publish a new set

For maintainers. `published_path` reads the files that `Artifacts.toml` names. To replace them, put each set of files in
a folder with a `NOTICE.md` that gives its sources and terms, then run:

```
julia --project=. scripts/publish_artifacts.jl <release tag> <folder for the archives> \
    ny_networks=<folder> neighbor_networks=<folder>
```

It writes one archive per folder and updates `Artifacts.toml`. Create the GitHub release with that tag, upload the
archives, and commit `Artifacts.toml` with a new package version.
