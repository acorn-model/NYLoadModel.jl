# # Tutorial: from temperature to load
#
# NYLoadModel.jl predicts hourly electricity load from air temperature. This tutorial predicts New York's load for a
# cold week and a hot week, then adds heat pumps and electric vehicles and writes the files that ACORN.jl reads. You
# don't need ACORN to follow it.
#
# You will:
#
# - download the trained networks and one set of temperatures;
# - predict the baseline load of a cold week and a hot week, by zone;
# - see how load responds to temperature;
# - add heat pumps and electric vehicles at a level you choose;
# - write the files that ACORN reads.
#
# It takes a few minutes on a laptop, and downloads 12 MB.
#
#md # You can [download this page as a notebook](tutorial.ipynb) and run it yourself.
#
# ## Setup
#
# Install NYLoadModel.jl as the README describes. The plots use CairoMakie, which is not one of the package's
# dependencies, so add it to your default environment once:
#
# ```
# julia -e 'using Pkg; Pkg.add("CairoMakie")'
# ```
#
# Then start Julia in the repository root with `julia --project=.` (a notebook started in the repository does the
# same) and load the packages.

using NYLoadModel
using CairoMakie, CSV, DataFrames, Dates, Downloads, Statistics
set_theme!(fontsize=13, size=(760, 380), Axis=(xgridvisible=false, ygridvisible=false))
CairoMakie.activate!(type="png", px_per_unit=2) #md
CairoMakie.activate!(type="png", px_per_unit=1) #nb

# ## The networks and the temperatures
#
# The package's releases hold the trained networks and temperatures to use with them. This tutorial takes both from
# the current release, `inputs-2026-12-22`. Its networks were trained on the ERA5 reanalysis.
#
# The temperatures come from a climate simulation, called TGW, that reproduces the weather of 1980 to 2019. They were
# corrected to ERA5, so they fit these networks. Observed temperatures would fit as well.
# [Temperatures and networks](temperatures.md) explains which files go together.

release = "https://github.com/acorn-model/NYLoadModel.jl/releases/download/inputs-2026-12-22"
folder = mktempdir()
for name in ("ny_networks", "ny_temperature_historical_1980_2019")
    archive = Downloads.download("$release/$name.tar.gz", joinpath(folder, "$name.tar.gz"))
    run(`tar -xzf $archive -C $folder`)
end
filter(!endswith(".gz"), readdir(folder))

# The temperature file has one row per hour, in UTC, and one column per load zone, in °C.

temperature = NYLoadModel.read_zonal_temperature(joinpath(folder, "zonal_T2C_historical_1980_2019.csv"))
first(temperature, 3)

# The zones are the 11 load zones of New York's grid operator, NYISO.

zone_names = ["A" => "West", "B" => "Genesee", "C" => "Central", "D" => "North", "E" => "Mohawk Valley",
              "F" => "Capital", "G" => "Hudson Valley", "H" => "Millwood", "I" => "Dunwoodie",
              "J" => "New York City", "K" => "Long Island"]
zones = first.(zone_names)
DataFrame(zone=zones, name=last.(zone_names))

# To use your own temperatures, write a file of the same form and read it with the same function.
#
# ## A cold week and a hot week
#
# A weather year is the hourly weather of one calendar year: 8,760 hours in UTC, without 29 February. This tutorial uses
# 1994, which has the coldest week in the file.

weather_year = 1994
hours = NYLoadModel.standard_hours(weather_year)
weather = temperature[in(Set(hours)).(temperature.time), :]
eastern = hours .- Hour(5);

# `eastern` is the same hours in Eastern Standard Time. Take the seven days with the lowest mean temperature
# over the zones, and the seven with the highest.

mean_temperature = vec(mean(Matrix(weather[:, zones]); dims=2))
in_week(day) = DateTime(day) .<= eastern .< DateTime(day) + Day(7)
days = Date(weather_year, 1, 1):Day(1):Date(weather_year, 12, 24)
weekly = [mean(mean_temperature[in_week(day)]) for day in days]
cold, hot = days[argmin(weekly)], days[argmax(weekly)]
DataFrame(week=["cold", "hot"], first_day=[cold, hot],
          mean_celsius=round.([minimum(weekly), maximum(weekly)]; digits=1))

# ## Baseline load
#
# The baseline is all electricity use. Here it combines the weather of 1994 with the demand of 2019, the last year that
# the network was trained on.
#
# `calendar_year=2019` gives the hours the weekdays of 2019, which is what ACORN's files use. The first day of the cold
# week, for example, counts as the weekday that its date had in 2019.

baseline = NYLoadModel.load_model(joinpath(folder, "baseline.network.json"))
base = NYLoadModel.predict(baseline, temperature; times=hours, calendar_year=2019)
first(base, 3)

# The load is in MW. The plot shows New York's total in the two weeks, with the temperature above it.

new_york(load) = vec(sum(Matrix(load[:, zones]); dims=2)) ./ 1000        # GW
day_ticks = (0:7, string.(0:7))
colors = ["cold week" => (cold, "#0072b2"), "hot week" => (hot, "#d55e00")]

