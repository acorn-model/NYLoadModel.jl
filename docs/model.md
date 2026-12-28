# How the load is modeled

New York's load in each hour and zone is the sum of four components: the baseline, the load that heat pumps add in
homes, the load that they add in commercial buildings, and the charging of electric vehicles. Each neighbor's load is
one series.

The files and ACORN's settings use a short name for each component:

| Component | Series file | Key in ACORN's `load_scaling` |
|---|---|---|
| Baseline | `load_baseline_<year>.csv` | `base` |
| Residential (heat pumps in homes) | `load_resstock_<year>.csv` | `res` |
| Commercial (heat pumps in commercial buildings) | `load_comstock_<year>.csv` | `com` |
| Electric vehicles | `load_ev_<year>.csv` | `ev` |

## Baseline

The baseline is all electricity use, with demand as in 2019 and no further electrification.

One neural network predicts the load of all 11 zones at once. It was trained on NYISO's hourly load by zone for 2002 to
2019, with the temperatures of the same hours. Its inputs are:

| Input | Detail |
|---|---|
| Temperature | each zone's temperature in the hour, in °C |
| Earlier temperature | each zone's mean temperature over the 24 hours before |
| Hour and day of the year | in UTC |
| Day of the week | in New York time |
| Holiday | 1 on US federal holidays, 0 otherwise |
| Year | the calendar year |

The year lets the network learn how load changed from 2002 to 2019. When you predict, the year stays at 2019, the last
training year. Every weather year is then predicted for the same level of demand, and years differ only by their
weather.

The network takes no past load. A prediction therefore needs no starting values, and an error in one hour doesn't carry
over to the next.

## Heat pumps in homes and commercial buildings

NREL's ResStock and ComStock simulate the electricity use of samples of buildings, before and after an upgrade. An
upgrade is a change to a building's equipment, such as a heat pump in place of a furnace. The networks are trained on
the electricity that the upgrade adds in the NYISO region, hour by hour, in the weather of 2018.

| Component | Upgrade | NREL's data | Added in 2018 weather if every building that can take it had it |
|---|---|---|---|
| Residential | ENERGY STAR air-source heat pumps with electric backup | ResStock 2024 release 2, upgrade 1 | 58.4 TWh |
| Commercial | heat pump rooftop units, and heat pump boilers, both with electric backup | ComStock 2024 release 1, upgrades 1 and 8 | 4.7 TWh |

The two commercial upgrades apply to different buildings. Together they cover 69% of the commercial buildings; the rest
take neither.

The added load can be negative. The commercial rooftop units use less electricity for cooling and fans than the air
conditioners they replace, so the commercial component lowers the load in summer.

Each sector has one network, trained on New York's total. To predict a zone, the network takes that zone's own
temperature, and its output is multiplied by a factor. The factor makes the zone's total in 2018 equal the total of
NREL's buildings in the zone's counties: over the whole year for homes, and over January, February and December for
commercial buildings.

The inputs are the temperature, its mean over the 24 hours before, the hour, the day of the year, the day of the week
and holidays. There is no year.

## Electric vehicles

NREL's EVI-Pro Lite gives the charging of a fleet through a weekday and a weekend day, at seven daily temperatures from
-20 to 40 °C. The package holds its output for 100,000 light-duty vehicles that drive 25 miles a day on average.

For each hour of the day and type of day, the model draws a smooth curve of charging against temperature. A zone's load
is the curve's value at the zone's temperature, times the zone's number of vehicles. Three choices matter:

- The temperature is the mean of the hour and the 23 hours before it, since charging replaces the energy of the past
  day's driving.
- Below -20 °C and above 40 °C, the curves go on in a straight line.
- Hours of the day are those of New York's clocks, with daylight saving time, since drivers follow the clock.

The default fleet has 3,000,000 vehicles, split over the zones as in `src/data/ev_fleet.csv`. [New York's
load](new-york.md) shows how to change it.

## What an electrification level means

A level says how much of a component to count.

| Component | Level of 1 | Range |
|---|---|---|
| Residential, commercial | every building that can take the upgrade has it | 0 to 1 |
| Electric vehicles | the fleet that the series was written for | 0 or more: 2 is twice as many vehicles |
| Baseline | demand as in 2019 | above 0: 1.1 raises every hour by 10% |

A level scales every hour by the same factor. A residential level of 0.4 gives 40% of the load that full adoption adds,
with the same hourly pattern. A commercial level of 1 puts heat pumps in 69% of the commercial buildings, the ones that
can take them. [Electrification levels](levels.md) shows how to choose one.

## The calendar

ACORN labels every weather year with the dates of 2019. The series written for it therefore take the days of the week
and the holidays of 2019 in every weather year: 15 January is a Tuesday in all of them. The vehicles' charging also
moves with the clocks on 2019's dates. Leap days are left out, so a year has 8,760 hours.

From Julia, `predict` uses the weather year's own calendar unless you pass `calendar_year=2019`.

## The neighbors

ISO-NE, PJM and Ontario have one network each, for the region's total load. A region's network has the same kinds of
input and the same structure as New York's baseline network, but it predicts one load and is trained on that region's
load. Its temperature is one series, the mean over the region weighted by population. [The neighbors'
load](neighbors.md) gives the training years, the split of PJM in two, and the neighbors' electric vehicles.

## Limits of the model

- The baseline network was trained on years with little electrification. Raising the baseline doesn't add electric
  heating; use the residential and commercial components.
- Nothing after 2019 is in the baseline: no new large loads, efficiency gains or changes in habits. NYISO's load is
  measured on the transmission system, so we assume that it is net of the rooftop solar installed by 2019.
- Temperatures outside the training range are an extrapolation, and no test covers them. This applies to the hottest
  hours of a warmer climate.
- Temperature is the only weather. Humidity, wind and sunlight affect load, and the networks don't take them.
- The buildings of a sector respond to temperature in the same way in every zone. New York City has more apartments than
  the rest of the state, which only its factor reflects.
- Water heating is not in the heat pump components.
- Charging is the average behavior of a fleet. It doesn't respond to prices, and a holiday counts as the weekday it
  falls on.
- The predictions are a best estimate, with no range of uncertainty. Each network is the mean of three, trained from
  different random starts.

[Accuracy](accuracy.md) gives the errors against observed load.
