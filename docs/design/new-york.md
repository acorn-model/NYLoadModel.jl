# Design: New York's load

This page gives the reasons behind the baseline and the heat pump components, and the tests behind each choice. You
don't need it to use the model.

The tests on this page used the older networks or networks trained on airport temperatures, as each says.
[Accuracy](../accuracy.md) gives the scores that users need.

## No past load in the baseline

A network can also take the mean load of each of the previous two days as inputs. In a simulation there is no observed
load, so the network's own output comes back as its next input.

In a test on 2016, this went wrong in two ways:

- weekdays had 76 MW less load than weekends, against 1,520 MW more in the observed load;
- when the day of the week was added as an input, the predicted load of two of six networks kept growing through the
  year.

The baseline network has each zone's mean temperature over the past 24 hours instead. The table gives the error of New
York's hourly load, as the mean over three networks. The network with past load ran on its own output, as in a
simulation.

| Year left out | The baseline network | Without the year as an input | With past load as inputs |
|---|---|---|---|
| 2016 | 1.98% | 2.71% | 5.00% |
| 2019 | 2.34% | 4.43% | 4.97% |

The tests used airport temperatures and load for 2004 to 2019. The results are in `experiments/day_of_week/`, and the
scripts are at the tag `python-final`.

## The day of the week and the year

The day of the week is an input, as in the network for New York of Doering, Anderson and Steinschneider (2023,
https://doi.org/10.1093/ooenergy/oiad003).

The year is an input because demand changed from 2002 to 2019. It stays at the last training year in every prediction,
so that weather years differ only by their weather.

Weekdays and holidays come from the calendar of 2019 for all weather years, because ACORN gives every weather year the
dates of 2019. On that calendar, the hottest day of 1983, a Saturday, becomes a Tuesday. This raises its peak from 28.7
to 31.8 GW, with the older networks.

## One network for each building sector

One network for homes and one for commercial buildings are trained on the sum over all building types, since all types
of a sector are spread over the zones in the same way here.

**Temperature.** The networks train on a New York temperature that weights each zone by its share of the added load.
They predict each zone from that zone's own temperature.

**Size of each zone's load.** A factor for each zone makes its total in 2018 equal NREL's. The zones' shares can't serve
as factors: a cold zone's share is already larger because of its climate, and the network responds to its cold weather
again. With shares as factors, New York City would get 13.1% of the residential load instead of 19.1%.

**Shares.** A county's share is the electricity that the upgrade adds there, from NREL's results for each sample
building. Counting sample buildings instead would ignore that an apartment adds less load than a house. A dwelling in
New York City adds 3,120 kWh a year on average, and one elsewhere 7,700 to 11,850 kWh.

**Commercial buildings use winter totals.** Their factors match January, February and December only. Over the whole
year, the savings from cooling and fans hide much of the added heating, and some zones' totals are near zero.

**Time.** NREL's times are read as standard time all year, at the end of each 15-minute step. This was checked in
ComStock's files, not in ResStock's.

## Heat pumps for commercial buildings

ComStock 2024 release 1 has no single upgrade that puts heat pumps, and nothing else, into all buildings that can take
them. The model joins two:

- upgrade 1, heat pump rooftop units, for buildings with packaged single-zone air conditioners (43% of buildings);
- upgrade 8, heat pump boilers, for buildings heated by gas boilers (26%).

No sample building takes both. The other 31% take neither.

The table gives the change in electricity use in the weather of 2018, in TWh, with two other upgrades for comparison:

| Upgrade | Year | Jan, Feb, Dec | Heating | Cooling | Fans |
|---|---|---|---|---|---|
| 1 | 0.11 | 1.07 | 1.89 | -0.77 | -1.02 |
| 8 | 4.62 | 2.60 | 4.51 | 0.00 | 0.01 |
| 1 and 8, the default | 4.73 | 3.67 | 6.39 | -0.77 | -1.01 |
| 32, heat pumps with ventilation measures | 2.39 | 2.48 | 4.54 | -1.68 | -1.07 |
| 31, heat pumps with insulation, windows and lighting | -1.52 | 1.62 | 4.51 | | |

Upgrades 31 and 32 mix heat pumps with measures that save electricity. An electrification level would scale those
savings too.

## The same upgrades in every scenario

Scenarios vary how much is electrified. The upgrades give the hourly shape and the response to temperature, and the
level gives the size.

Levels match a target's annual energy. The peaks can differ.

## Known limits

1. **Water heating** is not modeled.
2. **One network for all zones.** New York City's buildings respond to temperature as the state's do on average.
3. **Newer NREL releases** exist for both sectors, and the networks have not been trained on them.
4. **Rooftop solar.** NYISO's load is probably net of the rooftop solar installed by 2019. ACORN subtracts rooftop solar
   too, so some may be counted twice.