fig = Figure(size=(760, 460))
top = Axis(fig[1, 1]; ylabel="Temperature (°C)", xticks=day_ticks, xticklabelsvisible=false)
bottom = Axis(fig[2, 1]; ylabel="Baseline load (GW)", xlabel="Days since the start of the week", xticks=day_ticks)
for (label, (day, color)) in colors
    x = (0:167) ./ 24
    lines!(top, x, mean_temperature[in_week(day)]; color)
    lines!(bottom, x, new_york(base)[in_week(day)]; color, label)
end
rowsize!(fig.layout, 1, Relative(0.35))
Legend(fig[2, 2], bottom; framevisible=false)
fig

# In the hot week the load follows the afternoon heat, as air conditioners run. On most days of the cold week it has a
# peak in the morning and a higher one in the evening. It falls on the third day, when the temperature rises to 0 °C.
#
# By zone, in MW:

by_zone = DataFrame(zone=zones, name=last.(zone_names))
for (label, (day, _)) in colors
    week = base[in_week(day), zones]
    by_zone[!, "$label, mean"] = [round(Int, mean(week[:, z])) for z in zones]
    by_zone[!, "$label, peak"] = [round(Int, maximum(week[:, z])) for z in zones]
end
by_zone

# New York City (J) and Long Island (K) use much more in the hot week. The Central (C), North (D) and Mohawk Valley (E)
# zones use more in the cold one.
#
# ## How load responds to temperature
#
# Now predict the other components: the load that heat pumps add in homes and in commercial buildings, and the
# charging of electric vehicles. Each has its own model.
#
# - The two heat pump networks give the load if every building that can take a heat pump had one.
# - The electric vehicle model gives the charging of a fleet, here the package's 3,000,000 vehicles.

homes = NYLoadModel.load_model(joinpath(folder, "resstock_up01.network.json"))
shops = NYLoadModel.load_model(joinpath(folder, "comstock_up01_08.network.json"))
cars = NYLoadModel.EVModel()

full = Dict("homes" => NYLoadModel.predict(homes, temperature; times=hours, calendar_year=2019),
            "commercial" => NYLoadModel.predict(shops, temperature; times=hours, calendar_year=2019),
            "vehicles" => NYLoadModel.predict(cars, temperature; times=hours, calendar_year=2019));

# Each point below is one day of 1994: New York's mean load on that day against its mean temperature.

date = Date.(eastern)
daily(x) = [mean(x[date .== d]) for d in days]
panels = ["Baseline" => base, "Heat pumps in homes" => full["homes"],
          "Heat pumps in commercial buildings" => full["commercial"], "Electric vehicles" => full["vehicles"]]
workday = [dayofweek(d - Year(weather_year - 2019)) <= 5 for d in days]

fig = Figure(size=(760, 560))
for (k, (title, load)) in enumerate(panels)
    row, column = fldmod1(k, 2)
    ax = Axis(fig[row, column]; title, xlabel="Mean temperature of the day (°C)", ylabel="Mean load (GW)")
    for (chosen, color, label) in ((workday, "#0072b2", "Weekday"), (.!workday, "#e69f00", "Weekend"))
        scatter!(ax, daily(mean_temperature)[chosen], daily(new_york(load))[chosen]; color=(color, 0.6),
                 markersize=6, label)
    end
    k == 1 && axislegend(ax; position=:ct, framevisible=false)
end
fig

# - The baseline is lowest on mild days. It rises steeply with heat, and more gently with cold. It is lower on weekends.
# - Heat pumps in homes add most of their load on cold days. At full adoption, they would add more on the coldest days
#   than the whole baseline.
# - Heat pumps in commercial buildings lower the load on warm days, because they cool with less electricity than the
#   units they replace.
# - Electric vehicles use more in the cold and in the heat than on mild days.
#
# ## Add heat pumps and electric vehicles
#
# Choose how far electrification has gone. A level of 0.4 for homes gives 40% of the load at full adoption. For the
# vehicles, give their number.

level_homes = 0.4
level_commercial = 0.25
vehicles = 2_000_000

fleet = NYLoadModel.scale_fleet(NYLoadModel.ev_fleet(), vehicles)
cars = NYLoadModel.EVModel(NYLoadModel.ev_curves(), fleet)
parts = ["Baseline" => base,
         "Heat pumps in homes" => NYLoadModel.apply_levels(full["homes"], NYLoadModel.statewide(level_homes)),
         "Heat pumps in commercial buildings" =>
             NYLoadModel.apply_levels(full["commercial"], NYLoadModel.statewide(level_commercial)),
         "Electric vehicles" => NYLoadModel.predict(cars, temperature; times=hours, calendar_year=2019)]
total = sum(new_york(load) for (_, load) in parts);

# The two weeks again, now with every component. The black line is the baseline alone.

