# Accuracy

The networks that are trained on observed load were tested on years left out of their training: New York's baseline,
ISO-NE's and PJM's. The heat pump networks were compared with NREL's simulations, since no observed load has that many
heat pumps.

## How the tests work

Each test trains the network without one year, predicts that year from its temperatures, and compares every hour with
the observed load.

- **Error** is the mean absolute error of the hourly load, in percent of the observed load.
- **Bias** is the mean error in percent of the mean load. It is positive when the network predicts too much.
- **R²** is the share of the variation from hour to hour that the network reproduces.

2016 has years of data on both sides. 2019 is the harder test: the network has seen no later year, so it can't know how
demand changed.

## New York

The error for the year 2016 depends on the temperatures that the network was trained and tested on:

| Temperatures | Error | Networks |
|---|---|---|
| ERA5 | 1.8% | the current networks, release `inputs-2026-12-22` |
| TGW, uncorrected | 2.2% | the older networks, release `data-2026-12-18` |

The repository records a more detailed test with temperatures from one airport in each zone, and load for 2004 to 2019.
Three networks were trained from different random starts. The table gives the mean of their scores. The mean of their
predictions does better: its error was 1.85% in 2016.

| | 2016 left out | 2019 left out |
|---|---|---|
| Error | 1.98% | 2.34% |
| Bias | +0.20% | +0.89% |
| R² | 0.982 | 0.973 |
| Bias in the 100 hours of highest load | -0.7% | -1.8% |

The networks also reproduce the week. In 2016, weekdays had 1,520 MW more load than weekends on average, and the
networks gave 1,508 MW. A network with the load of the previous two days as inputs gave -76 MW ([the design
notes](design/new-york.md#no-past-load-in-the-baseline) explain why).

By zone, in the same test:

| Zone | 2016: error | 2016: bias | 2016: R² | 2019: error | 2019: bias | 2019: R² |
|---|---|---|---|---|---|---|
| A | 2.4% | -0.4% | 0.95 | 5.3% | +4.8% | 0.80 |
| B | 2.7% | +0.4% | 0.97 | 3.4% | +0.7% | 0.93 |
| C | 2.5% | +0.6% | 0.96 | 3.6% | +2.0% | 0.92 |
| D | 6.5% | +3.6% | 0.44 | 6.3% | -5.7% | 0.61 |
| E | 4.8% | +1.8% | 0.89 | 4.3% | -1.6% | 0.91 |
| F | 3.0% | -0.6% | 0.95 | 4.6% | +2.5% | 0.89 |
| G | 3.1% | +0.1% | 0.97 | 3.6% | +1.1% | 0.95 |
| H | 5.6% | -0.6% | 0.91 | 5.8% | -1.4% | 0.91 |
| I | 3.4% | +1.2% | 0.97 | 3.3% | -0.2% | 0.96 |
| J | 2.3% | -0.2% | 0.98 | 2.5% | +0.6% | 0.98 |
| K | 3.0% | +0.3% | 0.98 | 3.8% | 0.0% | 0.97 |

- Zone D is the weakest. Its error in 2016 ranged from 3% to 12% among the three networks.
- The errors of single zones partly cancel in the total for New York.
- New York City (J) has the smallest error in both years.

The full tables are in `experiments/day_of_week/`. [Training the
networks](training.md#test-a-network-on-a-year-it-hasnt-seen) shows how to run such a test.

## The neighbors

These tests used the older networks, with uncorrected TGW temperatures. The repository records none for the current
ones.

| Region | 2016: error | 2016: bias | 2016: R² | 2019: error | 2019: bias | 2019: R² |
|---|---|---|---|---|---|---|
| ISO-NE | 2.7% | +0.6% | 0.97 | 3.4% | +1.8% | 0.94 |
| PJM | 2.9% | +0.5% | 0.96 | 3.0% | +1.5% | 0.96 |

For PJM in two regions, each month from July to December 2019 was left out in turn. The error was 4.0% for `PJM_East` and
2.9% for `PJM_Rest`. The form of the split was chosen on those same months, so new months may do worse.

This page doesn't give scores for Ontario's network.

## Heat pumps

| Component | Test | Model | NREL |
|---|---|---|---|
| Residential | highest hour of 2018 at full adoption | 69.4 GW | 69.7 GW |
| Commercial | energy added in 2018 at full adoption | 4.6 TWh | 4.7 TWh |

The residential energy of 2018 equals NREL's by construction. The residential test is for the older networks, the
commercial one for the current networks.

New York City is the weak point of the commercial component. The older networks give it 29% of the energy added over the
year, against 33% in NREL's simulations, because all zones share one network.

These tests compare the networks with NREL's simulations, so they don't show the errors of the simulations.

## What the tests don't cover

- **Hotter or colder weather than in training.** A warmer climate has hours that no test covers.
- **High levels of electrification.** There is no observed load to compare with.
- **Electric vehicles.** The charging curves are NREL's, and they have not been compared with measured charging.
- **Demand after 2019.** The baseline stays as in 2019.
