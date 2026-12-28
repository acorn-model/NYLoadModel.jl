# Design: electric vehicles

Each hour of the day and type of day has a smooth curve (a natural cubic spline) through NREL's seven temperatures. A
zone's load is the curve's value times its fleet.

## Averaging the 15-minute steps

NREL gives the load of a fleet every 15 minutes, in kW. The model averages each hour's four steps. Summing them would
make the load four times too large.

ACORN's example series for 1983 (`load_ev_1983.csv`) was made that way. It has 44.3 TWh a year, against 11.1 TWh for
this package's series with the same fleet, in TGW's uncorrected weather of 1983.

## Which temperature sets the charging

NREL's profiles are for a day at one temperature. The model has to choose a temperature for each hour:

| Choice | `--ev-basis` | Effect |
|---|---|---|
| mean of the hour and the 23 before it | `trailing24`, the default | charging replaces the energy of the past day's driving, and the load changes smoothly |
| the hour's own | `hourly` | charging at night follows the coldest hours |
| mean of the day in Eastern Standard Time | `local_day` | the load can jump at midnight, standard time |

The choice matters little for a year: in 1982 to 2019, the mean energy is 11.05 to 11.07 TWh a year, and the mean peak
3.38 to 3.42 GW, with the temperatures of release `inputs-2026-12-18b`. In the coldest week of 1994, the default gives
less load overnight and more in the evening than the hour's own temperature does.

## Beyond the range of NREL's profiles

Below -20 °C and above 40 °C, the curves go on in a straight line. The alternative, `clamp`, holds the end value.
Charging then stops rising in the coldest hours, which are the ones that matter for reliability in winter.

In the temperatures of release `inputs-2026-12-18b` for 1982 to 2019, the 24-hour mean temperature was below -20 °C in
0.5% of the zone hours, and never above 40 °C.

## Clock time

NREL's profiles come from drivers' travel, which follows the clock. The curves are therefore read at the hour on New
York's clocks, which move to daylight saving time from March to November. With `--calendar-year 2019`, the clocks change
on 2019's dates in every weather year.

Holidays count as the weekday they fall on.

## The level

The level is a multiple of the series' fleet and has no upper limit, unlike the building levels. The default fleet of
3,000,000 vehicles uses about 3,700 kWh a vehicle each year.

A scenario can need more. In NREL's Electrification Futures Study, with high electrification and moderate technology,
New York's light-duty vehicles add 25.0 TWh by 2040, more than twice the default series. If the level stopped at 1, the
rest would go to the baseline and take its hourly shape.