part_colors = ["#bbbbbb", "#0072b2", "#56b4e9", "#009e73"]
fig = Figure(size=(760, 420))
for (column, (label, (day, _))) in enumerate(colors)
    ax = Axis(fig[1, column]; title=uppercasefirst(label), xlabel="Days since the start of the week",
              ylabel=column == 1 ? "Load (GW)" : "", xticks=day_ticks, limits=(0, 7, 0, 1.05 * maximum(total)))
    x, below = (0:167) ./ 24, zeros(168)
    for ((name, load), color) in zip(parts, part_colors)
        above = below .+ new_york(load)[in_week(day)]
        band!(ax, x, below, above; color, label=name)
        below = above
    end
    lines!(ax, x, new_york(base)[in_week(day)]; color=:black, linewidth=1)
end
Legend(fig[2, 1:2], [PolyElement(; color) for color in part_colors], first.(parts); orientation=:horizontal,
       framevisible=false, nbanks=2)
fig

# Heat pumps and vehicles add far more to the cold week than to the hot one. The highest hour of the year moves from the
# summer to the winter:

highest(load, months) = round(maximum(load[in(months).(month.(eastern))]); digits=1)
DataFrame(load=["Baseline", "With heat pumps and vehicles"],
          winter_peak_GW=[highest(x, (12, 1, 2)) for x in (new_york(base), total)],
          summer_peak_GW=[highest(x, (6, 7, 8)) for x in (new_york(base), total)])

# How many heat pumps does that take? The plot changes the level of heat pumps in homes, and keeps the commercial heat
# pumps and the vehicles at the levels chosen above.

levels = 0:0.05:1
others = total .- level_homes .* new_york(full["homes"])
peaks(months) = [highest(others .+ level .* new_york(full["homes"]), months) for level in levels]

fig = Figure()
ax = Axis(fig[1, 1]; xlabel="Level of heat pumps in homes (1 is full adoption)", ylabel="Highest hourly load (GW)",
          limits=(0, 1, 0, nothing))
lines!(ax, levels, peaks((12, 1, 2)); color="#0072b2", label="December to February")
lines!(ax, levels, peaks((6, 7, 8)); color="#d55e00", label="June to August")
axislegend(ax; position=:lt, framevisible=false)
fig

# In the weather of 1994, the winter's highest hour passes the summer's at a level of about 0.05.
#
# These loads are far above those that the baseline network was trained on, and the network for homes was trained on
# simulated buildings. [Accuracy](accuracy.md) says what was tested.
#
# ## Write ACORN's files
#
# `build` writes the four components as ACORN reads them. ACORN multiplies each component by a level of its own, so
# write the series at full adoption and set the levels there. One set of files then serves every scenario.

series = joinpath(folder, "series")
config = joinpath(folder, "load_config")
summary = NYLoadModel.build(temperature, [weather_year], series; config_dir=config, baseline,
                            sectors=Dict("resstock" => homes, "comstock" => shops),
                            sector_levels=Dict("resstock" => NYLoadModel.statewide(1),
                                               "comstock" => NYLoadModel.statewide(1)),
                            ev=NYLoadModel.EVModel())

# `twh` is the energy of the year and `peak_mw` its highest hour, for each component alone. The files are:

[readdir(series); readdir(config)]

# A series file has the dates of 2019, whatever the weather year, and one column per zone in MW:

first(CSV.read(joinpath(series, "load_resstock_1994.csv"), DataFrame), 3)

# A bus table gives the share of each of ACORN's buses in its zone's load. ACORN has its own table for the vehicles.

buses = CSV.read(joinpath(config, "load_resstock_config.csv"), DataFrame)
first(buses[:, ["zone", "bus_id", "participation_factor"]], 3)

# Last, write the levels. The series of the vehicles is for 3,000,000 of them, so 2,000,000 are a level of 2/3.

levels = NYLoadModel.scenario_levels(res=NYLoadModel.Adoption(level_homes), com=NYLoadModel.Adoption(level_commercial),
                                     ev=NYLoadModel.Adoption(vehicles / 3_000_000)).levels
NYLoadModel.write_levels_json(joinpath(folder, "levels.json"), levels)
print(read(joinpath(folder, "levels.json"), String))

# To use the files in ACORN:
#
# 1. Copy the series to the run's folder of time series.
# 2. Copy the bus tables to the run's `config/load`.
# 3. Copy the levels into `load_scaling` in the run's `simulation.json`.
#
# ## Where to go next
#
# - **Another climate.** The release has temperatures for four futures from 2020 to 2059. Change the file's name, for
#   example to `ny_temperature_rcp85hotter_2020_2059`.
# - **Your own temperatures.** [Temperatures and networks](temperatures.md) gives the form of the file, and how to
#   check and correct a climate model.
# - **The same from the shell.** [New York's load](new-york.md) shows the `build` command and its options.
# - **Other ways to choose levels.** [Electrification levels](levels.md) shows how to match a scenario or a target load.
# - **New York's neighbors.** [The neighbors' load](neighbors.md) builds the load of New England, PJM and Ontario.
#
#md # This page is made from `docs/tutorial.jl`, which `docs/make.jl` runs when it builds the site.
#nb # This notebook is made from `docs/tutorial.jl` by `julia --project=docs docs/make.jl notebook`. To change it,
#nb # change that file.
