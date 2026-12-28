# Design: the neighbors' load

This page gives the reasons for the choice of load data for ISO-NE, PJM and Ontario, for the split of PJM, and for the
way their electric vehicles are added. You don't need it to use the model.

The regions are all of ISO-NE, PJM in two parts, and Ontario. A neighbor's load affects how much power it can send to
New York or take from it.

## Which load data

| Region | Used | Not used |
|---|---|---|
| ISO-NE | FERC Form 714's total | ISO-NE's own load by zone: its website terms warn against non-personal use |
| PJM | FERC Form 714's total; Form EIA-930 for the split | Data Miner: PJM's terms forbid sharing data derived from it |
| Ontario | IESO's Ontario Demand | |

With these choices, the networks and the series they predict can be published.

EIA-930 also gives PJM's total, from July 2015. It is about 2% above FERC's.

## Corrections to FERC Form 714

PUDL, which publishes the FERC data, converts all hours to UTC as if they were in standard time. The reader in
`src/ferc714.jl` corrects this, and its docstring gives the evidence:

- **ISO-NE** reports in clock time, so PUDL's hours are an hour late in summer. When the clocks go forward, the reader
  drops the extra row. When they go back, it drops the repeated hour's row and interpolates two hours.
- **PJM** reports in clock time from 2016 on. From 2021 its hours look one hour late again. The reader does not correct
  this, so don't train on PJM's years after 2020 without checking.
- **PJM in 2015** is left out: the totals of January to May are 6 to 21% below those of the years around it.

PJM trains on 2014 and later because its last large addition of territory, EKPC, joined in June 2013.

## Problems in EIA-930's files for PJM

The reader in `src/eia930.jl` starts on 18 September 2018 and treats these values as missing:

- the 25 hours of the day when the clocks go back, in most years;
- RECO's zeros, which last about a week at a time from March 2021 to May 2023;
- 25 implausible values, most of them one-hour spikes or dips, such as 142,142 MW in COMED.

RECO, less than 1% of `PJM_East`'s load, also repeats the same value for long stretches. Those values are kept.

## Splitting PJM

EIA-930 gives PJM's load by zone from September 2018 and the temperatures of the older networks end in 2019, so only 15
months had both load and temperature. That is short for training a network. Four ways to get each region's load were
compared:

- **A**: a network for each region, trained on those 15 months;
- **B0**: the PJM network's total times `PJM_East`'s share, by month, hour and type of day;
- **B1**: B0 with a term for the temperature difference between the regions, by season;
- **B2**: B0 with a term for how far each region is above 18 °C. This is the default, `--term cooling`.

The table gives the errors for July to December 2019, with each month left out of the training in turn:

| Way | `PJM_East`: hourly error | `PJM_East`: monthly peaks | `PJM_Rest`: hourly error | `PJM_Rest`: monthly peaks |
|---|---|---|---|---|
| A | 4.88% | 4.68% | 3.29% | 1.47% |
| B0 | 4.50% | 4.86% | 3.06% | 1.59% |
| B1 | 4.06% | 4.35% | 2.90% | 1.69% |
| B2 | 4.00% | 2.49% | 2.89% | 1.45% |

B2 has the smallest errors, and its two regions always add up to PJM's total. Its weak points:

- it puts `PJM_East`'s load 0.8% too high on average, and its peaks of September to November 2.5 to 5.8% too high;
- it puts `PJM_Rest`'s July peak 2.5% too low;
- its form was the best of 13 tried on these same months, so its errors on new months may be larger.

These tests used uncorrected TGW temperatures. The share in release `inputs-2026-12-22` has the same form. It was fitted
on ERA5's temperatures for all hours from September 2018 to June 2026.

**The year.** `PJM_East` had 25.1% of PJM's energy in 2019 and 23.3% in 2025, because the load of `PJM_Rest` has grown
faster. The share is that of 2019, the same year as the network's total.

## The neighbors' temperatures

Each region's temperature is a mean weighted by population:

- each US county takes the temperature at its center of population;
- each Massachusetts county goes whole to one of ISO-NE's three Massachusetts zones, although ISO-NE divides them by
  town;
- PJM's zones take the counties that their utilities serve (Form EIA-861). A county with several zones is divided
  evenly;
- Ontario takes its places of more than 15,000 people.

## The neighbors' electric vehicles

The networks predict demand as in 2019. New York's charging grows in its own component, so the neighbors need one too.
It is a separate file because ACORN multiplies the modeled neighbors' load by monthly factors for the growth of other
demand, and these should not apply to charging.

- The load is the increase in EFS's light-duty vehicles from 2018 to the model year, summed over the states.
- Charging follows the clock, so it comes an hour earlier in standard time during daylight saving time.
- EFS is in the calendar of 2012. Each day of ACORN's calendar takes a day of EFS with the same weekday, at most a week
  away.
- Ontario is not in EFS. It takes New York's increase in proportion to its own load, which is an assumption.

### The hours of EFS's charging

EFS numbers its hours in each state's standard time, but its charging needs a correction. The charging profile is a
national average by month, hour and day type, from the [National Household Travel Survey](https://nhts.ornl.gov)
([Mai et al. 2018](https://doi.org/10.2172/1459351), Table E.10). The survey records the time on the driver's clock.

EFS treats these times as Eastern Standard Time, all year and in every state. Two comparisons show it:

- On weekdays, EFS's charging in the Eastern states matches the survey's arrivals at home and work hour for hour, in
  summer as in winter (correlations of 0.98 and 0.99). In standard time, the summer hours would be one earlier.
- In Illinois, EFS's charging comes an hour before the survey's arrivals in both seasons.

`neighbor_ev` therefore reads the charging at the hour on each state's clocks. The yearly energy stays the same.

EFS's residential appliances and water heating have the same fault. It has no effect here, since NYLoadModel uses only
their yearly energy.

## Limits

The series are not scaled to any projection of the regions' demand.
